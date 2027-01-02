import Foundation
import RuleCore
import Testing
@testable import MacFileSystem

struct FilenamePatternTests {
    private func rule(_ pattern: String = "Invoice-{project}-{number}") -> Rule {
        var rule = Rule(name: "Invoices", extensions: ["pdf"], destination: "{project}")
        rule.filenamePattern = FilenamePattern(pattern)
        rule.renamePattern = "{number}-{project}"
        return rule
    }

    @Test func malformedPatternsAndUnknownReferencesCannotSave() throws {
        for value in ["", "literal", "{", "}", "a{x", "a{x}}", "{1}", "{x}{y}", "{a}-{a}",
                      "{extension}", "{name}", "{a:b}", "{a}-{b}-{c}-{d}-{e}-{f}-{g}-{h}-{i}",
                      String(repeating: "a", count: 256) + "{x}"] {
            var draft = rule(value)
            draft.destination = "Filed"
            draft.renamePattern = nil
            #expect(throws: RuleError.self) { try Engine.validate(draft) }
        }
        var unknown = rule()
        unknown.renamePattern = "{other}"
        #expect(throws: RuleError.self) { try Engine.validate(unknown) }
        unknown.renamePattern = nil
        for target in ["{unknown}", "{name}", "{project}/Invoices", "../{project}", "{project"] {
            unknown.destination = target
            #expect(throws: RuleError.self) { try Engine.validate(unknown) }
        }
    }

    @Test func onlyUniqueSafeSplitsMatchAndCapturesAreData() throws {
        let pattern = FilenamePattern("Invoice-{project}-{number}")
        for name in ["Invoice-Atlas.pdf", "Invoice--123.pdf", "Invoice-a-.pdf", "Invoice-a-b-c.pdf",
                     "Invoice-..-123.pdf", "Invoice-.hidden-123.pdf", "Invoice-a/b-123.pdf",
                     "Invoice-a:b-123.pdf", "Invoice-" + String(repeating: "-", count: 200) + ".pdf"] {
            #expect(pattern.captures(in: name) == nil)
        }
        for project in ["Cafe\u{301}", "東京", "🚀", "{name}"] {
            let name = "Invoice-\(project)-42.PDF"
            let fields = try #require(pattern.captures(in: name))
            #expect(fields == ["project": project, "number": "42"])
            #expect(try RenameTemplate.render("{number}-{project}-{number}", filename: name, modified: Date(), fields: fields)
                    == "42-\(project)-42.PDF")
        }
        let repeated = FilenamePattern("{a}--{b}--{c}-done")
        #expect(repeated.captures(in: "1--2--3-done.pdf") == ["a": "1", "b": "2", "c": "3"])
        #expect(repeated.captures(in: "1--2--3--4-done.pdf") == nil)
        #expect(repeated.captures(in: "1--2--3.pdf") == nil)
    }

    @Test func previewAndExecutionUseTheSameCapturesAndRejectUnsafeOutputs() throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["Invoice-Atlas-042.pdf", "Invoice-a-b-c.pdf", "Invoice-Metro-205.pdf"] {
            try Data([1]).write(to: root.appending(component: name))
        }
        var folder = try WatchedFolder.selected(path: root.path)
        folder.rules = [rule()]
        let report = try Engine.review(folder)
        #expect(report.plans.map(\.displayDestination) == ["Atlas/042-Atlas.pdf", "Metro/205-Metro.pdf"])
        #expect(report.unmatched.first?.reason.contains("unambiguous") == true)
        let plan = try #require(report.plans.first)
        #expect(plan.captures == ["project": "Atlas", "number": "042"])
        let protected = try Engine.preview(folder, userProtectedDirectories: [root.appending(component: "Atlas").path])
        #expect(protected.first?.blockedReason != nil)
        var config = Configuration()
        config.folders = [folder]
        let backup = try Backup.decode(Backup(config).encoded())
        var portable = config
        portable.folders[0].selection = nil
        #expect(backup.version == 8 && backup.configuration == portable)
        #expect(try PolicyDocument.decode(PolicyDocument(config).encode()).configuration.folders[0].rules == folder.rules)
        #expect(throws: RuleError.self) { try config.validateRoutes(protectedPath: root.appending(component: "Atlas").path) }
        let receipt = try Engine.perform(Engine.prepare(plan, in: folder))
        #expect(try Data(contentsOf: plan.destination) == Data([1]))
        try Engine.undo(receipt)
        #expect(try Data(contentsOf: plan.source) == Data([1]))
        folder.rules[0].destination = String(repeating: "X", count: 252) + "{project}"
        #expect(throws: RuleError.self) { try Engine.validate(folder.rules[0]) }
        folder.rules[0].destination = "{project}"
        let long = "Invoice-" + String(repeating: "A", count: 140) + "-006.pdf"
        try Data([2]).write(to: root.appending(component: long))
        folder.rules[0].destination = "{project}{project}"
        let blocked = try #require(try Engine.preview(folder, only: [long]).first)
        #expect(blocked.blockedReason != nil)
        #expect(throws: RuleError.self) { try Engine.prepare(blocked) }
    }
}
