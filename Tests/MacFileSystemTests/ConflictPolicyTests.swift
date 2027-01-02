import Foundation
import RuleCore
import Testing
@testable import MacFileSystem

struct ConflictPolicyTests {
    private let files = FileManager.default

    private func fixture(_ body: (WatchedFolder, URL) throws -> Void) throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let output = root.appending(component: "Filed")
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        for name in ["A.pdf", "B.pdf", "C.pdf"] { try Data(name.utf8).write(to: root.appending(component: name)) }
        var folder = try WatchedFolder.selected(path: root.path)
        var rule = Rule(name: "Reports", extensions: ["pdf"], destination: "Filed")
        rule.renamePattern = "Report"
        folder.rules = [rule]
        try body(folder, output)
    }

    @Test func blockSkipAndUniqueForExistingAndSameBatchCollisions() throws {
        try fixture { initial, output in
            var folder = initial
            let occupied = output.appending(component: "Report.pdf")
            try Data([1]).write(to: occupied)
            let blocked = try Engine.review(folder)
            #expect(blocked.plans.count == 3 && blocked.plans.allSatisfy { $0.blockedReason != nil && $0.conflictPolicy == .block })
            folder.rules[0].conflictPolicy = .skip
            let skipped = try Engine.review(folder)
            #expect(skipped.plans.isEmpty && skipped.unmatched.count == 3)
            #expect(skipped.unmatched.allSatisfy { $0.reason.contains("Filed/Report.pdf") && $0.skippedBy == folder.rules[0].id })
            folder.rules[0].conflictPolicy = .unique
            let unique = try Engine.review(folder)
            #expect(unique.plans.map(\.displayDestination) == ["Filed/Report 2.pdf", "Filed/Report 3.pdf", "Filed/Report 4.pdf"])
            for plan in unique.plans { _ = try Engine.perform(Engine.prepare(plan, in: folder)) }
            #expect(try Data(contentsOf: occupied) == Data([1]))
            for plan in unique.plans { #expect(try Data(contentsOf: plan.destination) == Data(plan.displaySource.utf8)) }
            var config = Configuration()
            config.folders = [folder]
            let decoded = try Backup.decode(Backup(config).encoded())
            var portable = config
            portable.folders[0].selection = nil
            #expect(decoded.version == 11 && decoded.configuration == portable)
            #expect(try PolicyDocument.decode(PolicyDocument(config).encode()).configuration.folders[0].rules == folder.rules)
        }
    }

    @Test func caseVariantsAndLongUnicodeStemsReserveExactlyOneName() throws {
        try fixture { initial, _ in
            var folder = initial
            var second = Rule(name: "Other", extensions: ["pdf"], destination: "Filed")
            folder.rules[0].contains = "A"
            folder.rules[0].conflictPolicy = .unique
            second.renamePattern = "report"
            second.conflictPolicy = .skip
            folder.rules.append(second)
            let skipped = try Engine.review(folder)
            #expect(skipped.plans.count == 1 && skipped.unmatched.count == 2)
            folder.rules[1].conflictPolicy = .unique
            #expect(try Engine.preview(folder).map(\.displayDestination) == ["Filed/Report.pdf", "Filed/report 2.pdf", "Filed/report 3.pdf"])
            folder = initial
            folder.rules[0].renamePattern = String(repeating: "日", count: 83) + "AB"
            folder.rules[0].conflictPolicy = .unique
            let plans = try Engine.preview(folder)
            #expect(plans.allSatisfy { $0.blockedReason == nil && $0.destination.lastPathComponent.utf8.count <= 255 })
            #expect(plans.last?.displayDestination.hasSuffix(" 3.pdf") == true)
        }
    }

    @Test func concurrentArrivalsAndLateConflictsNeverChangeAnApprovedName() throws {
        try fixture { initial, output in
            var folder = initial
            folder.rules[0].conflictPolicy = .unique
            let a = try #require(try Engine.preview(folder, only: ["A.pdf"]).first)
            let b = try #require(try Engine.preview(folder, only: ["B.pdf"]).first)
            let preparedA = try Engine.prepare(a, in: folder)
            let preparedB = try Engine.prepare(b, in: folder)
            #expect(preparedA.target == preparedB.target)
            _ = try Engine.perform(preparedA)
            #expect(throws: RuleError.self) { try Engine.perform(preparedB) }
            #expect(throws: RuleError.self) { try Engine.prepare(b, in: folder) }
            #expect(try Data(contentsOf: b.source) == Data("B.pdf".utf8))
            #expect(try files.contentsOfDirectory(atPath: output.path) == ["Report.pdf"])
            #expect(try Engine.preview(folder, only: ["B.pdf"]).first?.displayDestination == "Filed/Report 2.pdf")
        }
    }
}
