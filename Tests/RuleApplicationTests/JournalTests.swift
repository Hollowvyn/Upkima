import Foundation
import LocalStore
import MacFileSystem
import RuleCore
import Testing
@testable import RuleApplication

/// Each test owns a database and a watched folder. Closing the store between
/// steps simulates quitting after the intent or rename but before completion.
private final class JournalFixture {
    let root: URL
    let folder: WatchedFolder
    let plan: Plan
    let bytes = Data("original".utf8)
    let batch = UUID()

    init() throws {
        let path = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(path) }
        root = URL(filePath: String(cString: path), directoryHint: .isDirectory)
            .appending(component: UUID().uuidString, directoryHint: .isDirectory)
        let inbox = root.appending(component: "Inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try bytes.write(to: inbox.appending(component: "Confidential-Receipt.pdf"))
        var selected = try WatchedFolder.selected(path: inbox.path)
        selected.rules = [.init(name: "Private invoice rule", extensions: ["pdf"], destination: "Filed", prefix: "Done-")]
        selected.watching = true
        selected.includeExisting = true
        folder = selected
        plan = try #require(try Engine.preview(selected).first)
        var settings = Configuration()
        settings.folders = [selected]
        try reopen().repository.commit(settings, replacing: Configuration())
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func reopen() throws -> FileCoordinator {
        let store = try Store(directory: root, testing: true)
        return FileCoordinator(repository: FolderRepository(store), files: LiveFileOperations())
    }

    func interruptMove(afterRename: Bool) throws -> Activity {
        let coordinator = try reopen()
        var entry = Activity(folderID: folder.id, ruleName: plan.ruleName,
                             source: plan.source.lastPathComponent, destination: plan.displayDestination)
        entry.batchID = batch
        entry.automatic = true
        let receipt = try Engine.prepare(plan)
        entry.receipt = receipt
        try coordinator.stage(entry)
        if afterRename { _ = try Engine.perform(receipt) }
        return entry
    }

    func checkEncrypted() throws {
        let directory = root.appending(component: "Testing.sqlite.stores")
        let files = try #require(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]))
        var checked = false
        for case let url as URL in files where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            let bytes = try Data(contentsOf: url)
            checked = checked || !bytes.isEmpty
            for value in [folder.path, plan.source.lastPathComponent, plan.ruleName, batch.uuidString] {
                #expect(bytes.range(of: Data(value.utf8)) == nil)
            }
        }
        #expect(checked)
    }

    func verifyOnce(_ entry: Activity) throws {
        let coordinator = try reopen()
        #expect(try coordinator.reconcile() == nil)
        #expect(try coordinator.repository.history() == [entry])
    }
}

@Suite struct JournalTests {
    @Test @MainActor func quitCheckpointIsEncryptedConsumedOnceAndRemovedOnPauseOrRemoval() async throws {
        let f = try JournalFixture()
        var folder = f.folder
        folder.includeExisting = false
        var config = Configuration()
        config.folders = [folder]
        func runtime(_ coordinator: FileCoordinator) -> AutomationRuntime {
            let watcher = ArrivalWatcher(onArrival: { _, _ in }, onIssue: { _, message in Issue.record("\(message)") })
            return AutomationRuntime(repository: coordinator.repository, coordinator: coordinator,
                                     watcher: watcher, report: { _ in })
        }
        do {
            let coordinator = try f.reopen()
            let repository = coordinator.repository
            try repository.commit(config, replacing: repository.load())
            let original = runtime(coordinator)
            defer { original.shutdown() }
            try await original.start(folder)
            try original.checkpoint()
        }
        try f.checkEncrypted()

        let offline = f.plan.source.deletingLastPathComponent().appending(component: "Offline.pdf")
        try f.bytes.write(to: offline)
        let coordinator = try f.reopen()
        let resumed = coordinator.repository
        let checkpoint = try #require(try resumed.records.read().checkpoints.first)
        let restarted = runtime(coordinator)
        defer { restarted.shutdown() }
        try await restarted.start(folder, checkpoint: checkpoint)
        #expect(try resumed.records.read().checkpoints.isEmpty)
        let pending = try resumed.pending(in: folder.id)
        #expect(Array(pending.keys) == [offline.lastPathComponent])
        #expect(throws: StorageError.self) { try resumed.admit(pending, in: folder, consuming: checkpoint) }

        try resumed.saveCheckpoints([checkpoint])
        var paused = config
        paused.folders[0].watching = false
        try resumed.commit(paused, replacing: config)
        #expect(try resumed.records.read().checkpoints.isEmpty)
        #expect(try resumed.pending(in: folder.id).isEmpty)
        try resumed.commit(config, replacing: paused)
        try resumed.saveCheckpoints([checkpoint])
        try resumed.commit(Configuration(), replacing: config)
        #expect(try resumed.records.read().checkpoints.isEmpty)
    }

    @Test(arguments: [false, true])
    func interruptionWhileCreatingTheDestinationNeverReplaysTheMove(afterCreation: Bool) throws {
        let f = try JournalFixture()
        let entry = Activity(folderID: f.folder.id, ruleName: f.plan.ruleName,
                             source: f.plan.source.lastPathComponent, destination: f.plan.displayDestination)
        try f.reopen().stage(entry, source: f.plan.original)
        if afterCreation { _ = try Engine.prepare(f.plan) }
        let result = try #require(try f.reopen().reconcile())
        #expect(result.id == entry.id && result.error != nil && !result.canUndo)
        #expect(try Data(contentsOf: f.plan.source) == f.bytes)
        #expect(!FileManager.default.fileExists(atPath: f.plan.destination.path))
        #expect(FileManager.default.fileExists(atPath: f.plan.destination.deletingLastPathComponent().path) == afterCreation)
        try f.verifyOnce(result)
    }

    @Test func interruptionBeforeMoveLeavesSourceAndRecordsFailureOnce() throws {
        let f = try JournalFixture()
        let pending = try f.interruptMove(afterRename: false)
        try f.checkEncrypted()
        let coordinator = try f.reopen()
        #expect(try coordinator.repository.history().isEmpty)
        #expect(throws: StorageError.self) { try coordinator.stage(pending) }
        let recovered = try #require(try coordinator.reconcile())
        #expect(recovered.id == pending.id)
        #expect(recovered.error != nil)
        #expect(!recovered.canUndo)
        #expect(try Data(contentsOf: f.plan.source) == f.bytes)
        #expect(!FileManager.default.fileExists(atPath: f.plan.destination.path))
        let exclusion = try #require(try f.reopen().exclusions(for: f.folder).first)
        #expect(!exclusion.restored)
        #expect(try exclusion.isCurrent(in: f.folder))
        try f.verifyOnce(recovered)
    }

    @Test @MainActor func recoveredMoveCanBeUndoneAfterRelaunchAndStaysExcluded() async throws {
        let f = try JournalFixture()
        let pending = try f.interruptMove(afterRename: true)
        let moved = try #require(try f.reopen().reconcile())
        #expect(moved.id == pending.id)
        #expect(moved.automatic == true)
        #expect(moved.batchID == f.batch)
        #expect(moved.canUndo)
        #expect(try Data(contentsOf: f.plan.destination) == f.bytes)
        try f.verifyOnce(moved)

        let restored = try await f.reopen().undo(moved.id, in: f.folder)
        #expect(restored.undoneAt != nil)
        #expect(!restored.canUndo)
        #expect(try Data(contentsOf: f.plan.source) == f.bytes)
        #expect(!FileManager.default.fileExists(atPath: f.plan.destination.path))
        try f.verifyOnce(restored)
        let coordinator = try f.reopen()
        do {
            _ = try await coordinator.undo(moved.id, in: f.folder)
            Issue.record("An already restored entry must not be reusable")
        } catch is StorageError {}
        try coordinator.repository.clearHistory()
        try f.checkEncrypted()

        let exclusion = try #require(try f.reopen().exclusions(for: f.folder).first)
        #expect(exclusion.restored)
        #expect(try exclusion.isCurrent(in: f.folder))
        #expect(try Engine.preview(f.folder).count == 1)
        try Data("replacement".utf8).write(to: f.plan.source, options: .atomic)
        #expect(try f.reopen().exclusions(for: f.folder).isEmpty)
    }

    @Test(arguments: [false, true])
    @MainActor func interruptedUndoUpdatesTheExistingRecordOnly(afterRename: Bool) async throws {
        let f = try JournalFixture()
        let moved = try await f.reopen().move(f.plan, in: f.folder, batchID: f.batch, automatic: false)
        let receipt = try #require(moved.receipt)
        try f.reopen().stage(moved, reversing: true)
        if afterRename { try Engine.undo(receipt) }

        let recovered = try #require(try f.reopen().reconcile())
        #expect(recovered.id == moved.id)
        #expect((recovered.undoneAt != nil) == afterRename)
        #expect((recovered.undoError == nil) == afterRename)
        #expect(recovered.canUndo == !afterRename)
        #expect(try Data(contentsOf: afterRename ? f.plan.source : f.plan.destination) == f.bytes)
        #expect(try f.reopen().exclusions(for: f.folder).map(\.restored) == (afterRename ? [true] : []))
        try f.verifyOnce(recovered)
    }

    @Test @MainActor func occupiedUndoTargetIsRetryableWithoutReplacingAnything() async throws {
        let f = try JournalFixture()
        let moved = try await f.reopen().move(f.plan, in: f.folder, batchID: f.batch, automatic: true)
        let other = Data("unrelated".utf8)
        try other.write(to: f.plan.source)
        let blocked = try await f.reopen().undo(moved.id, in: f.folder)
        #expect(blocked.undoError != nil)
        #expect(blocked.canUndo)
        #expect(try Data(contentsOf: f.plan.source) == other)
        #expect(try Data(contentsOf: f.plan.destination) == f.bytes)
        try f.verifyOnce(blocked)
        try FileManager.default.removeItem(at: f.plan.source)
        let retried = try await f.reopen().undo(moved.id, in: f.folder)
        #expect(retried.undoneAt != nil)
        #expect(retried.undoError == nil)
        try f.verifyOnce(retried)
    }

    @Test func ambiguousMovePausesTheWatchAndPreservesBothFiles() throws {
        let f = try JournalFixture()
        _ = try f.interruptMove(afterRename: true)
        let other = Data("a new arrival".utf8)
        try other.write(to: f.plan.source)
        let recovered = try #require(try f.reopen().reconcile())
        #expect(recovered.error != nil)
        #expect(!recovered.canUndo)
        #expect(try f.reopen().repository.load().folders.first?.watching == false)
        #expect(try Data(contentsOf: f.plan.source) == other)
        #expect(try Data(contentsOf: f.plan.destination) == f.bytes)
        try f.verifyOnce(recovered)
    }

    @Test @MainActor func journalAndUndoFollowTheSamePlanAsTheEditorAndAutomaticRun() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(component: UUID().uuidString)
        let inbox = root.appending(component: "Inbox")
        try manager.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let stamp = try #require(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2024, month: 10, day: 9)))
        for name in ["A.csv", "B.csv", "C.unknown"] {
            let source = inbox.appending(component: name)
            try Data(name.utf8).write(to: source)
            try manager.setAttributes([.modificationDate: stamp], ofItemAtPath: source.path)
        }
        var rule = Rule(name: "Monthly", extensions: ["csv", "unknown"], destination: "Reports")
        rule.renamePattern = "{month}-{kind}"
        var folder = try WatchedFolder.selected(path: inbox.path)
        folder.rules = [rule]
        var config = Configuration()
        config.folders = [folder]
        let store = try Store(directory: root, testing: true)
        let repository = FolderRepository(store)
        try repository.commit(config, replacing: Configuration())
        let coordinator = FileCoordinator(repository: repository, files: LiveFileOperations())

        let review = try Engine.preview(folder)
        #expect(review.filter { $0.blockedReason != nil }.map(\.source.lastPathComponent) == ["B.csv", "C.unknown"])
        let arrivals = try Engine.preview(folder, only: ["A.csv", "B.csv", "C.unknown"])
        #expect(arrivals == review)
        let plan = try #require(arrivals.first)
        #expect(plan.blockedReason == nil)
        #expect(plan.displayDestination == "Reports/10-Spreadsheet.csv")
        #expect(!manager.fileExists(atPath: plan.destination.deletingLastPathComponent().path))

        let entry = try await coordinator.move(plan, in: folder, batchID: UUID(), automatic: true)
        #expect(entry.error == nil)
        #expect(entry.destination == plan.displayDestination)
        #expect(try Data(contentsOf: plan.destination) == Data("A.csv".utf8))
        #expect(try repository.history().first == entry)
        let restored = try await coordinator.undo(entry.id, in: folder)
        #expect(restored.undoneAt != nil)
        #expect(!manager.fileExists(atPath: plan.destination.path))
        for name in ["A.csv", "B.csv", "C.unknown"] {
            #expect(try Data(contentsOf: inbox.appending(component: name)) == Data(name.utf8))
        }
    }
}
