import Foundation
import LocalStore
import RuleCore
import Testing
@testable import MacFileSystem
@testable import RuleApplication

@Suite struct CleanupSafetyTests {
    private final class Fixture {
        let manager = FileManager.default
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        let file = "FolderRules-probe-\(UUID()).txt"
        let bytes = Data("Temporary self-cleaning test".utf8)
        var inbox: URL { root.appending(component: "Inbox") }
        var bin: URL { root.appending(component: "SimulatedTrash") }
        var source: URL { inbox.appending(component: file) }
        var folder: WatchedFolder

        init() throws {
            folder = WatchedFolder(path: "/temporary")
            try manager.createDirectory(at: inbox, withIntermediateDirectories: true)
            try manager.createDirectory(at: bin, withIntermediateDirectories: true)
            try bytes.write(to: source)
            folder = try WatchedFolder.selected(path: inbox.path)
            var rule = Rule(name: "Recycle", extensions: ["txt"], destination: "")
            rule.trash = true
            folder.rules = [rule]
        }
        deinit { try? manager.removeItem(at: root) }

        func plan() throws -> Plan {
            let target = try Destination.selected(path: bin.path)
            return try #require(Engine.scan(folder, resolveTrash: { _ in target }).first)
        }

        func coordinator() throws -> FileCoordinator {
            let store = try Store(directory: root.appending(component: "Data"), testing: true)
            var config = Configuration()
            config.folders = [folder]
            let repository = FolderRepository(store)
            try repository.commit(config, replacing: repository.load())
            return FileCoordinator(repository: repository, files: LiveFileOperations())
        }
    }

    @Test @MainActor func simulatedTrashCanUndoAcrossReopenButNeverReplacesANewFile() async throws {
        let f = try Fixture()
        let plan = try f.plan()
        #expect(plan.trash && plan.blockedReason == nil)
        #expect(plan.displayDestination == "Trash/" + f.file)
        let result = try await f.coordinator().move(plan, in: f.folder, batchID: UUID(), automatic: true)
        #expect(result.trashed == true && result.canUndo)
        #expect(try Data(contentsOf: plan.destination) == f.bytes)
        try Data("other".utf8).write(to: f.source)
        let coordinator = try f.coordinator()
        let blocked = try await coordinator.undo(result.id, in: f.folder)
        #expect(blocked.undoError != nil)
        #expect(try Data(contentsOf: f.source) == Data("other".utf8))
        try f.manager.removeItem(at: f.source)
        let reverted = try await coordinator.undo(result.id, in: f.folder)
        #expect(reverted.undoneAt != nil)
        #expect(try Data(contentsOf: f.source) == f.bytes)
        #expect(try coordinator.exclusions(for: f.folder).first?.restored == true)
        #expect(try coordinator.repository.history().count == 1)
    }

    @Test func trashCollisionAndChangedSourceNeverFallBackToDeletion() throws {
        let f = try Fixture()
        let plan = try f.plan()
        let other = Data("other".utf8)
        try other.write(to: plan.destination)
        #expect(try f.plan().blockedReason != nil)
        #expect(throws: RuleError.self) { try Engine.perform(Engine.prepare(plan)) }
        #expect(try Data(contentsOf: plan.destination) == other)
        #expect(try Data(contentsOf: f.source) == f.bytes)
        try f.manager.removeItem(at: plan.destination)
        try other.write(to: f.source, options: .atomic)
        #expect(throws: RuleError.self) { try Engine.perform(Engine.prepare(plan)) }
        #expect(try Data(contentsOf: f.source) == other)
        #expect(!f.manager.fileExists(atPath: plan.destination.path))
    }

    @Test func removedTrashItemCannotBeRestored() throws {
        let f = try Fixture()
        let receipt = try Engine.perform(Engine.prepare(f.plan()))
        try f.manager.removeItem(at: f.bin.appending(component: f.file))
        #expect(throws: RuleError.self) { try Engine.undo(receipt) }
        #expect(!f.manager.fileExists(atPath: f.source.path))
    }

    @Test func guardedBackupDoesNotEnableImportedTrashOrDropRetentions() throws {
        let f = try Fixture()
        f.folder.rules[0].keepNewest = 10
        var config = Configuration()
        config.folders = [f.folder]
        let backup = try Backup.decode(Backup(config).encoded())
        #expect(backup.version == 2)
        let draft = try #require(backup.rules(forIndex: 0).first)
        #expect(draft.trash == true && !draft.enabled)
        #expect(draft.keepNewest == 10)
        #expect(draft.id != f.folder.rules[0].id)
    }

    @Test @MainActor func staleAgePlanIsCheckedAgainAtExecution() async throws {
        let f = try Fixture()
        f.folder.rules = [RuleTemplate.cleanup.draft(existing: [])]
        let future = Date(timeIntervalSinceNow: 45 * 86400)
        let plan = try #require(Engine.preview(f.folder, now: future).first)
        let result = try await f.coordinator().move(plan, in: f.folder, batchID: UUID(), automatic: true)
        #expect(result.error != nil && !result.canUndo)
        #expect(try Data(contentsOf: f.source) == f.bytes)
    }

    // Opt in only. Use a single unique, disposable file and return it with
    // the normal undo path. Never list, purge or retry anything in Trash.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TEST_SYSTEM_TRASH"] == "1"))
    @MainActor func macOSTrashRoundTrip() async throws {
        let f = try Fixture()
        let plan = try #require(Engine.preview(f.folder).first)
        try #require(plan.trash && plan.blockedReason == nil)
        let coordinator = try f.coordinator()
        let moved = try await coordinator.move(plan, in: f.folder, batchID: UUID(), automatic: false)
        try #require(moved.canUndo)
        let restored = try await coordinator.undo(moved.id, in: f.folder)
        #expect(restored.undoneAt != nil)
        #expect(try Data(contentsOf: f.source) == f.bytes)
        #expect(!f.manager.fileExists(atPath: plan.destination.path))
    }
}
