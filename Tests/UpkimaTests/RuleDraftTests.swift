import RuleCore
import Testing
@testable import FolderFeatures

struct RuleDraftTests {
    @Test func orderedActionsPreserveOrderAndLeaveLegacyMovesIntact() throws {
        let original = Rule(name: "Reports", extensions: ["pdf"], destination: "Reports", prefix: "Reviewed-")
        var draft = RuleDraft(original, in: nil)
        draft.effect = .sequence
        draft.actions.swapAt(0, 1)
        let updated = draft.parsedRule
        try Engine.validate(updated)
        #expect(updated.orderedActions == [.init(.move, "Reports"), .init(.rename, "Reviewed-")])
        #expect(RuleDraft(updated, in: nil).parsedRule == updated)
        draft.effect = .move
        #expect(draft.parsedRule == original)
    }

    @Test func normalizesEditsWithoutChangingTheDraftOrRuleID() throws {
        let rule = RuleTemplate.invoices.draft(existing: [])
        var draft = RuleDraft(rule, in: WatchedFolder(path: "/inbox", rules: [rule]))
        draft.rule.name = "  Invoices \n"
        draft.extensions = " PDF , JpG "
        draft.rule.prefix = "Filed-"
        draft.rule.renamePattern = "{name}"

        let parsed = draft.parsedRule
        try Engine.validate(parsed)
        #expect(!draft.isNew)
        #expect(parsed.id == rule.id)
        #expect(parsed.name == "Invoices")
        #expect(parsed.extensions == ["pdf", "jpg"])
        #expect(parsed.prefix.isEmpty)
        #expect(draft.rule.prefix == "Filed-")
        draft.extensions = "pdf,"
        #expect(throws: (any Error).self) { try Engine.validate(draft.parsedRule) }
    }

    @Test func actionChangesPreserveMoveFieldsAndOnlyRenameNewTemplates() throws {
        let starter = RuleTemplate.cleanup.draft(existing: [])
        var draft = RuleDraft(starter, in: nil)
        draft.rule.renamePattern = "{name}"
        draft.limit = true
        draft.effect = .trash
        #expect(draft.rule.name == "Trash old files")
        #expect(draft.parsedRule.keepNewest == 20)
        try Engine.validate(draft.parsedRule)
        draft.effect = .move
        #expect(draft.rule.name == starter.name)
        #expect(draft.parsedRule.destination == starter.destination)
        #expect(draft.parsedRule.renamePattern == "{name}")
        draft.effect = .protect
        #expect(!draft.canWatch)
        #expect(draft.parsedRule.keepNewest == nil)
        try Engine.validate(draft.parsedRule)

        var edit = RuleDraft(starter, in: WatchedFolder(path: "/inbox", rules: [starter]))
        edit.effect = .trash
        #expect(edit.parsedRule.name == starter.name)
    }

    @Test(arguments: ["", "+2", "-1", "１", "10001", "18446744073709551616"])
    func invalidRetentionCannotBecomeAnUnrestrictedMove(_ count: String) {
        var draft = RuleDraft(RuleTemplate.invoices.draft(existing: []), in: nil)
        draft.limit = true
        draft.count = count
        #expect(throws: (any Error).self) { try Engine.validate(draft.parsedRule) }
    }

    @Test func clearingOneComparisonPreservesTheOther() {
        var draft = RuleDraft(RuleTemplate.cleanup.draft(existing: []), in: nil)
        draft.conditions.sizeOperator = .greater
        draft.conditions.amount = "1"
        draft.conditions.unit = .gib
        draft.conditions.age = .any
        #expect(draft.conditions.days.isEmpty)
        #expect(draft.conditions.amount == "1")
        draft.conditions.sizeOperator = .any
        #expect(draft.parsedRule.conditions == nil)
    }

    @Test func ordinaryRenameKeepsTheTemplateAndDropsTheFolder() throws {
        var draft = RuleDraft(Rule(name: "File", extensions: ["pdf"], destination: "Filed"), in: nil)
        draft.rule.renamePattern = "Done-{name}"
        draft.effect = .rename
        let rule = draft.parsedRule
        try Engine.validate(rule)
        #expect(rule.renamePattern == "Done-{name}" && rule.destination.isEmpty && rule.renameInPlace == true)
        #expect(RuleDraft(rule, in: nil).parsedRule == rule)
    }

    @Test func captureRenamePreservesItsClockAndClearsIncompatibleOutputs() throws {
        let starter = RuleTemplate.screenshots.draft(existing: [])
        var draft = RuleDraft(starter, in: nil)
        draft.rule.captureKind = .screenshot
        draft.conditions.ageBasis = .capture
        draft.rule.renamePattern = "{name}"
        draft.effect = .rename

        let parsed = draft.parsedRule
        try Engine.validate(parsed)
        #expect(parsed.renameInPlace == true)
        #expect(parsed.captureKind == .screenshot)
        #expect(parsed.conditions?.ageBasis == .capture)
        #expect(parsed.renamePattern == nil && parsed.destination.isEmpty)
        #expect(RuleDraft(parsed, in: nil).effect == .rename)

        draft.effect = .move
        #expect(draft.parsedRule.destination == starter.destination)
        #expect(draft.parsedRule.renamePattern == "{name}")
        #expect(draft.parsedRule.renameInPlace == nil)
        draft.conditions.age = .any
        #expect(draft.conditions.ageBasis == nil)
    }

    @Test func datedArchivePreservesNamesAndArrivalCondition() throws {
        var draft = RuleDraft(RuleTemplate.cleanup.draft(existing: []), in: nil)
        draft.conditions.ageBasis = .arrival
        draft.rule.renamePattern = "Old-{name}"
        draft.rule.datedArchive = true
        let parsed = draft.parsedRule
        try Engine.validate(parsed)
        #expect(parsed.datedArchive == true && parsed.renamePattern == nil)
        #expect(parsed.conditions?.ageBasis == .arrival)
        draft.effect = .trash
        #expect(draft.parsedRule.datedArchive == nil)
        draft.effect = .move
        #expect(draft.parsedRule.datedArchive == true)
    }

    @Test @MainActor func choosingNewLifecycleActionsDefaultsToManualPreview() {
        let editor = RuleEditorViewModel(original: nil, folder: WatchedFolder(path: "/Inbox"),
                                         watching: false) { _, _ in }
        #expect(editor.willStart)
        var draft = editor.draft
        draft.effect = .rename
        draft.rule.captureKind = .screenRecording
        editor.send(.edit(draft))
        #expect(!editor.willStart)
        editor.send(.selectStart(.all))
        #expect(editor.willStart)
    }

}
