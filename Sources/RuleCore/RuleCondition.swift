import Foundation

/// Each row owns one comparison. Keep the legacy parser and its exact unit, case and calendar rules.
public struct RuleCondition: Identifiable, Codable, Equatable, Sendable {
    public enum Field: String, CaseIterable, Codable, Sendable {
        case filename = "Filename", extensions = "Extensions", kind = "Kind", size = "Size", age = "Age"
    }

    public let id: UUID
    public let field: Field
    public var text: String
    public var options: Conditions

    public init(_ field: Field, text: String = "") {
        self.field = field
        self.text = text
        id = UUID()
        options = Conditions()
        switch field {
        case .size: options.sizeOperator = .greater
        case .age: options.age = .older
        case .kind: options.kind = .pdf
        case .filename, .extensions: break
        }
    }

    var extensions: [String] {
        text.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    }

    public var summary: String {
        switch field {
        case .filename:
            return ["Name \(options.nameOperator.rawValue) “\(text)”", options.summary]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        case .extensions: return "Extension in \(text)"
        case .size, .age, .kind: return options.summary
        }
    }

    func validate(for rule: Rule) throws {
        var expected = Conditions()
        switch field {
        case .filename:
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw RuleError("Enter a filename comparison.")
            }
            try Engine.validateNames([], text: text)
            expected.nameOperator = options.nameOperator
            expected.matchCase = options.matchCase
            expected.ignoreExtension = options.ignoreExtension
        case .extensions:
            try Engine.validateNames(extensions, text: "")
        case .kind:
            guard options.kind != .any else { throw RuleError("Choose a file kind.") }
            expected.kind = options.kind
        case .size:
            guard options.sizeOperator != .any else { throw RuleError("Choose a size comparison.") }
            expected.sizeOperator = options.sizeOperator
            expected.amount = options.amount
            expected.unit = options.unit
        case .age:
            guard options.age != .any, options.ageBasis != .archiveTransfer else {
                throw RuleError("Choose a supported file age comparison.")
            }
            guard options.ageBasis != .capture || rule.captureKind != nil else {
                throw RuleError("Choose a capture kind to use capture time.")
            }
            expected.age = options.age
            expected.ageBasis = options.ageBasis
            expected.days = options.days
        }
        guard options == expected, field == .filename || field == .extensions || text.isEmpty else {
            throw RuleError("Use only the comparison and value for the selected field.")
        }
        try options.validate()
    }
}

extension Rule {
    public var isTimed: Bool {
        (conditions?.age ?? .any) != .any || additionalConditions?.contains { $0.field == .age } == true
    }
}

/// Compile cutoffs and extension lists once per scan. Missing evidence cannot grant a move.
struct ConditionCheck {
    let row: RuleCondition
    let boundary: Date?
    let extensions: Set<String>

    init(_ row: RuleCondition, now: Date) {
        self.row = row
        boundary = row.options.ageBoundary(at: now)
        extensions = row.field == .extensions ? Set(row.extensions) : []
    }

    func matches(_ rule: Rule, name: String, ext: String, file: Snapshot, now: Date) -> Bool? {
        let options = row.options
        switch row.field {
        case .filename: return options.matchesName(name, text: row.text)
        case .extensions: return extensions.contains(ext)
        case .kind, .size:
            return options.matchesFile(name: name, size: file.size, date: nil, now: now, boundary: nil)
        case .age:
            guard let date = rule.clock(options.ageBasis ?? .modified, for: name, file: file, now: now),
                  date <= now, boundary != nil else { return nil }
            return options.matchesFile(name: name, size: file.size, date: date, now: now, boundary: boundary)
        }
    }
}

extension Array where Element == ConditionCheck {
    /// A definite mismatch wins over unknown evidence in an all-of list.
    func result(for rule: Rule, name: String, ext: String, file: Snapshot, now: Date, skippingAge: Bool = false) -> Bool? {
        var result: Bool? = true
        for check in self where !skippingAge || check.row.field != .age {
            switch check.matches(rule, name: name, ext: ext, file: file, now: now) {
            case .some(true): continue
            case .some(false): return false
            case nil: result = nil
            }
        }
        return result
    }
}
