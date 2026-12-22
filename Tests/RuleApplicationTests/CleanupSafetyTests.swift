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

        func plan(now: Date = .now) throws -> Plan {
            let target = try Destination.selected(path: bin.path)
            return try #require(Engine.scan(folder, now: now, resolveTrash: { _ in target }).first)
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

    @Test @MainActor func restoredTrashMoveStaysProtectedAcrossStoreReopens() async throws {
        let f = try Fixture()
        let plan = try f.plan()
        let result = try await f.coordinator().move(plan, in: f.folder, batchID: UUID(), automatic: true)
        #expect(result.trashed == true && result.destination == "Trash/" + f.file)
        #expect(try Data(contentsOf: plan.destination) == f.bytes)
        let reverted = try await f.coordinator().undo(result.id, in: f.folder)
        #expect(reverted.undoneAt != nil)
        #expect(try Data(contentsOf: f.source) == f.bytes)
        #expect(try f.coordinator().exclusions(for: f.folder).map(\.restored) == [true])
    }

    @Test @MainActor func staleAgePlanIsCheckedAgainAtExecution() async throws {
        let f = try Fixture()
        f.folder.rules = [RuleTemplate.cleanup.draft(existing: [])]
        let future = Date(timeIntervalSinceNow: 45 * 86400)
        let plan = try f.plan(now: future)
        try #require(plan.blockedReason == nil)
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
