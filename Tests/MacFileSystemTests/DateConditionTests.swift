import Darwin
import Foundation
import Testing
@testable import MacFileSystem
@testable import RuleCore

struct DateConditionTests {
    private func rule(_ condition: DateCondition) -> Rule {
        var row = RuleCondition(.date)
        row.date = condition
        var rule = Rule(name: "Archive", extensions: ["pdf"], destination: "Books")
        rule.additionalConditions = [row]
        return rule
    }

    private func date(_ value: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: value))
    }

    @Test func absoluteDaysRespectMonthEndsBoundariesZonesAndDST() throws {
        let eastern = try #require(TimeZone(identifier: "America/New_York"))
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        for (day, first, last) in [("2024-02-29", "2024-02-29T05:00:00Z", "2024-03-01T05:00:00Z"),
                                   ("2026-03-08", "2026-03-08T05:00:00Z", "2026-03-09T04:00:00Z"),
                                   ("2026-11-01", "2026-11-01T04:00:00Z", "2026-11-02T05:00:00Z")] {
            let start = try date(first), end = try date(last)
            let samples = [start.addingTimeInterval(-1), start, end.addingTimeInterval(-1), end]
            for (comparison, expected) in [(DateCondition.Comparison.before, [true, false, false, false]),
                                           (.on, [false, true, true, false]), (.after, [false, false, false, true])] {
                let condition = DateCondition(source: .modified, comparison: comparison, value: day)
                let test = try #require(condition.compile(now: end, zone: eastern))
                #expect(samples.map(test.accepts) == expected)
            }
            let dayInUTC = try #require(DateCondition(value: day).compile(now: end, zone: utc))
            #expect(!dayInUTC.accepts(end.addingTimeInterval(-1)))
        }
        for invalid in ["2025-02-29", "2026-04-31", "2025-12-00", "0-01-01", "2025-1-1", "2025-01-01Z"] {
            #expect(throws: RuleError.self) { try Engine.validate(rule(DateCondition(value: invalid))) }
        }
    }

    @Test func schedulesUseTheReferenceMinuteIncludingRepeatedHours() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let condition = DateCondition(source: .current, comparison: .later, value: "01:30")
        for (instant, passes) in [("2026-11-01T05:29:59Z", false), ("2026-11-01T05:30:00Z", true),
                                  ("2026-11-01T06:00:00Z", false), ("2026-11-01T06:30:00Z", true)] {
            let now = try date(instant)
            #expect(condition.compile(now: now, zone: zone)?.accepts(now) == passes)
        }
        for value in ["-1:00", "12:60", "24:00", "02:3", "23:00:00"] {
            #expect(throws: RuleError.self) { try Engine.validate(rule(.init(source: .current, comparison: .earlier, value: value))) }
        }
        let calendar = DateCondition(source: .current, comparison: .on, value: "2026-11-01")
        let reference = try date("2026-11-01T05:30:00Z")
        #expect(calendar.compile(now: reference, zone: zone)?.accepts(reference) == true)
    }

    @Test func lastOpenedIsExplicitEvidenceAndNeverPersistsOrFallsBack() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let known = root.appending(component: "Known.pdf")
        try Data([1]).write(to: known)
        try Data([1]).write(to: root.appending(component: "Unknown.pdf"))
        var stamp = timespec(tv_sec: 1_735_732_800, tv_nsec: 50)
        let length = MemoryLayout<timespec>.size
        try #require(setxattr(known.path, "com.apple.lastuseddate#PS", &stamp, length, 0, 0) == 0)
        var folder = try WatchedFolder.selected(path: root.path)
        let opened = rule(.init(source: .opened, comparison: .before, value: "2026-01-01"))
        folder.rules = [opened, Rule(name: "Later", extensions: ["pdf"], destination: "Other")]
        let review = try Engine.review(folder)
        let match = try #require(review.plans.first)
        #expect(review.plans.count == 1 && match.ruleID == opened.id)
        #expect(match.original.lastOpened != nil)
        #expect(try Directory(root.path).readyFile("Known.pdf")?.lastOpened == nil)
        #expect(try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(match.original)).lastOpened == nil)
        #expect(review.unmatched.first?.stoppedBy == opened.id)
        let sample = try await DraftPreview.load(folder: folder, rule: opened)
        #expect(sample.total == 1 && sample.protectionReason != nil)
        var config = Configuration()
        config.folders = [folder]
        let backup = try Backup.decode(Backup(config).encoded())
        var portable = config
        portable.folders[0].selection = nil
        #expect(backup.version == 7 && backup.configuration == portable)
        #expect(try PolicyDocument.decode(PolicyDocument(config).encode()).configuration.folders[0].rules == folder.rules)
        stamp.tv_nsec = 1_000_000_000
        try #require(setxattr(known.path, "com.apple.lastuseddate#PS", &stamp, length, 0, 0) == 0)
        #expect(try Engine.review(folder).plans.isEmpty)
        #expect(throws: RuleError.self) { try Engine.prepare(match, in: folder) }
        #expect(try Data(contentsOf: known) == Data([1]))
    }

    @Test func watchAndPreviewAgreeWhenAScheduleOpensAndExecutionChecksAgain() throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let name = "Morning.pdf"
        try Data([2]).write(to: root.appending(component: name))
        var folder = try WatchedFolder.selected(path: root.path)
        folder.rules = [rule(.init(source: .current, comparison: .on, value: "2001-01-01"))]
        var watch = TimeEvaluation(folder.rules)
        let files = try WatchRoot(folder: folder).snapshot()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let start = try #require(calendar.date(from: DateComponents(year: 2001, month: 1, day: 1)))
        let before = start.addingTimeInterval(-1)
        #expect(watch.ready([], among: files, now: before).isEmpty)
        #expect(try Engine.preview(folder, now: before).isEmpty)
        #expect(watch.ready([], among: files, now: start) == [name])
        #expect(watch.ready([], among: files, now: start).isEmpty)
        let plan = try #require(try Engine.preview(folder, now: start).first)
        #expect(plan.timeSensitive)
        #expect(throws: RuleError.self) { try Engine.prepare(plan, in: folder) }
        #expect(!FileManager.default.fileExists(atPath: root.appending(component: "Books").path))
    }

    @Test func missingBirthDateAndMissingLastOpenedStayUnknownUnderNot() throws {
        let zero = FileTimestamp(seconds: 0, nanoseconds: 0)
        let file = Snapshot(identity: Identity(device: 1, inode: 1), size: 1, birth: zero, modified: zero, changed: zero)
        for source in [DateCondition.Source.created, .opened] {
            var filter = rule(.init(source: source, comparison: .older, value: "1"))
            filter.additionalConditions?[0].negated = true
            let row = try #require(filter.additionalConditions?.first)
            let now = Date()
            #expect(ConditionCheck(row, now: now).matches(filter, name: "a.pdf", ext: "pdf", file: file, now: now) == nil)
        }
    }
}
