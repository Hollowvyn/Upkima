import Foundation

/// Transient search state for the selected folder. Never persisted with the log.
public struct ActivityFilter: Equatable, Sendable {
    public enum Period: String, CaseIterable, Sendable {
        case all = "Any date", today = "Today", yesterday = "Yesterday"
        case week = "Last 7 days", month = "Last 30 days"

        fileprivate func range(now: Date, calendar: Calendar) -> Range<Date>? {
            guard self != .all, let today = calendar.dateInterval(of: .day, for: now) else { return nil }
            let daysBack = switch self {
            case .yesterday: 1
            case .week: 6
            case .month: 29
            default: 0
            }
            // Use whole local days, including today, even across daylight saving changes.
            guard let start = calendar.date(byAdding: .day, value: -daysBack, to: today.start) else { return nil }
            return start..<(self == .yesterday ? today.start : today.end)
        }
    }

    public enum Outcome: String, CaseIterable, Sendable {
        case all = "All outcomes", moved = "Moved", errors = "Errors", undone = "Undone"
    }

    public enum Trigger: String, CaseIterable, Sendable {
        case all = "All runs", automatic = "Automatic", manual = "Manual"
    }

    public var query = ""
    public var ruleName: String?
    public var period: Period = .all
    public var outcome: Outcome = .all
    public var trigger: Trigger = .all

    public init() {}

    public func results(in activity: [Activity], now: Date = .now, calendar: Calendar = .current) -> [Activity] {
        guard self != ActivityFilter() else { return activity }
        let range = period.range(now: now, calendar: calendar)
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return activity.filter { entry in
            if let ruleName, entry.ruleName != ruleName { return false }
            if trigger != .all, entry.automatic != (trigger == .automatic) { return false }
            // Filter by the same timestamp the user sees in Activity.
            if let range, !range.contains(entry.undoneAt ?? entry.date) { return false }
            let failed = entry.error != nil || entry.undoError != nil
            switch outcome {
            case .moved: guard !failed && entry.undoneAt == nil else { return false }
            case .errors: guard failed else { return false }
            case .undone: guard entry.undoneAt != nil else { return false }
            case .all: break
            }
            return text.isEmpty || [entry.source, entry.destination, entry.ruleName, entry.error, entry.undoError]
                .contains { $0?.localizedCaseInsensitiveContains(text) == true }
        }
    }
}
