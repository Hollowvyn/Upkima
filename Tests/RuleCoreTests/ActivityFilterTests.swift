import RuleApplication
import Foundation
import RuleCore
import LocalStore
import Testing

@Suite struct ActivityFilterTests {
    private let folderID = UUID()

    private func entry(_ filename: String, rule: String = "Receipts", at date: Date = .now,
                       automatic: Bool? = true) -> Activity {
        var record = Activity(date: date, folderID: folderID, ruleName: rule,
                              source: filename, destination: "Filed/\(filename)")
        record.automatic = automatic
        return record
    }

    @Test func combinedFiltersPreserveOrderAndSupportUnicode() {
        let date = Date.now
        let recent = entry("Cafe\u{301}-二.pdf", at: date)
        let older = entry("Café-一.pdf", at: date)
        let entries = [recent, entry("Café.pdf", rule: "Receipts archive", at: date),
                       entry("Café.pdf", at: date, automatic: false), entry("Notes.txt", at: date), older]
        var filter = ActivityFilter()
        filter.query = "  CAFÉ  "
        filter.ruleName = "Receipts"
        filter.trigger = .automatic
        filter.outcome = .moved
        filter.period = .today
        #expect(filter.results(in: entries, now: recent.date) == [recent, older])
        filter.query = "missing"
        #expect(filter.results(in: entries).isEmpty)
        filter = ActivityFilter()
        #expect(filter.results(in: entries) == entries)
        filter.query = "archive"
        #expect(filter.results(in: entries) == [entries[1]])
        filter.query = "filed/notes"
        #expect(filter.results(in: entries) == [entries[3]])
    }

    @Test func outcomesCoverUndoFailuresRestoresAndLegacyRuns() {
        let success = entry("done.pdf", automatic: false)
        let legacy = entry("old.pdf", automatic: nil)
        var failed = entry("blocked.pdf")
        failed.error = "Folder unavailable"
        var blocked = entry("kept.pdf", automatic: false)
        blocked.undoError = "Original name occupied"
        var restored = entry("back.pdf")
        restored.undoneAt = .now
        let entries = [success, failed, blocked, restored, legacy]
        var filter = ActivityFilter()
        filter.outcome = .moved
        #expect(filter.results(in: entries) == [success, legacy])
        filter.outcome = .undone
        #expect(filter.results(in: entries) == [restored])
        filter.outcome = .errors
        #expect(filter.results(in: entries) == [failed, blocked])
        filter.query = "occupied"
        #expect(filter.results(in: entries) == [blocked])
        filter.query = "unavailable"
        #expect(filter.results(in: entries) == [failed])
        filter.query = ""
        filter.trigger = .manual
        #expect(filter.results(in: entries) == [blocked])
        filter.outcome = .all
        #expect(filter.results(in: entries) == [success, blocked])
    }

    @Test func periodsFollowDisplayedDateAndLocalCalendarAcrossShortDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 12)))
        let start = calendar.startOfDay(for: now)
        func midnight(_ offset: Int) throws -> Date {
            try #require(calendar.date(byAdding: .day, value: offset, to: start))
        }
        var restored = entry("restored.pdf", at: try midnight(-40))
        restored.undoneAt = now
        let today = entry("today.pdf", at: start)
        let yesterday = entry("yesterday.pdf", at: try midnight(-1))
        let previous = entry("saturday.pdf", at: yesterday.date.addingTimeInterval(-1))
        let weekStart = entry("week.pdf", at: try midnight(-6))
        let monthStart = entry("month.pdf", at: try midnight(-29))
        let entries = [entry("future.pdf", at: try midnight(1)), restored, today, yesterday, previous,
                       weekStart, entry("prior.pdf", at: try midnight(-7)), monthStart,
                       entry("older.pdf", at: try midnight(-30))]
        func results(_ period: ActivityFilter.Period) -> [Activity] {
            var filter = ActivityFilter()
            filter.period = period
            return filter.results(in: entries, now: now, calendar: calendar)
        }
        #expect(results(.today) == [restored, today])
        #expect(results(.yesterday) == [yesterday])
        #expect(results(.week) == [restored, today, yesterday, previous, weekStart])
        #expect(results(.month) == Array(entries[1...7]))
    }

    @Test func clearingEncryptedHistoryLeavesNoStaleMatches() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Store(directory: directory, testing: true)
        let saved = entry("private-receipt.pdf")
        try store.append([saved])
        var filter = ActivityFilter()
        filter.query = "receipt"
        filter.period = .today
        filter.outcome = .moved
        #expect(try filter.results(in: store.history(), now: saved.date) == [saved])
        try store.clearHistory()
        #expect(try filter.results(in: store.history()).isEmpty)
        let reopened = try Store(directory: directory, testing: true)
        #expect(try reopened.history().isEmpty)
    }
}
