import Foundation

/// Each row owns one comparison. Keep the legacy parser and its exact unit, case and calendar rules.
public struct RuleCondition: Identifiable, Codable, Equatable, Sendable {
    public enum Match: String, CaseIterable, Codable, Sendable {
        case all = "All", any = "Any", none = "None"
    }

    public enum Field: String, CaseIterable, Codable, Sendable {
        case filename = "Filename", extensions = "Extensions", kind = "Kind", size = "Size", age = "Age", date = "Date", group = "Group"
    }

    public let id: UUID
    public let field: Field
    public var text: String
    public var options: Conditions
    public var date: DateCondition?
    public var negated: Bool?
    public var match: Match?
    public var children: [RuleCondition]?

    public static let maximumDepth = 4
    public static let maximumCount = 32

    public var isTimed: Bool { field == .age || field == .date || children?.contains(where: \.isTimed) == true }
    var usesOpened: Bool { date?.source == .opened || children?.contains(where: \.usesOpened) == true }
    var usesDate: Bool { field == .date || children?.contains(where: \.usesDate) == true }
    var usesArrival: Bool { options.ageBasis == .arrival || date?.source == .arrival || children?.contains(where: \.usesArrival) == true }

    public init(_ field: Field, text: String = "") {
        self.field = field
        self.text = text
        id = UUID()
        options = Conditions()
        switch field {
        case .group:
            match = .all
            children = []
        case .size: options.sizeOperator = .greater
        case .date: date = DateCondition()
        case .age: options.age = .older
        case .kind: options.kind = .pdf
        case .filename, .extensions: break
        }
    }

    var extensions: [String] {
        text.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    }

    public var summary: String {
        (negated == true ? "Not " : "") + description
    }

    private var description: String {
        switch field {
        case .date: return date?.summary ?? "Date"
        case .group:
            let parts = (children ?? []).map(\.summary).joined(separator: ", ")
            return "\((match ?? .all).rawValue) of (\(parts))"
        case .filename:
            return ["Name \(options.nameOperator.rawValue) “\(text)”", options.summary]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        case .extensions: return "Extension in \(text)"
        case .size, .age, .kind: return options.summary
        }
    }

    static func validate(_ rows: [RuleCondition], for rule: Rule, depth: Int, ids: inout Set<UUID>) throws {
        guard !rows.isEmpty else { throw RuleError("Add a condition to each group or remove the empty group.") }
        guard depth <= maximumDepth else { throw RuleError("Nest groups at most four levels deep.") }
        for row in rows {
            guard ids.count < maximumCount, ids.insert(row.id).inserted else {
                throw RuleError("Use at most 32 distinct rows, including groups.")
            }
            guard (row.field == .date) == (row.date != nil) else { throw RuleError("Check the date comparison.") }
            if row.field == .group {
                guard let children = row.children, row.match != nil, row.negated == nil,
                      row.text.isEmpty, row.options == Conditions() else { throw RuleError("Invalid condition group.") }
                try validate(children, for: rule, depth: depth + 1, ids: &ids)
            } else {
                guard row.match == nil, row.children == nil else { throw RuleError("Only groups can have children.") }
                try row.validateLeaf(for: rule)
            }
        }
    }

    private func validateLeaf(for rule: Rule) throws {
        var expected = Conditions()
        switch field {
        case .date: try date?.validate(for: rule)
        case .group: throw RuleError("Expected an individual comparison.")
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
    package var needsLastOpened: Bool { additionalConditions?.contains(where: \.usesOpened) == true }

    public var isTimed: Bool {
        (conditions?.age ?? .any) != .any || additionalConditions?.contains(where: \.isTimed) == true
    }
}

/// Compile cutoffs and extension lists once per scan. Missing evidence cannot grant a move.
struct ConditionCheck {
    let row: RuleCondition
    let dateTest: DateCondition.Test?
    let boundary: Date?
    let extensions: Set<String>
    let children: [ConditionCheck]

    init(_ row: RuleCondition, now: Date) {
        self.row = row
        dateTest = row.date?.compile(now: now)
        children = row.children?.map { ConditionCheck($0, now: now) } ?? []
        boundary = row.options.ageBoundary(at: now)
        extensions = row.field == .extensions ? Set(row.extensions) : []
    }

    func matches(_ rule: Rule, name: String, ext: String, file: Snapshot, now: Date, skippingAge: Bool = false,
                 record: ((RuleCondition, Bool?) -> Void)? = nil) -> Bool? {
        if let match = row.match {
            return children.result(for: rule, name: name, ext: ext, file: file, now: now, skippingAge: skippingAge, match: match, record: record)
        }
        if skippingAge && (row.field == .age || row.field == .date) { return nil }
        guard let result = evaluate(rule, name: name, ext: ext, file: file, now: now) else { return nil }
        return row.negated == true ? !result : result
    }

    private func evaluate(_ rule: Rule, name: String, ext: String, file: Snapshot, now: Date) -> Bool? {
        let options = row.options
        switch row.field {
        case .group: return nil
        case .date:
            guard let date = row.date?.evidence(rule: rule, name: name, file: file, now: now) else { return nil }
            return dateTest?.accepts(date)
        case .kind:
            guard let kind = Conditions.Kind.detect(name) else { return nil }
            return kind == options.kind
        case .filename: return options.matchesName(name, text: row.text)
        case .extensions: return extensions.contains(ext)
        case .size:
            return options.matchesFile(name: name, size: file.size, date: nil, now: now, boundary: nil)
        case .age:
            guard let date = rule.clock(options.ageBasis ?? .modified, for: name, file: file, now: now),
                  date <= now, boundary != nil else { return nil }
            return options.matchesFile(name: name, size: file.size, date: date, now: now, boundary: boundary)
        }
    }
}

extension Array where Element == ConditionCheck {
    /// Unknown survives negation. Only a decisive comparison can short-circuit a group.
    func result(for rule: Rule, name: String, ext: String, file: Snapshot, now: Date,
                skippingAge: Bool = false, match: RuleCondition.Match = .all,
                record: ((RuleCondition, Bool?) -> Void)? = nil) -> Bool? {
        guard !isEmpty else { return nil }
        var unknown = false
        for check in self {
            let value = check.matches(rule, name: name, ext: ext, file: file, now: now, skippingAge: skippingAge, record: record)
            record?(check.row, value)
            guard let passed = value else {
                unknown = true
                continue
            }
            switch match {
            case .all where !passed: return false
            case .any where passed: return true
            case .none where passed: return false
            default: continue
            }
        }
        return unknown ? nil : match != .any
    }
}
