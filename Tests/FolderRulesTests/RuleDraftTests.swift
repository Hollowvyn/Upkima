@testable import FolderFeatures
import MacFileSystem
import RuleApplication
import AppUpdatesFeature
import RuleCore
import Testing
@testable import FolderRules

struct RuleDraftTests {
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
}
