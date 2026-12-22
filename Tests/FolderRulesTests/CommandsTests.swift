import Foundation
import RuleCore
import Testing
@testable import FolderRules

@MainActor
struct CommandsTests {
    @Test func typingResetsSelectionBeforeReturnAndEmptyResultsDoNothing() {
        let model = Workspace(directory: .temporaryDirectory, testing: true)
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
        #expect(model.settings)
        #expect(!model.showCommands)
    }

    @Test func identicalRulesRemainDistinctAndRemovedSelectionsNeverRunAnotherCommand() async throws {
        let directory = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = Workspace(directory: directory, testing: true)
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
}
