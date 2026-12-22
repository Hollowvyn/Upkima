import Darwin
import Foundation
import RuleCore
@testable import MacFileSystem
import Testing

@Suite struct PreviewReportTests {
    private func withInbox(_ body: (URL, WatchedFolder) throws -> Void) throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        var folder = try WatchedFolder.selected(path: root.path)
        folder.rules = [Rule(name: "Invoices", extensions: ["pdf"], destination: "Filed")]
        try body(root, folder)
    }

    @Test func reviewKeepsBlockedPlansSeparateAndDoesNotChangePendingMoves() throws {
        try withInbox { root, folder in
            let manager = FileManager.default
            let filed = root.appending(component: "Filed")
            try manager.createDirectory(at: filed, withIntermediateDirectories: false)
            try Data([99]).write(to: filed.appending(component: "taken.pdf"))
            for name in ["move.pdf", "taken.pdf", "drawing.PNG", "README", "busy.pdf", "busy.pdf.part"] {
                try Data([42]).write(to: root.appending(component: name))
            }
            let pending = try Engine.preview(folder)
            let review = try Engine.review(folder)
            #expect(review.plans == pending)
            #expect(review.plans.map(\.source.lastPathComponent) == ["move.pdf", "taken.pdf"])
            #expect(review.plans.first?.blockedReason == nil)
            #expect(review.plans.last?.blockedReason != nil)
            #expect(review.unmatchedCount == 3)
            #expect(review.unmatched.map(\.name) == ["README", "busy.pdf", "drawing.PNG"])
            let reasons = Dictionary(uniqueKeysWithValues: review.unmatched.map { ($0.name, $0.reason) })
            #expect(reasons["busy.pdf"]?.contains("busy") == true)
            #expect(reasons["README"]?.contains("no extension") == true)
            let mismatch = try #require(reasons["drawing.PNG"])
            #expect(mismatch.contains("Invoices") && mismatch.contains(".pdf") && mismatch.contains(".png"))
            #expect(try Engine.preview(folder) == pending)
            #expect(try manager.contentsOfDirectory(atPath: filed.path) == ["taken.pdf"])
            #expect(try Data(contentsOf: filed.appending(component: "taken.pdf")) == Data([99]))
            try Engine.apply(#require(pending.first))
            #expect(try Data(contentsOf: filed.appending(component: "move.pdf")) == Data([42]))
        }
    }

    @Test func ignoresHiddenFilesLinksLocksAndNestedFilesWithoutOpeningFileBodies() throws {
        try withInbox { root, folder in
            let manager = FileManager.default
            for name in [".private.pdf", "hidden.txt", "~$lock.txt", "Thumbs.db", "temp.download", "public.txt"] {
                try Data("body".utf8).write(to: root.appending(component: name))
            }
            try #require(chflags(root.appending(component: "hidden.txt").path, UInt32(UF_HIDDEN)) == 0)
            let visible = root.appending(component: "public.txt")
            try #require(chmod(visible.path, 0) == 0)
            try manager.createSymbolicLink(at: root.appending(component: "link.txt"), withDestinationURL: visible)
            let nested = root.appending(component: "Nested")
            try manager.createDirectory(at: nested, withIntermediateDirectories: false)
            try Data().write(to: nested.appending(component: "other.pdf"))
            let review = try Engine.review(folder)
            #expect(review.plans.isEmpty)
            #expect(review.unmatched.map(\.name) == ["public.txt"])
            #expect(review.unmatched.allSatisfy { !$0.reason.contains(root.path) && !$0.reason.contains("body") })
        }
    }

    @Test func explainsTheClosestEnabledRuleAndRespectsFirstMatch() throws {
        try withInbox { root, original in
            try Data().write(to: root.appending(component: "Résumé.jpg"))
            var folder = original
            var nameRule = Rule(name: "Camera", extensions: ["jpg"], contains: "IMG", destination: "Photos")
            var conditions = Conditions()
            conditions.ignoreExtension = true
            conditions.nameOperator = .startsWith
            conditions.matchCase = true
            nameRule.conditions = conditions
            folder.rules.append(nameRule)
            let reason = try #require(Engine.review(folder).unmatched.first?.reason)
            #expect(reason.contains("Camera") && reason.contains("starts with") && reason.contains("IMG"))
            #expect(reason.contains("without its extension") && reason.contains("case-sensitive"))

            folder.rules.append(Rule(name: "Fallback", extensions: ["jpg"], destination: "JPEG"))
            let match = try Engine.review(folder)
            #expect(match.unmatched.isEmpty)
            #expect(match.plans.map(\.ruleName) == ["Fallback"])
            #expect(!FileManager.default.fileExists(atPath: root.appending(component: "JPEG").path))
            for i in folder.rules.indices { folder.rules[i].enabled = false }
            #expect(try Engine.review(folder).unmatched.first?.reason.contains("No rules") == true)
        }
    }

    @Test func pointsToTheFirstUnmetMetadataRequirement() throws {
        try withInbox { root, original in
            var folder = original
            var conditions = Conditions()
            conditions.kind = .image
            conditions.sizeOperator = .greater
            conditions.amount = "1"
            conditions.unit = .kib
            conditions.age = .older
            conditions.days = "7"
            folder.rules[0].conditions = conditions
            folder.rules[0].extensions = []
            try Data().write(to: root.appending(component: "other.pdf"))
            try Data().write(to: root.appending(component: "unknown.xyz"))
            try Data(repeating: 1, count: 1024).write(to: root.appending(component: "small.png"))
            try Data(repeating: 1, count: 1025).write(to: root.appending(component: "recent.png"))
            let review = try Engine.review(folder)
            #expect(review.plans.isEmpty)
            let reasons = Dictionary(uniqueKeysWithValues: review.unmatched.map { ($0.name, $0.reason) })
            #expect(reasons["other.pdf"]?.contains("Image") == true)
            #expect(reasons["other.pdf"]?.contains("PDF") == true)
            #expect(reasons["unknown.xyz"]?.contains("unknown") == true)
            #expect(reasons["small.png"]?.contains("larger than 1 KiB") == true)
            #expect(reasons["recent.png"]?.contains("more than 7 days ago") == true)
        }
    }
}
