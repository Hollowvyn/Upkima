import RuleApplication
import CryptoKit
import Foundation
import Testing
@testable import RuleCore
@testable import MacFileSystem
@testable import LocalStore

/// Each test owns a database and a watched folder. Closing the store between
/// steps simulates quitting after the intent or rename but before completion.
private final class JournalFixture {
    let root: URL
    let folder: WatchedFolder
    let plan: Plan
    let bytes = Data("original".utf8)
    let batch = UUID()
    var database: URL { root.appending(component: "Testing.sqlite") }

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
        try reopen().save(settings)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func reopen() throws -> Store {
        try Store(directory: root, testing: true)
    }

    func interruptMove(afterRename: Bool) throws -> Activity {
        let store = try reopen()
        var entry = Activity(folderID: folder.id, ruleName: plan.ruleName,
                             source: plan.source.lastPathComponent, destination: plan.displayDestination)
        entry.batchID = batch
        entry.automatic = true
        let receipt = try Engine.prepare(plan)
        entry.receipt = receipt
        try store.begin(entry, reversing: false)
        if afterRename { _ = try Engine.perform(receipt) }
        return entry
    }

    func checkEncrypted() throws {
        let db = try storeBytes(root)
        for value in [folder.path, plan.source.lastPathComponent, plan.ruleName, batch.uuidString] {
            #expect(db.range(of: Data(value.utf8)) == nil)
        }
    }

    func verifyOnce(_ entry: Activity) throws {
        let store = try reopen()
        #expect(try store.reconcile() == nil)
        #expect(try store.history() == [entry])
    }
}

@Suite struct JournalTests {
    @Test @MainActor func quitCheckpointIsEncryptedConsumedOnceAndRemovedOnPauseOrRemoval() async throws {
        let f = try JournalFixture()
        var folder = f.folder
        folder.includeExisting = false
        var config = Configuration()
        config.folders = [folder]
        let watcher = ArrivalWatcher(onArrival: { _, _ in }, onIssue: { _, message in Issue.record("\(message)") })
        try await watcher.start(folder)
        defer { watcher.stop(folder.id) }
        let checkpoint = try #require(watcher.checkpoint(folderID: folder.id))
        let store = try f.reopen()
        try store.save(config)
        try store.saveCheckpoints([checkpoint])
        try f.checkEncrypted()
        #expect(try f.reopen().takeCheckpoints() == [checkpoint])
        #expect(try f.reopen().takeCheckpoints().isEmpty)
        try store.saveCheckpoints([checkpoint])
        config.folders[0].watching = false
        try store.save(config)
        #expect(try store.takeCheckpoints().isEmpty)
        config.folders[0].watching = true
        try store.save(config)
        try store.saveCheckpoints([checkpoint])
        try store.save(Configuration())
        #expect(try store.takeCheckpoints().isEmpty)
    }

    @Test(arguments: [false, true])
    func interruptionWhileCreatingTheDestinationNeverReplaysTheMove(afterCreation: Bool) throws {
        let f = try JournalFixture()
        let entry = Activity(folderID: f.folder.id, ruleName: f.plan.ruleName,
                             source: f.plan.source.lastPathComponent, destination: f.plan.displayDestination)
        try f.reopen().stage(entry, source: #require(f.plan.stagingSource))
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
        let store = try f.reopen()
        #expect(try store.history().isEmpty)
        #expect(throws: StorageError.self) { try store.begin(pending, reversing: false) }
        let recovered = try #require(try store.reconcile())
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
        let store = try f.reopen()
        do {
            _ = try await store.undo(moved.id, in: f.folder)
            Issue.record("An already restored entry must not be reusable")
        } catch is StorageError {}
        try store.clearHistory()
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
        try f.reopen().begin(moved, reversing: true)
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
        #expect(try f.reopen().load().folders.first?.watching == false)
        #expect(try Data(contentsOf: f.plan.source) == other)
        #expect(try Data(contentsOf: f.plan.destination) == f.bytes)
        try f.verifyOnce(recovered)
    }

    @Test func legacyDatabasePreservesRulesAndHistoryWithoutGrantingUndo() throws {
        let f = try JournalFixture()
        // Build a version 1 database with the original payloads. New optional
        // properties are intentionally absent, even if their defaults change.
        let legacy = f.root.appending(component: "Legacy.sqlite")
        let id = UUID()
        do {
            let db = try StoreDatabase(url: legacy)
            try db.execute("CREATE TABLE settings(id INTEGER PRIMARY KEY CHECK(id=1), record BLOB NOT NULL)")
            try db.execute("CREATE TABLE history(id INTEGER PRIMARY KEY, record BLOB NOT NULL)")
            try db.execute("PRAGMA user_version = 1")
            func seal(_ json: [String: Any], kind: String) throws -> Data {
                let data = try JSONSerialization.data(withJSONObject: json)
                let box = try AES.GCM.seal(data, using: StoreKey.testKey, authenticating: Data(kind.utf8))
                return try #require(box.combined)
            }
            let rule: [String: Any] = ["id": id.uuidString, "name": "PDFs", "extensions": ["pdf"],
                                       "contains": "", "destination": "Filed", "prefix": "", "enabled": true]
            let folder: [String: Any] = ["id": f.folder.id.uuidString, "path": f.folder.path,
                                         "watching": true, "rules": [rule]]
            let settings = try seal(["folders": [folder], "checkUpdates": false], kind: "configuration-v1")
            let history = try seal(["id": id.uuidString, "date": 100, "folderID": f.folder.id.uuidString,
                                    "ruleName": "PDFs", "source": "a.pdf", "destination": "Filed/a.pdf"],
                                   kind: "activity-v1")
            try SQLiteStatement(db.handle, "INSERT INTO settings VALUES(1,?)").run(settings)
            try SQLiteStatement(db.handle, "INSERT INTO history VALUES(1,?)").run(history)
        }
        let store = try Store(directory: f.root, filename: "Legacy.sqlite") { isNew in
            #expect(!isNew)
            return StoreKey.testKey
        }
        #expect(try StoreDatabase(url: legacy).scalar("PRAGMA user_version") == 4)
        let folder = try #require(try store.load().folders.first)
        #expect(folder.watching)
        #expect(folder.includeExisting != true)
        #expect(folder.rules.first?.extensions == ["pdf"])
        let entry = try #require(try store.history().first)
        #expect(entry.id == id)
        #expect(!entry.canUndo)
        #expect(try store.reconcile() == nil)
        #expect(try store.exclusions(for: folder).isEmpty)
    }
}
