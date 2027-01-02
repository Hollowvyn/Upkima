import Foundation
import MacFileSystem
import Testing
@testable import RuleCore

struct ConditionGroupTests {
    private func group(_ match: RuleCondition.Match, _ children: [RuleCondition]) -> RuleCondition {
        var row = RuleCondition(.group)
        row.match = match
        row.children = children
        return row
    }

    private func rule(_ row: RuleCondition) -> Rule {
        var rule = Rule(name: "Finance", extensions: [], destination: "Filed")
        rule.additionalConditions = [row]
        return rule
    }

    @Test func nestedComparisonsRoundTripAndMatchAcrossPreviewAndArrivals() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ["Invoice.pdf", "Receipt.jpg", "Draft Invoice.pdf", "Receipt-old.jpg", "Notes.pdf", "Invoice.txt"]
        for name in files { try Data([1]).write(to: root.appending(component: name)) }
        var current = RuleCondition(.filename, text: "-old")
        current.negated = true
        let row = group(.all, [
            group(.any, [RuleCondition(.filename, text: "invoice"), RuleCondition(.filename, text: "receipt")]),
            group(.none, [RuleCondition(.filename, text: "draft")]), current
        ])
        var filter = rule(row)
        filter.extensions = ["pdf", "jpg"]
        var folder = try WatchedFolder.selected(path: root.path)
        folder.rules = [filter]
        let expected = ["Invoice.pdf", "Receipt.jpg"]
        #expect(try Engine.preview(folder).map(\.source.lastPathComponent) == expected)
        #expect(try Engine.preview(folder, only: Set(files)).map(\.source.lastPathComponent) == expected)
        let sample = try await DraftPreview.load(folder: folder, rule: filter)
        #expect(sample.matches.map(\.name).sorted() == expected)
        var config = Configuration()
        config.folders = [folder]
        let backup = try Backup.decode(Backup(config).encoded())
        #expect(backup.version == 6)
        #expect(backup.rules(forIndex: 0).first?.additionalConditions == [row])
        #expect(try PolicyDocument.decode(PolicyDocument(config).encode()).configuration.folders.first?.rules == [filter])
    }

    @Test func unknownIsNeverInvertedAndOnlyDecisivePeersCanResolveIt() throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let name = "invoice.unknown"
        try Data([1]).write(to: root.appending(component: name))
        var folder = try WatchedFolder.selected(path: root.path)
        var missing = RuleCondition(.kind)
        missing.negated = true
        let yes = RuleCondition(.filename, text: "invoice")
        let no = RuleCondition(.filename, text: "receipt")
        let fallback = Rule(name: "Fallback", extensions: ["unknown"], destination: "Other")
        for row in [missing, group(.none, [missing, no]), group(.all, [missing, yes]), group(.any, [no, missing])] {
            folder.rules = [rule(row), fallback]
            let report = try Engine.review(folder)
            #expect(report.plans.isEmpty)
            #expect(report.unmatched.first?.reason.contains("unavailable") == true)
        }
        for (mode, peer, path) in [(RuleCondition.Match.any, yes, "Filed"), (.all, no, "Other"), (.none, yes, "Other")] {
            folder.rules = [rule(group(mode, [missing, peer])), fallback]
            let plan = try #require(try Engine.preview(folder).first)
            #expect(plan.destination.deletingLastPathComponent().lastPathComponent == path)
        }
    }

    @Test func missingArrivalStaysUnknownEvenUnderNoneAndNot() throws {
        let time = FileTimestamp(seconds: 1_700_000_000, nanoseconds: 0)
        let file = Snapshot(identity: Identity(device: 1, inode: 1), size: 12, birth: time, modified: time, changed: time)
        var age = RuleCondition(.age)
        age.options.days = "1"
        age.options.ageBasis = .arrival
        age.negated = true
        let row = group(.none, [age])
        let filter = rule(row)
        try Engine.validate(filter)
        #expect(TimeEvaluation([filter]).needsArrivalEvidence)
        let now = Date()
        #expect(ConditionCheck(row, now: now).matches(filter, name: "a.pdf", ext: "pdf", file: file, now: now) == nil)
    }

    @Test func emptyExcessiveAndAmbiguousTreesAreRejected() throws {
        for mode in RuleCondition.Match.allCases {
            #expect(throws: RuleError.self) { try Engine.validate(rule(group(mode, []))) }
        }
        let leaf = RuleCondition(.filename, text: "invoice")
        #expect(throws: RuleError.self) { try Engine.validate(rule(group(.all, [leaf, leaf]))) }
        var row = leaf
        for _ in 0..<4 { row = group(.all, [row]) }
        try Engine.validate(rule(row))
        let tooDeep = group(.all, [row])
        #expect(throws: RuleError.self) { try Engine.validate(rule(tooDeep)) }
        let tooWide = group(.all, (0..<32).map { RuleCondition(.filename, text: String($0)) })
        #expect(throws: RuleError.self) { try Engine.validate(rule(tooWide)) }
    }
}
