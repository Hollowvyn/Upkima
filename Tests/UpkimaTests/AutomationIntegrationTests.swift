import Darwin
@testable import FolderFeatures
@testable import Upkima
import Foundation
import LocalStore
import MacFileSystem
import os
import RuleApplication
import RuleCore
import Testing

@MainActor
struct AutomationIntegrationTests {
    private func waitFor(_ condition: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while try !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(try condition(), "Timed out waiting for the committed operation")
    }

    private func watch(_ url: URL) throws -> WatchedFolder {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var folder = try WatchedFolder.selected(path: url.path)
        folder.watching = true
        folder.rules = [Rule(name: "Receipts", extensions: ["pdf"], destination: "Old")]
        return folder
    }

    private func open(_ root: URL, folders: [WatchedFolder], files: any FileEffects = LiveFileOperations()) async throws -> AppSession {
        let session = AppSession(directory: root.appending(component: "Store"), testing: true)
        var config = Configuration()
        config.folders = folders
        let repository = FolderRepository(try Store(directory: session.directory, testing: true))
        try repository.commit(config, replacing: Configuration())
        await session.open(files: files)
        try #require(session.active == Set(folders.map(\.id)))
        return session
    }

    @Test func healthShowsTransferSlowScanStallAndRecoveryWithoutTouchingFiles() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Private Inbox")
        let folder = try watch(inbox)
        let session = try await open(root, folders: [folder])
        let runtime = try #require(session.runtime)
        defer { runtime.shutdown() }
        let marker = inbox.appending(component: "Private.pdf.part")
        try Data([42]).write(to: marker)
        try await waitFor { runtime.health(folder.id)?.transfers == 1 }
        let sample = try #require(runtime.health(folder.id))
        #expect(sample.status(at: Date()) == "Waiting for transfer")
        let last = try #require(sample.lastCheck)
        var slow = sample
        slow.scanningSince = last
        #expect(slow.status(at: last.addingTimeInterval(11)) == "Slow scan")
        #expect(slow.status(at: last.addingTimeInterval(121)) == "Watch stalled")
        slow.disconnected = true
        #expect(slow.status(at: last.addingTimeInterval(121)) == "Waiting for drive")
        let encoded = try JSONEncoder().encode(WatchHealth.diagnostics([sample]))
        #expect(!String(decoding: encoded, as: UTF8.self).contains("Private"))
        for _ in 0..<500 { _ = runtime.health(folder.id)?.summary(at: Date()) }
        #expect(runtime.health(folder.id)?.scans == sample.scans)
        #expect(session.history.isEmpty)
        #expect(try Data(contentsOf: marker) == Data([42]))
        try FileManager.default.removeItem(at: marker)
        for i in 0..<256 { try Data([1]).write(to: inbox.appending(component: "Sample-\(i).txt")) }
        try await waitFor { runtime.health(folder.id)?.settling == 256 }
        try await waitFor { runtime.health(folder.id)?.pending == 0 }
        #expect(runtime.health(folder.id)?.status(at: Date()) == "Watching")
        #expect(session.history.isEmpty)
    }

    @Test func nestedArrivalMovesOnceAndUndoDoesNotReenterTheWatch() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        var folder = try watch(inbox)
        folder.recursionDepth = 2
        let child = inbox.appending(path: "Group/Client")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        let session = try await open(root, folders: [folder])
        let runtime = try #require(session.runtime)
        defer { runtime.shutdown() }
        let source = child.appending(component: "Incoming.pdf")
        try Data([8]).write(to: source)
        try await waitFor { session.history.count == 1 }
        let entry = try #require(session.history.first)
        #expect(entry.source == "Group/Client/Incoming.pdf")
        #expect(entry.error == nil)
        #expect(try Data(contentsOf: child.appending(path: "Old/Incoming.pdf")) == Data([8]))
        #expect(try Engine.preview(folder).isEmpty)
        let undone = try await runtime.undo([entry], in: folder)
        #expect(undone.first?.undoneAt != nil)
        try await Task.sleep(for: .seconds(6))
        #expect(try Data(contentsOf: source) == Data([8]))
        #expect(session.history.count == 1)
    }

    @Test func offlineAtStartupKeepsApprovalUntilExplicitPause() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = try watch(root.appending(component: "Local"))
        var absent = local
        absent.id = UUID()
        absent.path = "/Volumes/Upkima-\(UUID())/Input"
        absent.selection?.volumeID = UUID().uuidString
        let session = AppSession(directory: root.appending(component: "Store"), testing: true)
        var config = Configuration()
        config.folders = [absent, local]
        let repository = FolderRepository(try Store(directory: session.directory, testing: true))
        try repository.commit(config, replacing: Configuration())
        await session.open()
        defer { session.runtime?.shutdown() }
        #expect(session.active == [local.id])
        #expect(session.runtime?.waiting == [absent.id])
        session.volumesChanged()
        #expect(session.config.folders.first == absent)
        session.toggleWatch()
        #expect(session.config.folders.first?.watching == false)
        #expect(session.runtime?.waiting.isEmpty == true)
        #expect(session.active == [local.id])
    }

    @Test func disconnectCheckpointSurvivesQuitAndResumesOnlyNewArrivals() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        let folder = try watch(inbox)
        let old = inbox.appending(component: "Before.pdf")
        try Data([1]).write(to: old)
        let session = try await open(root, folders: [folder])
        let runtime = try #require(session.runtime)
        defer { runtime.shutdown() }
        runtime.waitForVolume(folder.id)
        runtime.waitForVolume(folder.id)
        try runtime.checkpoint()
        let checkpoint = try #require(try session.repository?.checkpoint(for: folder.id))
        let new = inbox.appending(component: "After.pdf")
        try Data([2]).write(to: new)
        runtime.resumeAfterCancelledQuit()
        try await runtime.start(folder, checkpoint: checkpoint)
        #expect(runtime.waiting.isEmpty)
        #expect(try session.repository?.checkpoint(for: folder.id) == nil)
        try await waitFor { session.history.count == 1 }
        #expect(session.history.first?.source == "After.pdf")
        #expect(try Data(contentsOf: old) == Data([1]))
    }

    #if DEBUG
    @Test(arguments: ["recovers", "exhausted", "permission", "conflict", "pause", "lateConflict"])
    func automaticRetryIsBoundedAndRevalidates(_ scenario: String) async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        let folder = try watch(inbox)
        let source = inbox.appending(component: "March.pdf")
        let output = inbox.appending(component: "Old")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        let target = output.appending(component: "March.pdf")
        if scenario == "conflict" { try Data([2]).write(to: target) }
        let failures = scenario == "exhausted" ? 10 : 1
        let effects = RetryWorkflowFixture(failures: failures, temporary: scenario != "permission")
        let session = try await open(root, folders: [folder], files: effects)
        defer { session.runtime?.shutdown() }
        try Data([1]).write(to: source)
        try await waitFor { effects.count > 0 }
        if scenario == "pause" {
            session.toggleWatch()
            try await Task.sleep(for: .seconds(2))
            #expect(session.active.isEmpty && session.history.isEmpty && effects.count == 1)
            #expect(try Data(contentsOf: source) == Data([1]))
            return
        }
        if scenario == "lateConflict" { try Data([2]).write(to: target) }
        try await waitFor { !session.history.isEmpty }
        #expect(session.history.count == 1)
        #expect(try session.repository?.pending(in: folder.id).isEmpty == true)
        if scenario == "recovers" {
            #expect(effects.count == 2 && session.history.first?.canUndo == true)
            #expect(try Data(contentsOf: target) == Data([1]))
            #expect(!FileManager.default.fileExists(atPath: source.path))
        } else {
            #expect(session.history.first?.error != nil)
            #expect(effects.count == (scenario == "exhausted" ? 4 : 1))
            #expect(try Data(contentsOf: source) == Data([1]))
            if scenario == "lateConflict" {
                // Replanning rejects a changed endpoint before preparing another receipt.
                #expect(session.history.first?.error?.contains("destination changed") == true)
            }
            if scenario == "conflict" || scenario == "lateConflict" {
                #expect(try Data(contentsOf: target) == Data([2]))
            }
        }
    }
    #endif

    @Test func restoredWatchEnforcesAllFilenameConditions() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        var folder = try watch(inbox)
        folder.rules[0].additionalConditions = [RuleCondition(.filename, text: "invoice"), RuleCondition(.filename, text: "may")]
        let session = try await open(root, folders: [folder])
        defer { session.runtime?.shutdown() }
        #expect(try session.repository?.load().folders == [folder])
        for name in ["Invoice-April.pdf", "Notes-May.pdf", "Invoice-May.pdf"] {
            try Data([1]).write(to: inbox.appending(component: name))
        }
        try await waitFor { session.history.contains { $0.source == "Invoice-May.pdf" } }
        #expect(try Data(contentsOf: inbox.appending(path: "Old/Invoice-May.pdf")) == Data([1]))
        #expect(try Data(contentsOf: inbox.appending(component: "Invoice-April.pdf")) == Data([1]))
        #expect(try Data(contentsOf: inbox.appending(component: "Notes-May.pdf")) == Data([1]))
    }

    @Test func sidebarGroupsLeaveLiveWatchesAndExistingFilesAlone() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        let first = try watch(inbox)
        let second = try watch(root.appending(component: "Personal"))
        let receipt = inbox.appending(component: "Existing.pdf")
        try Data([1]).write(to: receipt)
        let session = try await open(root, folders: [first, second])
        defer { session.runtime?.shutdown() }
        let repository = try #require(session.repository)
        let original = session.config.folders
        let revision = try repository.revision(first.id)

        func run(_ query: String) throws {
            session.palette()
            session.searchCommands(query)
            try #require(session.commands.count == 1)
            session.runCommand()
        }

        let work = FolderGroup(name: "Work", members: [first.id])
        try run("New folder group")
        let token = try #require(session.presentedSheet?.id)
        try session.saveGroup(work, presentation: token)
        #expect(throws: StorageError.self) { try session.saveGroup(work, presentation: token) }
        var studio = FolderGroup(name: "Studio", members: [second.id])
        try run("New folder group")
        try session.saveGroup(studio, presentation: #require(session.presentedSheet?.id))
        try run("Edit group Studio")
        studio.name = "Projects"
        studio.members.insert(first.id)
        try session.saveGroup(studio, presentation: #require(session.presentedSheet?.id))
        try run("Move group Projects up")
        try run("Collapse group Projects")
        studio.collapsed = true
        let saved = try repository.load()
        #expect(saved.sidebarGroups.first == studio)
        #expect(saved.sidebarGroups.last?.id == work.id)
        #expect(saved.sidebarGroups.last?.members.isEmpty == true)
        #expect(Backup(saved).configuration.sidebarGroups.isEmpty)
        try run("Ungroup Work")
        #expect(session.config.sidebarGroups == [studio])
        try run("Ungroup Projects")
        #expect(session.config.sidebarGroups.isEmpty)
        #expect(try repository.load().folders == original)
        #expect(try repository.revision(first.id) == revision)
        #expect(session.active == [first.id, second.id])
        // Have the live watcher process a new arrival before checking the original file.
        try Data([2]).write(to: inbox.appending(component: "New.pdf"))
        try await waitFor { session.history.contains { $0.source == "New.pdf" } }
        #expect(session.history.count == 1)
        #expect(try Data(contentsOf: receipt) == Data([1]))
    }

    @Test func retryWaitsForTheJournaledRename() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        let folder = try watch(inbox)
        let files = PausedFileEffects(blockUndo: false)
        defer { files.resume() }
        let session = try await open(root, folders: [folder], files: files)
        defer { session.runtime?.shutdown() }
        let repository = try #require(session.repository)
        let source = inbox.appending(component: "Receipt.pdf")
        try Data([1]).write(to: source)
        try await waitFor { files.isPaused }
        session.stopForRecovery("Admission failed in another folder.")
        #expect(!session.canQuit)
        let retry = Task { await session.open() }
        try await waitFor { session.work != nil }
        #expect(session.runtime?.executing == folder.id)
        #expect(try repository.records.read().intent != nil)
        files.resume()
        await retry.value
        #expect(session.failure == nil)
        #expect(session.history.first?.canUndo == true)
        #expect(session.history.count == 1)
        #expect(try repository.records.read().intent == nil)
        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(try Data(contentsOf: inbox.appending(path: "Old/Receipt.pdf")) == Data([1]))
    }

    @Test(arguments: [false, true])
    func shutdownStopsTheRestOfAManualBatch(undo: Bool) async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        let folder = try watch(inbox)
        for name in ["First.pdf", "Second.pdf"] { try Data([1]).write(to: inbox.appending(component: name)) }
        let files = PausedFileEffects(blockUndo: undo)
        defer { files.resume() }
        let session = try await open(root, folders: [folder], files: files)
        let runtime = try #require(session.runtime)
        let plans = try Engine.preview(folder)
        var entries: [Activity] = []
        if undo {
            let coordinator = FileCoordinator(repository: try #require(session.repository), files: LiveFileOperations())
            for plan in plans {
                entries.append(try await coordinator.move(plan, in: folder, batchID: UUID(), automatic: false))
            }
        }
        let batch = Task {
            if undo { return try await runtime.undo(entries, in: folder) }
            return try await runtime.apply(plans, in: folder) { _ in }
        }
        try await waitFor { files.isPaused }
        session.stopForRecovery("Test storage failure.")
        files.resume()
        #expect(try await batch.value.count == 1)
        #expect(FileManager.default.fileExists(atPath: inbox.appending(component: "Second.pdf").path) == !undo)
    }

    @Test func historyRotationWhileUndoWaitsKeepsTheWatchersRunning() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        let other = root.appending(component: "Other")
        let a = try watch(inbox)
        let b = try watch(other)
        let files = PausedFileEffects(blockUndo: false)
        defer { files.resume() }
        let session = try await open(root, folders: [a, b], files: files)
        defer { session.runtime?.shutdown() }
        let repository = try #require(session.repository)
        try Data([1]).write(to: inbox.appending(component: "Old.pdf"))
        let plan = try #require(Engine.preview(a).first)
        let coordinator = FileCoordinator(repository: repository, files: LiveFileOperations())
        let oldest = try await coordinator.move(plan, in: a, batchID: UUID(), automatic: false)
        try repository.records.transaction { state in
            let newer = (1...499).map { Activity(folderID: b.id, ruleName: "Prior", source: "\($0).pdf", destination: "Old") }
            state.history = newer + [oldest]
        }
        session.history = try repository.history()
        try Data([1]).write(to: other.appending(component: "Latest.pdf"))
        try await waitFor { files.isPaused }
        let runtime = try #require(session.runtime)
        session.undoLast()
        try await waitFor { runtime.manual == a.id }
        files.resume()
        try await waitFor { session.work == nil }
        #expect(session.failure == nil && session.active == [a.id, b.id])
        #expect(session.notice?.error == true)
        #expect(try !repository.history().contains { $0.id == oldest.id })
    }

    @Test func failedWatchStillRequiresTrashApprovalUntilItsPauseIsSaved() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        var folder = try watch(inbox)
        var trash = Rule(name: "Remove installers", extensions: ["dmg"], destination: "", enabled: false)
        trash.trash = true
        folder.rules.append(trash)
        let files = PausedFileEffects(blockUndo: false)
        defer { files.resume() }
        let session = try await open(root, folders: [folder], files: files)
        defer { session.runtime?.shutdown() }
        let runtime = try #require(session.runtime)
        let repository = try #require(session.repository)
        try Data([1]).write(to: inbox.appending(component: "Receipt.pdf"))
        try await waitFor { files.isPaused }
        runtime.failed(folder.id, message: "Access interrupted.")
        #expect(!session.active.contains(folder.id))
        #expect(try repository.load().folders.first?.watching == true)
        session.updateRule(trash, at: 1, in: folder.id, change: .enabled(true))
        #expect(session.notice?.text.contains("Trash") == true)
        #expect(try repository.load().folders.first?.rules.last?.enabled == false)
        files.resume()
        try await waitFor { session.folder?.watching == false }
        session.updateRule(trash, at: 1, in: folder.id, change: .enabled(true))
        #expect(try repository.load().folders.first?.rules.last?.enabled == true)
    }

    @Test func capacityOnlyPausesTheAffectedFolderAndKeepsPreviewAvailable() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        let other = root.appending(component: "Other")
        var a = try watch(inbox)
        a.includeExisting = true
        let b = try watch(other)
        try await Task.detached {
            for index in 0..<10_001 {
                try Data().write(to: inbox.appending(component: "\(index).txt"))
            }
        }.value
        let session = try await open(root, folders: [a, b])
        defer { session.runtime?.shutdown() }
        try await waitFor { session.issues[a.id] != nil }
        #expect(session.failure == nil && session.active == [b.id])
        #expect(session.folder?.watching == false)
        session.preview()
        try await waitFor { session.work == nil }
        #expect(session.review?.unmatched.count == 10_001)
        try Data([1]).write(to: other.appending(component: "Receipt.pdf"))
        try await waitFor { session.history.first?.folderID == b.id }
    }

    @Test func pendingTimedFilesRetireWhenDeletedButSurviveBusyObservations() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        var folder = try watch(inbox)
        var conditions = Conditions()
        conditions.age = .older
        conditions.days = "30"
        folder.rules[0].conditions = conditions
        let session = try await open(root, folders: [folder])
        defer { session.runtime?.shutdown() }
        let repository = try #require(session.repository)
        let source = inbox.appending(component: "Receipt.pdf")
        try Data([1]).write(to: source)
        try await waitFor { try repository.pending(in: folder.id)[source.lastPathComponent] != nil }
        try Data([1]).write(to: inbox.appending(component: "Receipt.pdf.part"))
        try Data([1]).write(to: inbox.appending(component: "Control.pdf"))
        try await waitFor { try repository.pending(in: folder.id).count == 2 }
        try FileManager.default.removeItem(at: source)
        try await waitFor { try Set(repository.pending(in: folder.id).keys) == ["Control.pdf"] }
    }

    @Test(arguments: [true, false])
    func editorHoldsOnlyItsFolderUntilSaveOrDismiss(save: Bool) async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        let desktop = root.appending(component: "Desktop")
        let a = try watch(inbox)
        let b = try watch(desktop)
        let session = try await open(root, folders: [a, b])
        defer { session.runtime?.shutdown() }
        let repository = try #require(session.repository)
        let rule = a.rules[0]
        session.editRule(rule, in: a.id)
        try #require(session.sheet != nil)
        let held = inbox.appending(component: "Held.pdf")
        try Data("one".utf8).write(to: held)
        try Data("two".utf8).write(to: desktop.appending(component: "Background.pdf"))
        try await waitFor {
            try repository.pending(in: a.id)["Held.pdf"] != nil &&
            session.history.contains { $0.folderID == b.id && $0.error == nil }
        }
        #expect(try Data(contentsOf: held) == Data("one".utf8))
        #expect(session.history.count == 1)
        if save {
            var draft = rule
            draft.destination = "New"
            try #require(try session.saveRule(draft))
        }
        session.sheet = nil
        try await waitFor { session.history.count == 2 }
        let target = inbox.appending(path: save ? "New/Held.pdf" : "Old/Held.pdf")
        #expect(try Data(contentsOf: target) == Data("one".utf8))
        #expect(try repository.pending(in: a.id).isEmpty)
        #expect(session.selection == a.id)
    }

    @Test func failedSaveAllowsCorrectionAndSuccessfulSaveIsOneShot() {
        let rule = Rule(name: "File", extensions: ["pdf"], destination: "Filed")
        let folder = WatchedFolder(path: "/Inbox", rules: [rule])
        var attempts = 0
        let editor = RuleEditorViewModel(original: rule, folder: folder, watching: true) { _, mode in
            attempts += 1
            #expect(mode == nil)
            if attempts == 1 { throw StorageError("Try again") }
        }
        editor.send(.save)
        #expect(!editor.saved && editor.problem == "Try again")
        var draft = editor.draft
        draft.rule.destination = "Updated"
        editor.send(.edit(draft))
        editor.send(.save)
        editor.send(.save)
        #expect(editor.saved && editor.problem == nil && editor.draft.rule.destination == "Updated")
        #expect(attempts == 2)
    }

    @Test func replacedFileCannotChangeFreshPreviewWithAStaleRow() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try watch(root)
        let url = root.appending(component: "Reused.pdf")
        try Data([1]).write(to: url)
        let old = try #require(Engine.review(folder).plans.first)
        try Data([2, 3]).write(to: url, options: .atomic)
        let fresh = try await PreviewSelection.prepare(Engine.review(folder))
        fresh.setSelected(old, selected: false)
        #expect(!fresh.isSelected(old))
        #expect(fresh.selectedCount == 1)
    }

    // Run separately to keep fixture creation and memory sampling out of the default suite.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TEST_JOURNALED_BURST"] == "1"))
    func journaledBurst() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        let archive = inbox.appending(component: "Old")
        let folder = try watch(inbox)
        let arrivals = (0..<524).map { "invoice-\($0).pdf" }
        let occupied = Set(arrivals.prefix(12))
        try await Task.detached {
            try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: false)
            for name in occupied { try Data([42]).write(to: archive.appending(component: name)) }
            for index in 0..<9_475 { try Data().write(to: inbox.appending(component: "prior-\(index).pdf")) }
        }.value
        var configuration = Configuration()
        configuration.folders = [folder]
        let session = AppSession(directory: root.appending(component: "Store"), testing: true)
        let store = try Store(directory: session.directory, testing: true)
        try FolderRepository(store).commit(configuration, replacing: Configuration())
        let start = ContinuousClock.now
        await session.open()
        defer { session.runtime?.shutdown() }
        try #require(session.active == [folder.id])
        let activated = ContinuousClock.now
        try await Task.detached {
            for name in arrivals { try Data(name.utf8).write(to: inbox.appending(component: name)) }
        }.value
        let repository = try #require(session.repository)
        let deadline = activated + .seconds(90)
        while ContinuousClock.now < deadline && session.failure == nil {
            if session.history.count == 500, try repository.pending(in: folder.id).isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let end = ContinuousClock.now
        try #require(session.failure == nil)
        try #require(try repository.pending(in: folder.id).isEmpty)
        try #require(session.history.count == 500)
        let snapshot = try store.read()
        #expect(snapshot.intent == nil)
        #expect(snapshot.history == session.history)
        #expect(Set(snapshot.history.map(\.source)).count == snapshot.history.count)
        for entry in snapshot.history {
            #expect(entry.automatic == true && entry.folderID == folder.id)
            #expect(arrivals.contains(entry.source) && (entry.error != nil) == occupied.contains(entry.source))
        }
        #expect(Set(snapshot.exclusions.map(\.filename)) == occupied)
        for name in arrivals {
            let expected = occupied.contains(name) ? Data([42]) : Data(name.utf8)
            #expect(try Data(contentsOf: archive.appending(component: name)) == expected)
            let source = inbox.appending(component: name)
            if occupied.contains(name) {
                #expect(try Data(contentsOf: source) == Data(name.utf8))
            } else {
                #expect(!FileManager.default.fileExists(atPath: source.path))
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.path).count == 9_488)
        var usage = rusage()
        try #require(getrusage(RUSAGE_SELF, &usage) == 0)
        print("Journaled 10,000 entries | activate \(start.duration(to: activated)) | 512 moves + 12 blocked " +
              "including settle \(activated.duration(to: end)) | peak RSS \(usage.ru_maxrss / 1_048_576) MiB")
    }
}

private final class PausedFileEffects: FileEffects {
    private enum Pause: Sendable {
        case waiting, paused(CheckedContinuation<Void, Never>), released
    }

    private let live = LiveFileOperations()
    private let blockUndo: Bool
    private let pause = OSAllocatedUnfairLock(initialState: Pause.waiting)

    init(blockUndo: Bool) { self.blockUndo = blockUndo }

    var isPaused: Bool {
        pause.withLock {
            if case .paused = $0 { return true }
            return false
        }
    }

    func resume() {
        let continuation = pause.withLock { state -> CheckedContinuation<Void, Never>? in
            defer { state = .released }
            guard case .paused(let continuation) = state else { return nil }
            return continuation
        }
        continuation?.resume()
    }

    private func pauseFirstOperation() async {
        // The test owns the release even when the automation task is cancelled.
        await withCheckedContinuation { continuation in
            let alreadyStarted = pause.withLock { state in
                guard case .waiting = state else { return true }
                state = .paused(continuation)
                return false
            }
            if alreadyStarted { continuation.resume() }
        }
    }

    func prepare(_ plan: Plan, in folder: WatchedFolder) throws -> MoveReceipt { try live.prepare(plan, in: folder) }
    func perform(_ receipt: MoveReceipt) async throws -> MoveReceipt {
        if !blockUndo { await pauseFirstOperation() }
        return try live.perform(receipt)
    }
    func undo(_ receipt: MoveReceipt) async throws {
        if blockUndo { await pauseFirstOperation() }
        try live.undo(receipt)
    }
    func recoveredUndo(_ receipt: MoveReceipt) throws -> Bool { try live.recoveredUndo(receipt) }
    func recover(_ receipt: MoveReceipt) throws -> MoveReceipt? { try live.recover(receipt) }
    func matches(_ original: Snapshot, _ name: String, in folder: WatchedFolder) -> Bool {
        live.matches(original, name, in: folder)
    }
    func exclusion(_ folder: WatchedFolder, name: String, restored: Bool) throws -> WatchExclusion? {
        try live.exclusion(folder, name: name, restored: restored)
    }
    func isCurrent(_ exclusion: WatchExclusion, in folder: WatchedFolder) throws -> Bool {
        try live.isCurrent(exclusion, in: folder)
    }
    func preview(_ folder: WatchedFolder, only names: Set<String>) throws -> [Plan] {
        try live.preview(folder, only: names)
    }
}
