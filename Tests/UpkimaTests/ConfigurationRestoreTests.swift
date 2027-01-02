import Foundation
import MacFileSystem
import RuleApplication
import RuleCore
import Testing
@testable import Upkima

private struct RejectRestore: RecordStore {
    let state: StoreRecords
    func read() throws -> StoreRecords { state }
    func transaction<T>(_ body: (inout StoreRecords) throws -> T) throws -> T {
        var draft = state
        _ = try body(&draft)
        #expect(draft.configuration != state.configuration)
        throw StorageError("Simulated commit failure")
    }
}

@MainActor
struct ConfigurationRestoreTests {
    @Test func portableBackupRequiresLocalApprovalAndRestoresOrderedGroupsPaused() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appending(component: "Store")
        let model = AppSession(directory: store, testing: true)
        await model.open()
        defer { model.runtime?.shutdown() }
        for name in ["Old", "First", "Second", "Outside"] {
            try FileManager.default.createDirectory(at: root.appending(component: name), withIntermediateDirectories: true)
        }
        model.add(root.appending(component: "Old"))
        model.add(root.appending(component: "First"))
        let before = model.config
        var config = Configuration()
        config.checkUpdates = true
        for name in ["Second", "First"] {
            var folder = try WatchedFolder.selected(path: root.appending(component: name).path)
            folder.watching = true
            var rule = Rule(name: "Receipts", extensions: ["pdf"], destination: "")
            rule.externalDestination = try Destination.selected(path: root.appending(component: "Outside").path)
            folder.rules = [rule]
            config.folders.append(folder)
        }
        var group = FolderGroup(name: "Studio", members: [config.folders[1].id])
        group.collapsed = true
        try config.setGroup(group)
        try config.setGroup(FolderGroup(name: "Archive", members: [config.folders[0].id]))
        let bytes = try Backup(config, wholeConfiguration: true).encoded()
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(!text.contains("selection") && !text.contains("volumeID") && !text.contains("stamp") && !text.contains("history"))
        let draft = try ConfigurationReview(data: bytes, current: before, protectedPath: store.path)
        #expect(draft.removed.count == 1 && draft.replaced.count == 1 && draft.paths.count == 3)
        model.restoreReview = draft
        model.restoreReview = nil
        #expect(throws: PolicyError.self) { try model.applyConfiguration(draft) }
        #expect(try model.repository?.load() == before)
        model.restoreReview = draft
        #expect(throws: PolicyError.self) { try model.applyConfiguration(draft) }
        for path in draft.paths { try draft.approve(path, selected: URL(filePath: path)) }
        let live = model.rules
        model.rules = RuleService(repository: FolderRepository(RejectRestore(state: StoreRecords(configuration: before))),
                                  protectedPath: store.path)
        #expect(throws: StorageError.self) { try model.applyConfiguration(draft) }
        #expect(model.config == before)
        #expect(try model.repository?.load() == before)
        model.rules = live
        try model.applyConfiguration(draft)
        #expect(model.config.folders.map(\.title) == ["Second", "First"])
        #expect(model.config.sidebarGroups.map(\.name) == ["Studio", "Archive"])
        #expect(model.config.sidebarGroups[0].members == [before.folders[1].id])
        #expect(model.config.sidebarGroups[0].collapsed)
        #expect(!model.config.checkUpdates && model.config.folders.allSatisfy { !$0.watching })
        #expect(model.active.isEmpty && model.history.isEmpty)
        #expect(try model.repository?.load() == model.config)
        try model.undoConfiguration()
        #expect(model.config == before)
        #expect(try model.repository?.load() == before)
    }

    @Test func rejectsInvalidAndDuplicateRulesAndReadsLegacyConfiguration() throws {
        var config = Configuration()
        let rule = Rule(name: "Invoices", extensions: ["pdf"], destination: "Filed")
        config.folders = [WatchedFolder(path: "/Inbox", rules: [rule])]
        let legacy = try Backup(config).encoded()
        let draft = try ConfigurationReview(data: legacy, current: Configuration(), protectedPath: "/Store")
        #expect(draft.incoming.folders.count == 1)
        config.folders[0].rules.append(rule)
        #expect(throws: PolicyError.self) {
            try ConfigurationReview(data: Backup(config, wholeConfiguration: true).encoded(),
                                    current: Configuration(), protectedPath: "/Store")
        }
        config.folders[0].rules = [Rule(name: "Bad", extensions: ["pdf"], destination: "../Escape")]
        #expect(throws: (any Error).self) { try Backup.decode(Backup(config, wholeConfiguration: true).encoded()) }
    }
}
