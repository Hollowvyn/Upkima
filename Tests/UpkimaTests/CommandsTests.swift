import AppKit
import FolderFeatures
import MacFileSystem
import RuleCore
import ServiceManagement
import Testing
@testable import Upkima

@MainActor
struct CommandsTests {
    @Test func pendingLoginExplainsWhyTheRequestedWatchWillNotStart() {
        let pending = LoginItemPresentation(status: .requiresApproval)
        #expect(pending.requested)
        #expect(pending.approvalMessage?.contains("won’t start") == true)
        for status in [SMAppService.Status.enabled, .notRegistered, .notFound] {
            let item = LoginItemPresentation(status: status)
            #expect(item.requested == (status == .enabled))
            #expect(item.approvalMessage == nil)
        }
    }

    @Test func commandSearchStillTogglesWhenGlobalRegistrationFails() throws {
        let model = AppSession(directory: .temporaryDirectory, testing: true)
        model.work = nil
        model.hotkeyWorks = false
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "k",
            charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
        #expect(model.handle(event))
        #expect(model.showCommands)
        #expect(model.handle(event))
        #expect(!model.showCommands)
    }

    @Test func typingResetsSelectionBeforeReturnAndEmptyResultsDoNothing() {
        let model = AppSession(directory: .temporaryDirectory, testing: true)
        model.work = nil
        model.palette()
        model.moveCommandSelection(by: 1)
        #expect(model.selectedCommandID == model.commands[1].id)

        model.search = "no such command"
        model.moveCommandSelection(by: 1)
        model.runCommand()
        #expect(model.showCommands)
        #expect(model.selectedCommandID == nil)

        model.search = "SeTtInGs"
        model.runCommand()
        #expect(model.destination == .settings)
        #expect(!model.showCommands)
    }

    @Test func identicalRulesRemainDistinctAndRemovedSelectionsNeverRunAnotherCommand() async throws {
        let directory = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppSession(directory: directory, testing: true)
        await model.open()
        let rules = (0..<2).map { _ in Rule(name: "Invoices", extensions: ["pdf"], destination: "Filed") }
        let folder = WatchedFolder(path: "/Inbox", rules: rules)
        var config = Configuration()
        config.folders = [folder]
        try #require(model.save(config))
        model.select(folder.id)
        model.palette()
        model.search = "Edit Invoices"
        try #require(model.commands.count == 2)
        let ids = model.commands.map(\.id)
        #expect(ids[0] != ids[1])

        model.moveCommandSelection(by: 1)
        try #require(model.changeRules { $0.removeLast() })
        model.runCommand()
        #expect(model.showCommands)
        #expect(model.sheet == nil)
        model.runCommand(id: ids[0])
        guard case .editor(let rule) = model.sheet else {
            Issue.record("Clicking the remaining command should open the editor")
            return
        }
        #expect(rule?.id == rules[0].id)
    }

    @Test func appUpdatesDisablesFolderActionsAndSettingsReturnsToUpdates() async throws {
        let directory = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppSession(directory: directory.appending(component: "Store"), testing: true)
        await model.open()
        let inbox = directory.appending(component: "Inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: false)
        let receipt = inbox.appending(component: "Receipt.pdf")
        try Data().write(to: receipt)
        var folder = try WatchedFolder.selected(path: inbox.path)
        folder.rules = [Rule(name: "Receipts", extensions: ["pdf"], destination: "Filed")]
        var config = Configuration()
        config.folders = [folder]
        try #require(model.save(config))
        model.select(folder.id)
        let review = await PreviewSelection.prepare(try Engine.review(folder))
        model.review = review
        model.select(folder.id, page: .preview)
        try #require(review.selectedCount == 1)
        model.showAppUpdates()
        #expect(!model.commandChoices.contains { $0.title.contains("Move ") || $0.title == "Preview matches" })
        for key in ["\r", "n"] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: 0, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0))
            #expect(!model.handle(event))
        }
        model.applySelection()
        #expect(!model.busy && model.sheet == nil && model.history.isEmpty)
        #expect(FileManager.default.fileExists(atPath: receipt.path))
        model.showSettings()
        try #require(model.destination == .settings)
        model.closeSettings()
        #expect(model.destination == .appUpdates)
    }

    @Test func appUpdateNotificationWaitsForStartupOrAnOpenEditor() async throws {
        let directory = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppSession(directory: directory, testing: true)
        model.showAppUpdates()
        #expect(model.destination == .folder)
        await model.open()
        try #require(model.failure == nil)
        #expect(model.destination == .appUpdates)
        let folder = WatchedFolder(path: "/Inbox")
        var config = Configuration()
        config.folders = [folder]
        try #require(model.save(config))
        model.select(folder.id)
        model.newRule()
        model.showAppUpdates()
        #expect(model.sheet != nil && model.destination == .folder)
        try #require(try model.saveRule(Rule(name: "PDFs", extensions: ["pdf"], destination: "Filed")))
        model.sheet = nil
        model.sheetClosed()
        #expect(model.destination == .appUpdates)
    }
}
