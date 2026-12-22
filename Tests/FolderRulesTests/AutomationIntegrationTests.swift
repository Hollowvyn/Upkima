import AppUpdatesFeature
import Darwin
@testable import FolderFeatures
@testable import FolderRules
import Foundation
import LocalStore
import MacFileSystem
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

    @Test func retryWaitsForTheJournaledRename() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        let folder = try watch(inbox)
        let files = PausedFileEffects(blockUndo: false)
        defer { files.release.signal() }
        let session = try await open(root, folders: [folder], files: files)
        let repository = try #require(session.repository)
        let runtime = try #require(session.runtime)
        let source = inbox.appending(component: "Receipt.pdf")
        try Data([1]).write(to: source)
        try await waitFor { runtime.executing == folder.id && files.isPaused }
        session.stopForRecovery("Admission failed in another folder.")
        #expect(!session.canQuit)
        let retry = Task { await session.open() }
        try await waitFor { session.work != nil }
        #expect(session.runtime === runtime)
        #expect(try repository.records.read().intent != nil)
        files.release.signal()
        await retry.value
        #expect(session.failure == nil)
        #expect(session.history.first?.canUndo == true)
        #expect(session.history.count == 1)
        #expect(try repository.records.read().intent == nil)
        #expect(!FileManager.default.fileExists(atPath: source.path))
        session.runtime?.shutdown()
    }

    @Test(arguments: [false, true])
    func shutdownStopsTheRestOfAManualBatch(undo: Bool) async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        let folder = try watch(inbox)
        for name in ["First.pdf", "Second.pdf"] { try Data([1]).write(to: inbox.appending(component: name)) }
        let files = PausedFileEffects(blockUndo: undo)
        defer { files.release.signal() }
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
        files.release.signal()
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
        defer { files.release.signal() }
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
        files.release.signal()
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
        defer { files.release.signal() }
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
        files.release.signal()
        try await waitFor { session.folder?.watching == false }
        session.updateRule(trash, at: 1, in: folder.id, change: .enabled(true))
        #expect(try repository.load().folders.first?.rules.last?.enabled == true)
    }

    @Test func stoppingARemovedFolderClearsItsAccessIssue() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try watch(root.appending(component: "Inbox"))
        let session = try await open(root, folders: [folder])
        let runtime = try #require(session.runtime)
        runtime.failed(folder.id, message: "Access interrupted.")
        try #require(session.issues[folder.id] != nil)
        try #require(session.save(Configuration()))
        runtime.stop(folder.id)
        #expect(session.issues.isEmpty)
    }

    @Test func capacityOnlyPausesTheAffectedFolderAndKeepsPreviewAvailable() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        let other = root.appending(component: "Other")
        var a = try watch(inbox)
        a.includeExisting = true
        let b = try watch(other)
        for index in 0..<10_001 { try Data().write(to: inbox.appending(component: "\(index).txt")) }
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
    func editorHoldsOneFolderDuringAnotherMoveAndAppScan(save: Bool) async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        let desktop = root.appending(component: "Desktop")
        let a = try watch(inbox)
        let b = try watch(desktop)
        var configuration = Configuration()
        configuration.folders = [a, b]
        let session = AppSession(directory: root.appending(component: "Store"), testing: true)
        let store = try Store(directory: session.directory, testing: true)
        try FolderRepository(store).commit(configuration, replacing: Configuration())
        await session.open()
        defer { session.runtime?.shutdown() }
        try #require(session.active == [a.id, b.id])
        let repository = try #require(session.repository)
        let rule = a.rules[0]
        session.editRule(rule, in: a.id)
        let token = try #require(session.editSession?.id)
        let stale = session.screen(for: a)
        let presentation = try #require(session.presentedSheet?.id)
        let held = inbox.appending(component: "Held.pdf")
        try Data("one".utf8).write(to: held)
        try Data("two".utf8).write(to: desktop.appending(component: "Background.pdf"))
        try await waitFor {
            try repository.pending(in: a.id)["Held.pdf"] != nil &&
            session.history.contains { $0.folderID == b.id && $0.error == nil } && !session.appUpdates.isScanning
        }
        #expect(!session.appUpdates.apps.isEmpty)
        #expect(session.selection == a.id && session.editSession?.id == token)
        #expect(FileManager.default.fileExists(atPath: held.path))
        var draft = rule
        draft.destination = "../Escape"
        #expect(throws: (any Error).self) { try session.saveRule(draft) }
        #expect(session.editSession?.id == token)
        #expect(session.history.count == 1)
        draft.destination = "New"
        if save { try #require(try session.saveRule(draft)) }
        session.sheet = nil
        try await waitFor { session.history.count == 2 }
        let target = inbox.appending(path: save ? "New/Held.pdf" : "Old/Held.pdf")
        #expect(try Data(contentsOf: target) == Data("one".utf8))
        #expect(try repository.pending(in: a.id).isEmpty)
        #expect(session.selection == a.id)
        session.newRule()
        session.dismissSheet(presentation)
        #expect(session.sheet != nil)
        #expect(throws: StorageError.self) { try stale.save(rule, nil) }
        #expect(session.editSession?.id != token)
        session.sheet = nil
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
        #expect(Set(snapshot.exclusions.map(\.filename)) == occupied)
        for name in arrivals {
            let expected = occupied.contains(name) ? Data([42]) : Data(name.utf8)
            #expect(try Data(contentsOf: archive.appending(component: name)) == expected)
            #expect(FileManager.default.fileExists(atPath: inbox.appending(component: name).path) == occupied.contains(name))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.path).count == 9_488)
        var usage = rusage()
        try #require(getrusage(RUSAGE_SELF, &usage) == 0)
        print("Journaled 10,000 entries | activate \(start.duration(to: activated)) | 512 moves + 12 blocked " +
              "including settle \(activated.duration(to: end)) | peak RSS \(usage.ru_maxrss / 1_048_576) MiB")
    }
}

private final class PausedFileEffects: FileEffects, @unchecked Sendable {
    private let live = LiveFileOperations()
    private let blockUndo: Bool
    private let lock = NSLock()
    private var paused = false
    let release = DispatchSemaphore(value: 0)

    init(blockUndo: Bool) { self.blockUndo = blockUndo }
    var isPaused: Bool { lock.withLock { paused } }

    private func pauseFirstOperation() throws {
        let shouldWait = lock.withLock {
            guard !paused else { return false }
            paused = true
            return true
        }
        if shouldWait, release.wait(timeout: .now() + 15) == .timedOut {
            throw StorageError("The test did not release the file operation.")
        }
    }

    func prepare(_ plan: Plan, in folder: WatchedFolder) throws -> MoveReceipt { try live.prepare(plan, in: folder) }
    func perform(_ receipt: MoveReceipt) throws -> MoveReceipt {
        if !blockUndo { try pauseFirstOperation() }
        return try live.perform(receipt)
    }
    func undo(_ receipt: MoveReceipt) throws {
        if blockUndo { try pauseFirstOperation() }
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
