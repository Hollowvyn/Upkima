import Foundation
import MacFileSystem
import RuleApplication
import RuleCore
import Testing
@testable import FolderFeatures
@testable import Upkima

@MainActor
struct AppSessionRulesTests {
    @Test func protectingInsideAnApplicationBlocksReplacingItsBundle() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "Applications/Example.app")
        let data = app.appending(component: "Contents")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let model = AppSession(directory: root.appending(component: "Store"), testing: true)
        await model.open()
        #expect(try model.applicationProtection.allowsReplacement(at: app.path))
        try #require(model.addProtectedDirectory(data))
        #expect(try !model.applicationProtection.allowsReplacement(at: app.path))
        #expect(try model.applicationProtection.allowsReplacement(at: root.appending(path: "Applications/Other.app").path))
        #expect(try model.repository?.load().protectedDirectoryPaths == model.config.protectedDirectoryPaths)
    }

    @Test func copiesAreOrderedIndependentAndRequireFreshDestinationApproval() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let targetURL = root.appending(component: "Work")
        try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: true)
        let model = AppSession(directory: root.appending(component: "Store"), testing: true)
        await model.open()
        let first = Rule(name: "Invoices", extensions: ["pdf"], destination: "Filed")
        var last = Rule(name: "Invoices", extensions: ["txt"], destination: "")
        last.externalDestination = try Destination.selected(path: root.path)
        let source = WatchedFolder(path: "/Inbox", rules: [first, RuleTemplate.cleanup.draft(existing: []), last])
        var target = try WatchedFolder.selected(path: targetURL.path)
        target.rules = [RuleTemplate.invoices.draft(existing: [])]
        var config = Configuration()
        config.folders = [source, target]
        try #require(model.save(config))
        try Data().write(to: targetURL.appending(component: "failed.pdf"))
        let failed = try #require(try WatchExclusion.capture(target, filename: "failed.pdf", restored: false))
        try model.repository?.records.transaction { $0.exclusions = [failed] }
        model.select(source.id)
        model.beginRuleCopy(first)
        let token = try #require(model.presentedSheet?.id)
        #expect(throws: StorageError.self) { try model.copyRules([first.id, UUID()], to: target, presentation: token) }
        #expect(throws: StorageError.self) { try model.copyRules([first.id], to: source, presentation: token) }
        #expect(model.config == config)
        try model.copyRules([last.id, first.id], to: target, presentation: token)
        let copied = try #require(model.folder?.rules)
        try #require(copied.count == 3)
        #expect(copied[0] == target.rules[0])
        #expect(copied[1].destination == "Filed" && copied[1].extensions == ["pdf"])
        #expect(copied[2].externalDestination == nil && copied[2].needsDestination == true)
        #expect(copied.dropFirst().allSatisfy { !$0.enabled && $0.name == "Invoices" })
        #expect(Set((source.rules + copied).map(\.id)).count == 6)
        #expect(try model.repository?.records.read().exclusions == [failed])
        #expect(throws: StorageError.self) { try model.copyRules([first.id], to: target, presentation: token) }
        model.updateRule(copied[2], at: 2, in: target.id, change: .enabled(true))
        #expect(model.folder?.rules[2].enabled == false)
        try #require(model.changeRules { $0[1].name = "Work invoices" })
        #expect(model.config.folders[0] == source)
        model.select(source.id)
        model.updateRule(first, at: 0, in: source.id, change: .delete)
        #expect(try model.repository?.load().folders[1].rules[1].name == "Work invoices")
    }

    @Test func legacyFoldersAndInvalidGroupEdits() throws {
        let legacy = Data(#"{"folders":[],"checkUpdates":false}"#.utf8)
        var config = try JSONDecoder().decode(Configuration.self, from: legacy)
        #expect(config.sidebarGroups.isEmpty)
        let folder = WatchedFolder(path: "/Inbox")
        config.folders = [folder]
        try config.setGroup(FolderGroup(name: "  Work  ", members: [folder.id]))
        #expect(config.sidebarGroups.first?.name == "Work")
        let original = config
        for invalid in [FolderGroup(name: "work"), FolderGroup(name: "  "),
                        FolderGroup(name: "Other", members: [UUID()])] {
            #expect(throws: RuleError.self) { try config.setGroup(invalid) }
            #expect(config == original)
        }
        config.removeFolder(id: folder.id)
        #expect(config.sidebarGroups.first?.members.isEmpty == true)
    }

    @Test func rowActionsRespectFolderPositionAndDestination() async throws {
        let directory = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppSession(directory: directory, testing: true)
        await model.open()
        let first = Rule(name: "Invoices", extensions: ["pdf"], destination: "Filed")
        var second = Rule(name: "Notes", extensions: ["txt"], destination: "Notes")
        second.enabled = false
        second.needsDestination = true
        let folder = WatchedFolder(path: "/Inbox", rules: [first, second])
        var config = Configuration()
        config.folders = [folder]
        try #require(model.save(config))
        model.select(folder.id)

        model.updateRule(first, at: 0, in: UUID(), change: .delete)
        model.updateRule(first, at: 0, in: folder.id, change: .moveUp)
        model.updateRule(second, at: 1, in: folder.id, change: .enabled(true))
        #expect(model.folder?.rules == [first, second])
        model.updateRule(first, at: 0, in: folder.id, change: .moveDown)
        model.updateRule(first, at: 0, in: folder.id, change: .delete)
        #expect(model.folder?.rules == [second, first])
        model.updateRule(first, at: 1, in: folder.id, change: .enabled(false))
        model.updateRule(second, at: 0, in: folder.id, change: .delete)
        model.updateRule(first, at: 1, in: folder.id, change: .delete)
        #expect(model.folder?.rules.count == 1)
        #expect(model.folder?.rules.first?.id == first.id)
        #expect(model.folder?.rules.first?.enabled == false)
    }

    @Test func importUsesThePresentedBackupAndKeepsTheChosenFolder() async throws {
        let directory = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppSession(directory: directory, testing: true)
        await model.open()
        let folder = WatchedFolder(path: "/Inbox")
        let other = WatchedFolder(path: "/Other")
        var config = Configuration()
        config.folders = [folder, other]
        try #require(model.save(config))
        model.select(folder.id)
        model.showSettings()

        let rule = RuleTemplate.invoices.draft(existing: [])
        var backup = Configuration()
        backup.folders = [WatchedFolder(path: "/Export", rules: [rule])]
        model.sheet = .restore(Backup(backup))
        model.select(other.id)
        model.confirmImport(source: -1)
        #expect(model.selection == folder.id)
        #expect(model.sheet != nil)
        #expect(model.folder?.rules.isEmpty == true)

        model.confirmImport(source: 0)
        model.confirmImport(source: 0)
        let imported = try #require(model.folder?.rules.first)
        #expect(model.sheet == nil && model.destination == .folder)
        #expect(model.folder?.rules.count == 1)
        #expect(!imported.enabled && imported.id != rule.id)
        #expect(model.config.folders[1].rules.isEmpty)
    }

    @Test func staleEditorCannotSaveIntoADifferentDraft() async throws {
        let directory = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppSession(directory: directory, testing: true)
        await model.open()
        let original = RuleTemplate.invoices.draft(existing: [])
        let folder = WatchedFolder(path: "/Inbox", rules: [original])
        var config = Configuration()
        config.folders = [folder]
        try #require(model.save(config))
        model.select(folder.id)
        model.editRule(original, in: UUID())
        #expect(model.sheet == nil)
        model.editRule(original, in: folder.id)
        let stale = model.screen(for: folder)
        let presentation = try #require(model.presentedSheet?.id)
        model.startTemplate(.cleanup)
        #expect(try !model.saveRule(RuleTemplate.cleanup.draft(existing: [])))
        #expect(model.folder?.rules == [original])

        var changed = original
        changed.name = "Receipts"
        #expect(try model.saveRule(changed))
        model.dismissSheet(presentation)
        model.editRule(changed, in: folder.id)
        model.dismissSheet(presentation)
        #expect(model.sheet != nil)
        #expect(throws: StorageError.self) { try stale.save(original, nil) }
        #expect(model.folder?.rules == [changed])
        model.sheet = nil
    }

    @Test func archiveReviewSettingsPauseWatchingAndRequireTrashApproval() async throws {
        let directory = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let intake = directory.appending(component: "Intake")
        try FileManager.default.createDirectory(at: intake, withIntermediateDirectories: true)
        let model = AppSession(directory: directory.appending(component: "Store"), testing: true)
        await model.open()
        defer { model.runtime?.shutdown() }
        var folder = try WatchedFolder.selected(path: intake.path)
        var rule = RuleTemplate.cleanup.draft(existing: [])
        rule.datedArchive = true
        folder.rules = [rule]
        folder.watching = true
        var config = Configuration()
        config.folders = [folder]
        try #require(model.save(config))
        model.select(folder.id)

        model.changeArchiveRetention(30)
        let reviewed = try #require(model.folder)
        #expect(reviewed.archiveRetentionDays == 30)
        #expect(!reviewed.watching)
        #expect(model.canPreview)
        #expect(!model.approveAutomaticTrash(reviewed))

        model.changeArchiveRetention(nil)
        let disabled = try #require(model.folder)
        #expect(disabled.archiveRetentionDays == nil)
        #expect(!disabled.watching)
        #expect(model.approveAutomaticTrash(disabled))
    }
}
