import Foundation
import Testing
@testable import RuleCore
@testable import MacFileSystem

/// Every sample uses a fresh, selected folder and the same entry points as
/// the editor. No test needs an open store or a running watcher.
struct RuleSampleTests {
    private func withInbox(_ names: [String], run: (WatchedFolder) throws -> Void) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(component: UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        for name in names { try Data(name.utf8).write(to: root.appending(component: name)) }
        let inbox = try WatchedFolder.selected(path: root.path)
        try run(inbox)
        #expect(try files.contentsOfDirectory(atPath: root.path).sorted() == names.sorted())
        for name in names {
            #expect(try Data(contentsOf: root.appending(component: name)) == Data(name.utf8))
        }
    }

    private let pdf = Rule(name: "Work", extensions: ["pdf"], destination: "Work")

    @Test func editsKeepTheirPositionAndRespectEarlierClaims() throws {
        try withInbox(["tax.pdf", "book.pdf", "memo.pdf"]) { inbox in
            var draft = pdf
            draft.enabled = false
            var priority = Rule(name: "File taxes", extensions: ["pdf"], contains: "tax", destination: "Work")
            priority.renamePattern = "book"
            var current = inbox
            current.rules = [priority, draft, Rule(name: "Other", extensions: ["pdf"], destination: "Other")]
            draft.renamePattern = "tax"
            let first = try DraftPreview.scan(folder: current, rule: draft)
            #expect(first.matches.map(\.destination) == ["Work/tax.pdf", "Work/tax.pdf"])
            #expect(first.matches.map { $0.blockedReason != nil } == [false, true])
            #expect(!current.rules[1].enabled)
            #expect(current.rules[1].renamePattern == nil)

            draft.enabled = true
            draft.place(in: &current.rules)
            #expect(current.rules.map(\.name) == ["File taxes", "Work", "Other"])
            let saved = try Engine.preview(current).filter { $0.ruleID == draft.id }
            #expect(saved.map(\.blockedReason) == first.matches.map(\.blockedReason))
            #expect(saved.map(\.displayDestination) == first.matches.map(\.destination))
        }
    }

    @Test func protectingANewNameTakesPrecedenceOverAFileRule() throws {
        try withInbox(["Keep-contract.pdf", "statement.pdf"]) { inbox in
            var folder = inbox
            folder.rules = [pdf]
            let shield = RuleTemplate.protect.draft(existing: folder.rules)
            let sample = try DraftPreview.scan(folder: folder, rule: shield)
            #expect(sample.matches.map(\.name) == ["Keep-contract.pdf"])
            #expect(sample.matches.first?.destination == "Keep in place")
            #expect(folder.rules == [pdf])
            shield.place(in: &folder.rules)
            #expect(try Engine.preview(folder).map(\.displayDestination) == ["Work/statement.pdf"])
        }
    }

    @Test func newRuleReportsConflictsWithOtherRulesAndOccupiedPaths() throws {
        try withInbox(["a.pdf", "b.pdf", "c.pdf", "Work"]) { inbox in
            var folder = inbox
            folder.rules = [Rule(name: "Index", extensions: ["pdf"], contains: "a.", destination: "Out", prefix: "b-")]
            let blocked = try DraftPreview.scan(folder: folder, rule: pdf)
            #expect(blocked.matches.count == 2)
            #expect(blocked.matches.allSatisfy { $0.blockedReason != nil })
            var edit = pdf
            edit.destination = "Out"
            edit.renamePattern = "b-a"
            let collision = try DraftPreview.scan(folder: folder, rule: edit)
            #expect(collision.matches.allSatisfy { $0.blockedReason != nil })
            edit.renamePattern = "{name}"
            let fixed = try DraftPreview.scan(folder: folder, rule: edit)
            #expect(fixed.matches.map(\.name) == ["b.pdf", "c.pdf"])
            #expect(fixed.matches.allSatisfy { $0.blockedReason == nil })
        }
    }

    @Test func sampleAndDisplayCapsAreIndependentOfRanking() throws {
        try withInbox((1...9).map { "note-\($0).pdf" }) { inbox in
            let partial = try DraftPreview.scan(folder: inbox, rule: pdf, limit: 7, keep: 2)
            #expect(!partial.isComplete && partial.checked == 7)
            #expect(partial.total == 7 && partial.matches.count == 2)
            let whole = try DraftPreview.scan(folder: inbox, rule: pdf, limit: 9)
            #expect(whole.isComplete && whole.total == 9 && whole.matches.count == 6)
            var rank = pdf
            rank.keepNewest = 4
            let all = try DraftPreview.scan(folder: inbox, rule: rank, limit: 1, keep: 0)
            #expect(all.isComplete && all.checked == 9 && all.matches.isEmpty)
            #expect(all.protectedCount == 4 && all.total == 5)
            rank.keepNewest = 10
            let protected = try DraftPreview.scan(folder: inbox, rule: rank)
            #expect(protected.protectedCount == 9 && protected.total == 0)
        }
    }

    @Test func emptyFolderAndIneligibleFilesRemainDistinctFromInvalidDrafts() throws {
        for entries in [[], ["empty.csv", "note.txt"]] {
            try withInbox(entries) { inbox in
                let result = try DraftPreview.scan(folder: inbox, rule: pdf)
                #expect(result.isComplete && result.checked == entries.count)
                #expect(result.total == 0 && result.matches.isEmpty)
                var imported = pdf
                imported.needsDestination = true
                imported.enabled = false
                #expect(throws: RuleError.self) { try DraftPreview.scan(folder: inbox, rule: imported) }
                var missingFilter = pdf
                missingFilter.extensions = []
                #expect(throws: RuleError.self) { try DraftPreview.scan(folder: inbox, rule: missingFilter) }
            }
        }
    }

    @Test func rankedSampleCountsOnlyItsOwnProtectedFilesAndKeepsReviewReasons() throws {
        let names = ["private.pdf", "a.pdf", "b.pdf", "notes.txt", "busy.pdf", "busy.pdf.part"]
        try withInbox(names) { inbox in
            var shield = Rule(name: "Private", extensions: ["pdf"], contains: "private", destination: "")
            shield.ignore = true
            var ranked = pdf
            ranked.keepNewest = 1
            var folder = inbox
            folder.rules = [shield, ranked]
            let sample = try DraftPreview.scan(folder: folder, rule: ranked, limit: 1)
            let review = try Engine.review(folder)
            #expect(sample.checked == names.count && sample.isComplete)
            #expect(sample.protectedCount == 1 && sample.total == 1)
            #expect(sample.matches.map(\.name) == review.plans.map(\.source.lastPathComponent))
            #expect(review.unmatched.contains { $0.protectedBy == shield.id })
            #expect(review.unmatched.contains { $0.protectedBy == ranked.id })
            #expect(review.unmatched.contains { $0.name == "notes.txt" && !$0.reason.isEmpty })
            #expect(review.unmatched.contains { $0.name == "busy.pdf" && !$0.reason.isEmpty })
        }
    }

    @Test func cancelledEditsDoNotReturnAStaleSample() async throws {
        let path = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: path) }
        let folder = try WatchedFolder.selected(path: path.path)
        try Data().write(to: path.appending(component: "summary.pdf"))
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await DraftPreview.load(folder: folder, rule: pdf)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        var edited = pdf
        edited.prefix = "Client-"
        let latest = try await DraftPreview.load(folder: folder, rule: edited)
        #expect(latest.matches.map(\.destination) == ["Work/Client-summary.pdf"])
    }
}
