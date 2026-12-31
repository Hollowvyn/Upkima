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
        let file = "Upkima-probe-\(UUID()).txt"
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

    @Test(arguments: ["Library/Application Support/Synthetic App", "Library/Widgets/Clock.wdgt/Contents",
                      "Library/PreferencePanes/Example.prefPane/Contents", "Library/Audio/Plug-Ins/VST3/Synth.vst3"])
    @MainActor func automaticAgeCleanupWillNotStartInsideApplicationData(_ relative: String) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        let support = root.appending(path: relative)
        let protectedReason = relative.contains("Application Support") ? "Protected application data" : "Protected application component"
        try files.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let database = support.appending(component: "History.db")
        let bytes = Data("synthetic application history".utf8)
        try bytes.write(to: database)
        try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -90 * 86_400)], ofItemAtPath: database.path)
        var folder = try WatchedFolder.selected(path: support.path)
        var rule = Rule(name: "Remove old DB files", extensions: ["db"], destination: "")
        rule.trash = true
        var limits = Conditions()
        limits.age = .older
        limits.days = "30"
        rule.conditions = limits
        folder.rules = [rule]
        folder.watching = true
        folder.includeExisting = true
        let watcher = ArrivalWatcher(onArrival: { _, _ in Issue.record("An application file reached automatic cleanup") },
                                     onIssue: { _, reason in #expect(reason.contains(protectedReason)) })
        defer { watcher.stop(folder.id) }
        do {
            try await watcher.start(folder, includingExisting: true)
            Issue.record("A protected folder watch started")
        } catch {
            #expect(error.localizedDescription.contains(protectedReason))
        }
        #expect(try Engine.preview(folder).isEmpty)
        #expect(try Data(contentsOf: database) == bytes)
    }

    @Test @MainActor func currentUserProtectionIsRevalidatedAndCannotChangeDuringAJournaledMove() async throws {
        let fixture = try Fixture()
        let store = try Store(directory: fixture.root.appending(component: "ProtectionStore"), testing: true)
        let repository = FolderRepository(store)
        var configuration = Configuration()
        configuration.folders = [fixture.folder]
        try repository.commit(configuration, replacing: Configuration())
        let coordinator = FileCoordinator(repository: repository, files: LiveFileOperations(userProtectedDirectories: {
            try repository.load().protectedDirectoryPaths
        }))
        let plan = try fixture.plan()
        let entry = Activity(folderID: fixture.folder.id, ruleName: plan.ruleName, source: fixture.file, destination: plan.displayDestination)
        try coordinator.stage(entry, source: plan.original, expected: fixture.folder)

        var protected = configuration
        protected.protectedDirectoryPaths = [fixture.inbox.path]
        #expect(throws: StorageError.self) { try repository.commit(protected, replacing: configuration) }
        _ = try coordinator.reconcile()
        try repository.commit(protected, replacing: configuration)

        let moved = try await coordinator.move(plan, in: fixture.folder, batchID: UUID(), automatic: false)
        #expect(moved.error?.contains("Protected by your settings") == true)
        #expect(!moved.canUndo)
        #expect(try Data(contentsOf: fixture.source) == fixture.bytes)
        #expect(!fixture.manager.fileExists(atPath: plan.destination.path))
        #expect(try repository.records.read().intent == nil)
    }

    @Test @MainActor func registeredArchiveRootBlocksStaleFolderPlansUndoAndProtectionRetirement() async throws {
        let fixture = try Fixture()
        let store = try Store(directory: fixture.root.appending(component: "ArchiveProtectionStore"), testing: true)
        let repository = FolderRepository(store)
        var config = Configuration()
        config.folders = [fixture.folder]
        try repository.commit(config, replacing: Configuration())
        let coordinator = FileCoordinator(repository: repository, files: LiveFileOperations(userProtectedDirectories: {
            try repository.load().effectiveProtectedDirectoryPaths
        }))
        let plan = try fixture.plan()
        let entry = Activity(folderID: fixture.folder.id, ruleName: plan.ruleName, source: fixture.file, destination: plan.displayDestination)
        try coordinator.stage(entry, source: plan.original, expected: fixture.folder)
        var protected = config
        protected.setApplicationBackupLocation(ApplicationBackupLocation(path: fixture.inbox.path, approvalToken: "fixture"))
        #expect(throws: StorageError.self) { try repository.commit(protected, replacing: config) }
        _ = try coordinator.reconcile()

        // Complete an old receipt before selecting that directory for archive
        // storage, then ensure both new moves and Undo respect current policy.
        let moved = try await coordinator.move(plan, in: fixture.folder, batchID: UUID(), automatic: false)
        #expect(moved.canUndo)
        try repository.commit(protected, replacing: config)
        var relocated = protected
        relocated.setApplicationBackupLocation(nil)
        try repository.commit(relocated, replacing: protected)
        #expect(throws: StorageError.self) { try repository.commit(config, replacing: relocated) }
        let undone = try await coordinator.undo(moved.id, in: fixture.folder)
        #expect(undone.undoError?.contains("Protected by your settings") == true)
        #expect(try Data(contentsOf: plan.destination) == fixture.bytes)
        #expect(!fixture.manager.fileExists(atPath: fixture.source.path))
        let preview = try Engine.review(fixture.folder, userProtectedDirectories: repository.load().effectiveProtectedDirectoryPaths)
        #expect(preview.plans.isEmpty)
    }

    @Test func pendingHealthRecoveryBlocksProtectionChangesButNotUnrelatedSettings() throws {
        let fixture = try Fixture()
        let store = try Store(directory: fixture.root.appending(component: "HealthProtectionStore"), testing: true)
        let repository = FolderRepository(store)
        var config = Configuration()
        config.folders = [fixture.folder]
        try repository.commit(config, replacing: Configuration())
        // The application-management actor owns its encrypted payload. The
        // folder repository reads only these authenticated pending markers.
        let pending = Data("{\"version\":3,\"health\":{\"pending\":{\"plan\":{}}}}".utf8)
        try store.saveApplicationManagement(pending, replacing: nil)
        var protected = config
        protected.protectedDirectoryPaths = [fixture.inbox.path]
        #expect(throws: StorageError.self) { try repository.commit(protected, replacing: config) }

        var unrelated = config
        unrelated.checkUpdates = true
        try repository.commit(unrelated, replacing: config)
        #expect(try repository.load() == unrelated)
        let finished = Data("{\"version\":3,\"health\":{\"pending\":null}}".utf8)
        try store.saveApplicationManagement(finished, replacing: pending)
        protected.checkUpdates = true
        try repository.commit(protected, replacing: unrelated)
        #expect(try repository.load() == protected)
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
