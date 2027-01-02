import Foundation

/// Calendar dates and local times are wall-clock values, not UTC offsets.
/// Rebuild the calendar interval once per scan, including after a time-zone change.
public struct DateCondition: Codable, Equatable, Sendable {
    public enum Source: String, Codable, CaseIterable, Sendable {
        case created = "Created", modified = "Modified", opened = "Last opened"
        case arrival = "Added to folder", capture = "Captured", current = "Current date or time"
    }
    public enum Comparison: String, Codable, CaseIterable, Sendable {
        case before = "before", on = "on", after = "after"
        case older = "older than", within = "within last"
        case earlier = "time before", later = "time at or after"

        public var prompt: String {
            switch self {
            case .before, .on, .after: "YYYY-MM-DD"
            case .older, .within: "Days"
            case .earlier, .later: "HH:mm"
            }
        }
    }

    public var source: Source
    public var comparison: Comparison
    public var value: String

    public init(source: Source = .created, comparison: Comparison = .on, value: String = "") {
        self.source = source
        self.comparison = comparison
        self.value = value
    }

    public var comparisons: [Comparison] {
        source == .current ? [.before, .on, .after, .earlier, .later] : [.before, .on, .after, .older, .within]
    }

    var summary: String {
        let units = comparison == .older || comparison == .within ? " days" : ""
        return "\(source.rawValue) \(comparison.rawValue) \(value)\(units)"
    }

    func validate(for rule: Rule) throws {
        guard source != .capture || rule.captureKind != nil else {
            throw RuleError("Choose a capture type to compare capture dates.")
        }
        guard comparisons.contains(comparison), compile(now: Date()) != nil else {
            throw RuleError("Use a valid \(comparison.prompt) value for \(source.rawValue.lowercased()).")
        }
    }

    enum Test: Sendable {
        case earlierThan(Date), onDay(DateInterval), atOrAfter(Date), schedule(Bool)

        func accepts(_ date: Date) -> Bool {
            switch self {
            case .earlierThan(let bound): date < bound
            case .onDay(let interval): date >= interval.start && date < interval.end
            case .atOrAfter(let bound): date >= bound
            case .schedule(let passes): passes
            }
        }
    }

    func compile(now: Date, zone: TimeZone = .current) -> Test? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func digits(_ part: Substring, _ count: Int) -> Int? {
            guard part.utf8.count == count, part.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int(part)
        }
        switch comparison {
        case .before, .on, .after:
            let parts = value.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 3, let y = digits(parts[0], 4), y > 0,
                  let m = digits(parts[1], 2), let d = digits(parts[2], 2),
                  let date = calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12)),
                  let day = calendar.dateInterval(of: .day, for: date) else { return nil }
            let check = calendar.dateComponents([.year, .month, .day], from: date)
            guard check.year == y, check.month == m, check.day == d else { return nil }
            if comparison == .before { return .earlierThan(day.start) }
            if comparison == .after { return .atOrAfter(day.end) }
            return .onDay(day)
        case .older, .within:
            guard value.utf8.count <= 5, let days = digits(value[...], value.utf8.count),
                  (1...36_500).contains(days), let boundary = calendar.date(byAdding: .day, value: -days, to: now) else { return nil }
            return comparison == .older ? .earlierThan(boundary) : .atOrAfter(boundary)
        case .earlier, .later:
            let parts = value.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let h = digits(parts[0], 2), h < 24, let m = digits(parts[1], 2), m < 60 else { return nil }
            let minutes = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
            let before = minutes < h * 60 + m
            return .schedule(comparison == .earlier ? before : !before)
        }
    }

    func evidence(rule: Rule, name: String, file: Snapshot, now: Date) -> Date? {
        let date: Date?
        switch source {
        case .current: return now
        case .created: date = file.birth.seconds > 0 ? file.creationDate : nil
        case .opened: date = file.lastOpened
        case .modified: date = file.modificationDate
        case .arrival: date = rule.clock(.arrival, for: name, file: file, now: now)
        case .capture: date = rule.clock(.capture, for: name, file: file, now: now)
        }
        guard let date, date <= now else { return nil }
        return date
    }
}
