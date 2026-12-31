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
