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

    func verifyOnce(_ entry: Activity) throws {
        let coordinator = try reopen()
        #expect(try coordinator.reconcile() == nil)
        #expect(try coordinator.repository.history() == [entry])
    }
}

@Suite struct JournalTests {
    @Test func ordinaryRenameOutputIsNotRequeuedAfterReopeningButReplacementIs() async throws {
        let f = try JournalFixture()
        let coordinator = try f.reopen()
        var config = try coordinator.repository.load()
        var folder = f.folder
        folder.rules[0].destination = ""
        folder.rules[0].prefix = ""
        folder.rules[0].renameInPlace = true
        folder.rules[0].renamePattern = "Filed-{name}"
        config.folders = [folder]
        try coordinator.repository.commit(config, replacing: coordinator.repository.load())
        let plan = try #require(try Engine.preview(folder).first)
        let original = plan.displaySource
        let name = plan.displayDestination
        try coordinator.repository.admit([original: plan.original], in: folder)
        let candidate = try #require(try coordinator.repository.queue(for: folder.id)?[original])
        let result = try await coordinator.move(plan, in: folder, batchID: f.batch, automatic: true, candidate: candidate.id)
        #expect(result.canUndo)
        let reopened = try f.reopen()
        let output = try #require(result.receipt?.result)
        for _ in 0..<3 {
            try reopened.repository.admit([name: output], in: folder)
            #expect(try reopened.repository.pending(in: folder.id).isEmpty)
        }
        #expect(try reopened.exclusions(for: folder).contains { $0.filename == name })
        try FileManager.default.moveItem(at: plan.destination, to: f.root.appending(component: "original.pdf"))
        try Data("replacement".utf8).write(to: plan.destination)
        let replacement = try #require(try Engine.preview(folder).first?.original)
        try reopened.repository.admit([name: replacement], in: folder)
        #expect(try reopened.repository.pending(in: folder.id)[name] == replacement)
    }

    @Test @MainActor func quitCheckpointAdmitsOfflineArrivalsOnceAndIsDiscardedOnPauseOrRemoval() async throws {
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

    @Test func interruptionAfterCreatingTheDestinationNeverReplaysTheMove() throws {
        let f = try JournalFixture()
        let entry = Activity(folderID: f.folder.id, ruleName: f.plan.ruleName,
                             source: f.plan.source.lastPathComponent, destination: f.plan.displayDestination)
        try f.reopen().stage(entry, source: f.plan.original)
        _ = try Engine.prepare(f.plan)
        let result = try #require(try f.reopen().reconcile())
        #expect(result.id == entry.id && result.error != nil && !result.canUndo)
        #expect(try Data(contentsOf: f.plan.source) == f.bytes)
        #expect(!FileManager.default.fileExists(atPath: f.plan.destination.path))
        try f.verifyOnce(result)
    }

    @Test func interruptionBeforeMoveLeavesSourceAndRecordsFailureOnce() throws {
        let f = try JournalFixture()
        let pending = try f.interruptMove(afterRename: false)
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
        } catch is RuleError {}
        try coordinator.repository.clearHistory()

        let exclusion = try #require(try f.reopen().exclusions(for: f.folder).first)
        #expect(exclusion.restored)
        #expect(try exclusion.isCurrent(in: f.folder))
        #expect(try Engine.preview(f.folder).count == 1)
        try Data("replacement".utf8).write(to: f.plan.source, options: .atomic)
        #expect(try f.reopen().exclusions(for: f.folder).isEmpty)
    }

    @Test @MainActor func undoInterruptedBeforeRenameRemainsRetryable() async throws {
        let f = try JournalFixture()
        let moved = try await f.reopen().move(f.plan, in: f.folder, batchID: f.batch, automatic: false)
        try #require(moved.canUndo)
        try f.reopen().stage(moved, reversing: true)

        let recovered = try #require(try f.reopen().reconcile())
        #expect(recovered.id == moved.id)
        #expect(recovered.undoneAt == nil && recovered.undoError != nil && recovered.canUndo)
        #expect(try Data(contentsOf: f.plan.destination) == f.bytes)
        #expect(!FileManager.default.fileExists(atPath: f.plan.source.path))
        #expect(try f.reopen().exclusions(for: f.folder).isEmpty)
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
}
