import Darwin
import Foundation
@testable import MacFileSystem
import RuleCore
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

    private func invoiceFolder(_ original: WatchedFolder) -> WatchedFolder {
        var folder = original
        folder.watching = true
        var rule = Rule(name: "Invoices", extensions: ["txt"], destination: "{invoice_date}")
        rule.renamePattern = "{invoice_number}-{name}"
        rule.documentMatch = DocumentMatch(term: "invoice")
        rule.documentMatch?.approval = folder.selection
        rule.documentMatch?.fields = [.date, .number]
        rule.documentMatch?.allowNames = true
        folder.rules = [rule]
        return folder
    }

    @Test func invoiceFieldsRequireDistinctApprovalAndRevalidateBeforeFiling() throws {
        try withInbox { root, original in
            var folder = invoiceFolder(original)
            let bytes = Data("Invoice number: INV-104\nInvoice date: 2024-02-29\nPrivate body".utf8)
            let file = root.appending(component: "April.txt")
            try bytes.write(to: file)
            folder.rules[0].documentMatch?.allowNames = nil
            var reads = 0
            #expect(try Engine.scan(folder, reader: { _,_,_ in reads += 1; return nil }).isEmpty)
            #expect(reads == 0)
            folder = invoiceFolder(original)
            var config = Configuration()
            config.folders = [folder]
            let archive = Backup(config)
            #expect(archive.version == 16)
            let restored = try Backup.decode(archive.encoded()).configuration.folders[0].rules[0]
            #expect(restored.documentMatch?.approval == nil && restored.documentMatch?.allowNames == nil)
            let plan = try #require(try Engine.preview(folder).first)
            #expect(plan.blockedReason == nil)
            #expect(plan.displayDestination == "2024-02-29/INV-104-April.txt")
            var changed = plan
            changed.invoiceValues["invoice_number"] = "INV-999"
            #expect(throws: RuleError.self) { try Engine.prepare(changed) }
            try Data("Invoice number: INV-105\nInvoice date: 2024-02-29".utf8).write(to: file)
            #expect(throws: RuleError.self) { try Engine.prepare(plan) }
            #expect(!FileManager.default.fileExists(atPath: plan.destination.deletingLastPathComponent().path))
            try bytes.write(to: file)
            let current = try #require(try Engine.preview(folder).first)
            let receipt = try Engine.perform(Engine.prepare(current))
            #expect(try Data(contentsOf: current.destination) == bytes)
            #expect(!String(decoding: try JSONEncoder().encode(receipt), as: UTF8.self).contains("Private body"))
            try Engine.undo(receipt)
            try Data("occupied".utf8).write(to: current.destination)
            #expect(try Engine.preview(folder).first?.blockedReason != nil)
        }
    }

    @Test func invoiceFieldsBlockMissingAmbiguousMalformedAndUnsafeOutputs() throws {
        try withInbox { root, original in
            let folder = invoiceFolder(original)
            let file = root.appending(component: "April.txt")
            let date = "Invoice date: 2024-02-29"
            let number = "Invoice number: INV-104"
            let attempts = [date, number, date + "\n" + date + "\n" + number, date + "\n" + number + "\n" + number,
                            "Invoice date: 2023-02-29\n" + number, "Invoice date: 04/05/26\n" + number]
                + ["../A1", "/tmp/1", "A1/B", "A1\\B", "A1:B", "{name}1", "A1;echo", String(repeating: "1", count: 65)]
                    .map { date + "\nInvoice number: " + $0 }
            for text in attempts {
                try Data(text.utf8).write(to: file)
                let plan = try #require(try Engine.preview(folder).first)
                #expect(plan.blockedReason != nil)
                #expect(throws: RuleError.self) { try Engine.prepare(plan) }
            }
            var long = folder
            long.rules[0].renamePattern = String(repeating: "x", count: 228) + "-{invoice_number}"
            try Data((date + "\nInvoice number: " + String(repeating: "1", count: 64)).utf8).write(to: file)
            #expect(try Engine.preview(long).first?.blockedReason != nil)
        }
    }

    @Test func localTextSpyRequiresAnActiveApprovedRuleAndCheapMatch() throws {
        try withInbox { root, original in
            var folder = original
            var rule = Rule(name: "Local", extensions: ["txt"], destination: "Matched")
            rule.documentMatch = DocumentMatch(term: "invoice")
            rule.documentMatch?.approval = folder.selection
            folder.rules = [rule]
            try Data("Private invoice contents".utf8).write(to: root.appending(component: "Note.txt"))
            var reads = 0
            let spy: DocumentReader = { _, _, _ in reads += 1; return "Invoice" }
            #expect(try Engine.scan(folder, reader: spy).isEmpty)
            folder.watching = true
            folder.rules[0].enabled = false
            #expect(try Engine.scan(folder, reader: spy).isEmpty)
            folder.rules = [rule]
            folder.rules[0].contains = "other"
            #expect(try Engine.scan(folder, reader: spy).isEmpty)
            folder.rules[0].contains = ""
            folder.rules[0].additionalConditions = [RuleCondition(.filename, text: "absent")]
            #expect(try Engine.scan(folder, reader: spy).isEmpty)
            folder.rules = [rule]
            var config = Configuration()
            config.folders = [folder]
            let data = try Backup(config).encoded()
            let encoded = String(decoding: data, as: UTF8.self)
            #expect(!encoded.contains("approval") && !encoded.contains("Private invoice contents"))
            let backup = try Backup.decode(data)
            #expect(backup.version == 15)
            let forged = try JSONSerialization.data(withJSONObject: [
                "version": 15,
                "configuration": try JSONSerialization.jsonObject(with: JSONEncoder().encode(config))
            ])
            #expect(throws: Backup.Invalid.self) { try Backup.decode(forged) }
            let policy = try PolicyDocument.decode(PolicyDocument(config).encode())
            #expect(policy.configuration.folders[0].rules[0].documentMatch?.approval == nil)
            folder.rules = backup.configuration.folders[0].rules
            #expect(try Engine.scan(folder, reader: spy).isEmpty)
            folder.rules = [rule.copyForReview()]
            folder.rules[0].enabled = true
            #expect(try Engine.scan(folder, reader: spy).isEmpty)
            folder.rules = [rule]
            #expect(try Engine.scan(folder, userProtectedDirectories: [root.path], reader: spy).isEmpty)
            #expect(reads == 0)
            #expect(try Engine.scan(folder, reader: spy).count == 1)
            #expect(reads == 1)
            #expect(try DraftPreview.scan(folder: folder, rule: rule).total == 0)
        }
    }

    @Test func localTextUnknownNeverInvertsOrFallsThroughAndTextStaysOutOfJournal() throws {
        try withInbox { root, original in
            var folder = original
            folder.watching = true
            var rule = Rule(name: "Notes", extensions: ["txt"], destination: "Matched")
            rule.documentMatch = DocumentMatch(term: "invoice", negative: true)
            rule.documentMatch?.approval = folder.selection
            folder.rules = [rule, Rule(name: "Fallback", extensions: ["txt"], destination: "Other")]
            try Data([0xff, 0xfe]).write(to: root.appending(component: "binary.txt"))
            try Data(repeating: 42, count: 262145).write(to: root.appending(component: "large.txt"))
            try Data("Private invoice details".utf8).write(to: root.appending(component: "Invoice.txt"))
            try Data("Never log this sentence".utf8).write(to: root.appending(component: "Note.txt"))
            let report = try Engine.review(folder)
            #expect(report.unmatched.count == 2)
            #expect(report.unmatched.allSatisfy { $0.stoppedBy == rule.id })
            #expect(report.plans.map(\.ruleName) == ["Fallback", "Notes"])
            let note = try #require(report.plans.last)
            let receipt = try Engine.prepare(note)
            #expect(!String(decoding: try JSONEncoder().encode(receipt), as: UTF8.self).contains("Never log"))
            #expect(report.decisions?.trace(note).contains { $0.title == "Local text condition" && $0.result == .passed } == true)
            let unknown = try Engine.scan(folder, reader: { _, _, _ in nil })
            #expect(unknown.isEmpty)
        }
    }

    @Test func traceCapturesWinnerNestedShortCircuitAndCollisionWithoutReadingAgain() throws {
        try withInbox { root, original in
            var folder = original
            var any = RuleCondition(.group)
            any.match = .any
            any.children = [RuleCondition(.filename, text: "invoice"), RuleCondition(.filename, text: "receipt")]
            var all = RuleCondition(.group)
            all.children = [any, RuleCondition(.kind)]
            folder.rules[0].additionalConditions = [all]
            folder.rules.insert(Rule(name: "Photos", extensions: ["jpg"], destination: "Photos"), at: 0)
            folder.rules.append(Rule(name: "Fallback", extensions: ["pdf"], destination: "Other", enabled: false))
            folder.rules.append(Rule(name: "Notes", extensions: ["txt"], destination: "Notes"))
            let filed = root.appending(component: "Filed")
            try FileManager.default.createDirectory(at: filed, withIntermediateDirectories: false)
            try Data([1]).write(to: filed.appending(component: "Invoice-May.pdf"))
            for name in ["Invoice-April.pdf", "Invoice-May.pdf", "Other.pdf"] {
                try Data([2]).write(to: root.appending(component: name))
            }
            let report = try Engine.review(folder)
            let decisions = try #require(report.decisions)
            let plan = try #require(report.plans.first)
            let taken = try #require(report.plans.last)
            let rejected = try #require(report.unmatched.first)
            try FileManager.default.removeItem(at: root)
            let trace = decisions.trace(plan)
            #expect(trace.map(\.result) == [.failed, .failed, .winner, .passed, .passed, .passed,
                                           .passed, .skipped, .passed, .passed, .skipped, .skipped])
            #expect(trace[6].title.contains("invoice"))
            #expect(trace[7].title.contains("receipt"))
            #expect(trace[7].depth == 3)
            #expect(trace[9].title.contains("Filed/Invoice-April.pdf"))
            #expect(trace.last?.title.contains("Stopped at") == true)
            let blocked = decisions.trace(taken)
            #expect(blocked.first(where: { $0.result == .blocked })?.title == taken.blockedReason)
            let failure = decisions.trace(rejected)
            #expect(failure[4].result == .failed && failure[5].result == .failed)
            #expect(failure[8].result == .skipped)
            #expect(!FileManager.default.fileExists(atPath: root.path))
        }
    }

    @Test func tracesDistinguishEarlierProtectionUnknownEvidenceAndBusySources() throws {
        try withInbox { root, original in
            var folder = original
            var protect = Rule(name: "Leave private", extensions: [], contains: "private", destination: "")
            protect.ignore = true
            var kind = RuleCondition(.kind)
            kind.negated = true
            var images = Rule(name: "Non PDFs", extensions: [], destination: "Files")
            images.additionalConditions = [kind]
            folder.rules = [protect, images] + original.rules
            for name in ["private.pdf", "pending.pdf", "pending.pdf.part", "data.unknown"] {
                try Data([3]).write(to: root.appending(component: name))
            }
            let report = try Engine.review(folder)
            let decisions = try #require(report.decisions)
            let results = Dictionary(uniqueKeysWithValues: report.unmatched.map { ($0.name, decisions.trace($0)) })
            #expect(results["private.pdf"]?.first?.result == .protected)
            #expect(results["private.pdf"]?.last?.result == .skipped)
            #expect(results["pending.pdf"]?.first?.result == .blocked)
            #expect(results["pending.pdf"]?.dropFirst().allSatisfy { $0.result == .skipped } == true)
            #expect(results["data.unknown"]?.contains { $0.result == .unavailable && $0.depth == 1 } == true)
            #expect(results["data.unknown"]?.last?.result == .skipped)
        }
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
            #expect(review.unmatched.map(\.name) == ["README", "busy.pdf", "drawing.PNG"])
            let reasons = Dictionary(uniqueKeysWithValues: review.unmatched.map { ($0.name, $0.reason) })
            #expect(reasons["busy.pdf"]?.contains("busy") == true)
            #expect(reasons["README"]?.contains("no extension") == true)
            let mismatch = try #require(reasons["drawing.PNG"])
            #expect(mismatch.contains("Invoices") && mismatch.contains(".pdf") && mismatch.contains(".png"))
            #expect(try Engine.preview(folder) == pending)
            #expect(try manager.contentsOfDirectory(atPath: filed.path) == ["taken.pdf"])
            #expect(try Data(contentsOf: filed.appending(component: "taken.pdf")) == Data([99]))
            try applyPlan(#require(pending.first))
            #expect(try Data(contentsOf: filed.appending(component: "move.pdf")) == Data([42]))
        }
    }

    @Test func ignoresHiddenFilesLinksLocksAndNestedFilesWithoutOpeningFileBodies() throws {
        try withInbox { root, folder in
            let manager = FileManager.default
            for name in [".private.pdf", "hidden.pdf", "~$lock.pdf", "Thumbs.db", "temp.download", "public.txt"] {
                try Data("body".utf8).write(to: root.appending(component: name))
            }
            try #require(chflags(root.appending(component: "hidden.pdf").path, UInt32(UF_HIDDEN)) == 0)
            let visible = root.appending(component: "public.txt")
            try #require(chmod(visible.path, 0) == 0)
            try manager.createSymbolicLink(at: root.appending(component: "link.pdf"), withDestinationURL: visible)
            let nested = root.appending(component: "Nested.pdf")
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
