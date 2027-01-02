import Foundation
import RuleCore
import Testing
@testable import MacFileSystem

struct OrdinaryRenameTests {
    private func makeRule(_ template: String? = nil) -> Rule {
        var rule = Rule(name: "Rename", extensions: ["pdf"], destination: "")
        rule.renameInPlace = true
        rule.renamePattern = template
        return rule
    }

    @Test func invalidAndPathLikeTemplatesCannotSave() throws {
        for invalid in [nil, "", ".hidden", "../{name}", "a/b", "{extension}", "test:2", String(repeating: "x", count: 256)] {
            #expect(throws: RuleError.self) { try Engine.validate(makeRule(invalid)) }
        }
        var rule = makeRule("ok")
        rule.destination = "Filed"
        #expect(throws: RuleError.self) { try Engine.validate(rule) }
        rule.destination = ""
        rule.filenamePattern = FilenamePattern("{bad}{pattern}")
        #expect(throws: RuleError.self) { try Engine.validate(rule) }
    }

    @Test func renameAndUndoPreserveUnicodeExtensionAndData() throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(component: "Résumé.PDF")
        let data = Data("one".utf8)
        try data.write(to: source)
        var folder = try WatchedFolder.selected(path: root.path)
        var prefix = makeRule()
        prefix.prefix = "Done-"
        for (rule, expected) in [(prefix, "Done-Résumé.PDF"), (makeRule("A-{name}.{extension}"), "A-Résumé.PDF")] {
            folder.rules = [rule]
            let plan = try #require(try Engine.preview(folder).first)
            #expect(plan.displayDestination == expected)
            #expect(plan.destination.deletingLastPathComponent().path == root.path)
            let receipt = try Engine.perform(Engine.prepare(plan, in: folder))
            #expect(try Data(contentsOf: plan.destination) == data)
            if rule == prefix { #expect(try Engine.preview(folder).first?.blockedReason != nil) }
            try Engine.undo(receipt)
            #expect(try Data(contentsOf: source) == data)
        }
        var config = Configuration()
        config.folders = [folder]
        let backup = try Backup.decode(Backup(config).encoded())
        var portable = config
        portable.folders[0].selection = nil
        #expect(backup.version == 9 && backup.configuration == portable)
    }

    @Test func occupiedCaseOnlyUnchangedAndOverlongAreBlockedWithoutWriting() throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(component: "Report.pdf")
        let occupied = root.appending(component: "Taken.pdf")
        try Data([1]).write(to: source)
        try Data([2]).write(to: occupied)
        var folder = try WatchedFolder.selected(path: root.path)
        for pattern in ["{name}", "report", "Taken", "TAKEN", String(repeating: "x", count: 248) + "{name}"] {
            if pattern == "TAKEN", try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames == true {
                continue
            }
            folder.rules = [makeRule(pattern)]
            let plan = try #require(try Engine.preview(folder, only: ["Report.pdf"]).first)
            #expect(plan.blockedReason != nil)
            #expect(throws: RuleError.self) { try Engine.prepare(plan) }
        }
        #expect(try Data(contentsOf: source) == Data([1]))
        #expect(try Data(contentsOf: occupied) == Data([2]))
    }
}
