import Foundation
import Testing
@testable import RuleCore
@testable import MacFileSystem

@Suite struct RetentionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let move = Rule(name: "Archive", extensions: ["pdf"], destination: "Archive")

    private func protect(_ text: String) -> Rule {
        var rule = Rule(name: "Keep private", extensions: ["pdf"], contains: text, destination: "")
        rule.ignore = true
        return rule
    }

    private func retain(_ count: Int) -> Rule {
        var rule = move
        rule.keepNewest = count
        return rule
    }

    private func withFolder(_ rules: [Rule], _ files: [(String, TimeInterval)],
                            _ run: (URL, WatchedFolder) throws -> Void) throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appending(component: UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        for (name, offset) in files {
            let url = directory.appending(component: name)
            try Data(name.utf8).write(to: url)
            try manager.setAttributes([.modificationDate: now.addingTimeInterval(offset)], ofItemAtPath: url.path)
        }
        var folder = try WatchedFolder.selected(path: directory.path)
        folder.rules = rules
        try run(directory, folder)
    }

    @Test func keepCountCanStandAloneAndIsBounded() throws {
        var rule = retain(1)
        rule.extensions = []
        try Engine.validate(rule)
        rule.keepNewest = 10_000
        try Engine.validate(rule)
        for bad in [0, -1, 10_001, Int.max] {
            rule.keepNewest = bad
            #expect(throws: RuleError.self) { try Engine.validate(rule) }
        }
        rule.keepNewest = nil
        #expect(throws: RuleError.self) { try Engine.validate(rule) }
    }

    @Test func terminalIgnoreNeedsAFilterAndNoOutput() throws {
        let valid = protect("")
        try Engine.validate(valid)
        var broad = valid
        broad.extensions = []
        #expect(throws: RuleError.self) { try Engine.validate(broad) }
        broad.contains = "private"
        try Engine.validate(broad)
        var ranked = valid, renamed = valid, prefixed = valid, external = valid
        ranked.keepNewest = 3
        renamed.renamePattern = "{name}"
        prefixed.prefix = "filed-"
        external.externalDestination = Destination(path: "/unused", stamp: FolderStamp(inode: 1, seconds: 1, nanos: 0))
        for invalid in [ranked, renamed, prefixed, external] {
            #expect(throws: RuleError.self) { try Engine.validate(invalid) }
        }
    }

    @Test func ignoreWinsOnlyWhenEnabledAndAheadOfBroaderRules() throws {
        let ignore = protect("private")
        let files: [(String, TimeInterval)] = [("private.pdf", -10), ("public.pdf", -20)]
        try withFolder([ignore, move], files) { directory, original in
            let review = try Engine.review(original)
            #expect(review.plans.map(\.source.lastPathComponent) == ["public.pdf"])
            let skipped = try #require(review.unmatched.first)
            #expect(skipped.protectedBy == ignore.id)
            #expect(skipped.reason.contains(ignore.name))
            #expect(try Engine.preview(original, only: ["private.pdf"]).isEmpty)
            #expect(try Engine.preview(original, only: ["public.pdf"]) == review.plans)
            var folder = original
            folder.rules.reverse()
            #expect(try Engine.preview(folder).count == 2)
            folder.rules.reverse()
            folder.rules[0].enabled = false
            #expect(try Engine.preview(folder, only: ["private.pdf"]).first?.ruleID == move.id)
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == files.map(\.0))
        }
    }

    @Test func exactModificationTimeAndFilenameBreakTiesBeforeLowerRules() throws {
        let ranked = retain(2)
        let files: [(String, TimeInterval)] = [("a.pdf", -1), ("b.pdf", -1), ("z.pdf", -0.5), ("x.pdf", -1.5)]
        try withFolder([ranked, move], files) { _, folder in
            let review = try Engine.review(folder, now: now)
            #expect(review.plans.map(\.source.lastPathComponent) == ["b.pdf", "x.pdf"])
            #expect(review.unmatched.map(\.name) == ["a.pdf", "z.pdf"])
            #expect(review.unmatched.allSatisfy { $0.protectedBy == ranked.id && $0.reason.contains("newest 2") })
            #expect(review.plans.allSatisfy { Set($0.retained.keys) == ["a.pdf", "z.pdf"] })
            #expect(try Engine.preview(folder, only: ["z.pdf", "a.pdf"], now: now).isEmpty)
            let first = try #require(review.plans.first)
            #expect(try Engine.preview(folder, only: ["b.pdf"], now: now) == [first])
        }
    }

    @Test func arrivalCanDisplaceAPreviouslyKeptFile() throws {
        try withFolder([retain(1)], [("first.pdf", -50)]) { directory, folder in
            #expect(try Engine.preview(folder, only: ["first.pdf"]).isEmpty)
            let recent = directory.appending(component: "later.pdf")
            try Data("latest".utf8).write(to: recent)
            try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: recent.path)
            let plans = try Engine.preview(folder, only: ["first.pdf"])
            let displaced = try #require(plans.first)
            #expect(displaced.source.lastPathComponent == "first.pdf")
            #expect(Set(displaced.retained.keys) == ["later.pdf"])
            #expect(try Engine.preview(folder) == plans)
        }
    }

    @Test func terminalMatchesAndIneligibleFilesDoNotConsumeRetentionSlots() throws {
        var ranked = retain(1)
        ranked.extensions = ["pdf", "jpg"]
        ranked.contains = "report"
        var filters = Conditions()
        filters.kind = .pdf
        filters.sizeOperator = .greater
        filters.amount = "10"
        filters.unit = .bytes
        ranked.conditions = filters
        let first = Rule(name: "Tax", extensions: ["pdf"], contains: "tax", destination: "Tax")
        let files: [(String, TimeInterval)] = [
            ("report-private.pdf", -1), ("report-tax.pdf", -2), ("other-name.pdf", -3),
            ("report-image.jpg", -4), ("report.pdf", -5), ("report-busy.pdf", -6),
            ("report-busy.pdf.part", -6), ("report-current.pdf", -7), ("report-old.pdf", -8)
        ]
        try withFolder([protect("private"), first, ranked], files) { _, folder in
            let review = try Engine.review(folder)
            #expect(review.plans.map(\.source.lastPathComponent) == ["report-old.pdf", "report-tax.pdf"])
            let archived = try #require(review.plans.first { $0.ruleID == ranked.id })
            #expect(Set(archived.retained.keys) == ["report-current.pdf"])
            #expect(review.unmatched.first { $0.name == "report-current.pdf" }?.protectedBy == ranked.id)
        }
    }

    @Test func ageIsAppliedAfterRankingAndUsesOneControllableClock() throws {
        var ranked = retain(1)
        var conditions = Conditions()
        conditions.age = .older
        conditions.days = "7"
        ranked.conditions = conditions
        let boundary = try #require(Calendar.current.date(byAdding: .day, value: -7, to: now)).timeIntervalSince(now)
        let files: [(String, TimeInterval)] = [("latest.pdf", -1), ("boundary.pdf", boundary), ("old.pdf", boundary - 1)]
        try withFolder([ranked, move], files) { _, folder in
            let review = try Engine.review(folder, now: now)
            #expect(review.unmatched.map(\.name) == ["latest.pdf"])
            #expect(review.plans.map(\.ruleID) == [move.id, ranked.id])
            #expect(review.plans.allSatisfy { $0.timeSensitive })
            #expect(try Engine.preview(folder, only: ["old.pdf"], now: now).first?.ruleID == ranked.id)
            let later = try Engine.preview(folder, now: now.addingTimeInterval(1))
            #expect(later.map(\.ruleID) == [ranked.id, ranked.id])
        }
    }

    @Test func retentionDoesNotChangeTheReservationOrderOfPlannedOutputs() throws {
        var rule = retain(1)
        rule.renamePattern = "same"
        try withFolder([rule], [("b.pdf", -2), ("a.pdf", -3), ("latest.pdf", -1)]) { _, folder in
            let plans = try Engine.preview(folder)
            #expect(plans.map(\.source.lastPathComponent) == ["a.pdf", "b.pdf"])
            #expect(plans.first?.blockedReason == nil)
            #expect(plans.last?.blockedReason != nil)
        }
    }

    @Test func draftShowsProtectedIgnoreAndRanksAgainstTheFullFolder() throws {
        var ignore = protect("private")
        ignore.enabled = false
        let files: [(String, TimeInterval)] = [("private.pdf", -1), ("a.pdf", -2), ("b.pdf", -3), ("c.pdf", -4)]
        try withFolder([ignore, move], files) { _, original in
            let ignored = try DraftPreview.scan(folder: original, rule: ignore)
            #expect(ignored.matches.map(\.name) == ["private.pdf"])
            #expect(ignored.matches.first?.destination == "Keep in place")
            var folder = original
            folder.rules[0].enabled = true
            var ranked = move
            ranked.keepNewest = 1
            let report = try DraftPreview.scan(folder: folder, rule: ranked, limit: 1, keep: 1)
            #expect(report.isComplete)
            #expect(report.checked == 4)
            #expect(report.total == 2)
            #expect(report.matches.map(\.name) == ["b.pdf"])
        }
    }
}

extension RetentionTests {
    @Test func trashRejectsOtherOutputActionsAndRequiresFilters() throws {
        var trash = Rule(name: "Clean up", extensions: [], destination: "")
        trash.trash = true
        #expect(throws: RuleError.self) { try Engine.validate(trash) }
        trash.keepNewest = 4
        try Engine.validate(trash)
        trash.keepNewest = nil
        trash.extensions = ["pdf"]
        try Engine.validate(trash)
        var ignored = trash, prefixed = trash, renamed = trash, missing = trash, child = trash, external = trash
        ignored.ignore = true
        prefixed.prefix = "delete-"
        renamed.renamePattern = "{name}"
        missing.needsDestination = true
        child.destination = "Archive"
        external.externalDestination = Destination(path: "/unused", stamp: FolderStamp(inode: 1, seconds: 1, nanos: 0))
        for invalid in [ignored, prefixed, renamed, missing, child, external] {
            #expect(throws: RuleError.self) { try Engine.validate(invalid) }
        }
    }

    @Test func trashIsResolvedOnlyForWinningMatchesAndFailedResolutionNeverFallsBack() throws {
        var trash = Rule(name: "Clean up", extensions: ["pdf"], destination: "")
        trash.trash = true
        let files: [(String, TimeInterval)] = [("private.pdf", -10), ("a.pdf", -20), ("b.pdf", -30)]
        try withFolder([protect("private"), trash], files) { directory, folder in
            var calls = 0
            func unavailable(_ url: URL) throws -> Destination {
                calls += 1
                throw RuleError("Unrelated private path /private/never-show-this")
            }
            let ignored = try Engine.scan(folder, only: ["private.pdf"], resolveTrash: unavailable)
            #expect(ignored.isEmpty)
            #expect(calls == 0)
            let plans = try Engine.scan(folder, resolveTrash: unavailable)
            #expect(calls == 1)
            #expect(plans.map(\.displayDestination) == ["Trash/a.pdf", "Trash/b.pdf"])
            for plan in plans {
                #expect(plan.trash)
                #expect(plan.externalDestination == nil)
                let reason = try #require(plan.blockedReason)
                #expect(reason.contains("Trash"))
                #expect(!reason.contains("never-show-this"))
                #expect(throws: RuleError.self) { try Engine.prepare(plan) }
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == files.map(\.0).sorted())
        }
    }
}

extension RetentionTests {
    @Test func losingAKeptPeerStopsBothPreflightsWithoutJournalingItsName() throws {
        let files: [(String, TimeInterval)] = [("confidential-peer.pdf", -1), ("older.pdf", -10)]
        try withFolder([retain(1)], files) { directory, folder in
            let plan = try #require(Engine.preview(folder).first)
            let receipt = try Engine.prepare(plan)
            let payload = try JSONEncoder().encode(receipt)
            #expect(!String(decoding: payload, as: UTF8.self).contains("confidential-peer.pdf"))
            try FileManager.default.removeItem(at: directory.appending(component: "confidential-peer.pdf"))
            #expect(throws: RuleError.self) { try Engine.prepare(plan) }
            #expect(throws: RuleError.self) { try Engine.perform(receipt) }
            #expect(try Engine.preview(folder).isEmpty)
            #expect(try Data(contentsOf: plan.source) == Data("older.pdf".utf8))
            #expect(!FileManager.default.fileExists(atPath: plan.destination.path))
        }
    }

    @Test func rankedMoveRecoveryAndUndoLeaveKeptFilesUntouched() throws {
        let files: [(String, TimeInterval)] = [("latest.pdf", -1), ("older.pdf", -10)]
        try withFolder([retain(1)], files) { directory, folder in
            let plan = try #require(Engine.preview(folder, only: ["older.pdf"]).first)
            let receipt = try Engine.prepare(plan)
            let journal = try JSONDecoder().decode(MoveReceipt.self, from: JSONEncoder().encode(receipt))
            #expect(throws: RuleError.self) { try Engine.perform(journal) }
            let moved = try Engine.perform(receipt)
            #expect(try Engine.recover(journal) == moved)
            #expect(try Data(contentsOf: plan.destination) == Data("older.pdf".utf8))
            try Engine.undo(moved)
            #expect(try Data(contentsOf: plan.source) == Data("older.pdf".utf8))
            #expect(try Data(contentsOf: directory.appending(component: "latest.pdf")) == Data("latest.pdf".utf8))
        }
    }
}
