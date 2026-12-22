import Foundation

/// A single read-only scan. Only plans can ever be passed to the move engine.
public struct PreviewReport: Equatable, Sendable {
    public let plans: [Plan]
    public let unmatched: [UnmatchedFile]
    public var unmatchedCount: Int { unmatched.count }

    package init(plans: [Plan], unmatched: [UnmatchedFile]) {
        self.plans = plans
        self.unmatched = unmatched
    }
}

/// Kept in memory for this preview, without any file path or execution state.
public struct UnmatchedFile: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let reason: String
    public let protectedBy: UUID?

    package init(name: String, reason: String, protectedBy: UUID? = nil) {
        self.name = name
        self.reason = reason
        self.protectedBy = protectedBy
    }

    /// Explain the first rule that got furthest through the actual planner.
    /// A name mismatch is more useful than an unrelated rule's extension list.
    package static func explain(name: String, ext: String, size: Int64, modified: Date,
                        rules: [Rule], eligible: Rule?) -> Self {
        if let rule = eligible, let conditions = rule.conditions {
            let detail = conditions.metadataMismatch(name: name, size: size, modified: modified)
            return Self(name: name, reason: "“\(rule.name)” \(detail)")
        }
        if let rule = rules.first(where: { $0.acceptsExtension(ext) }) {
            let filters = rule.conditions ?? Conditions()
            let field = filters.ignoreExtension ? "name without its extension" : "filename"
            let comparison = filters.matchCase ? " (case-sensitive)" : ""
            let test = "\(field) \(filters.nameOperator.rawValue) “\(rule.contains)”\(comparison)"
            return Self(name: name, reason: "“\(rule.name)” applies when the \(test).")
        }
        guard let rule = rules.first else {
            return Self(name: name, reason: "No rules are enabled for this folder.")
        }
        let expected = rule.extensions.prefix(3).map { "." + $0 }.formatted(.list(type: .or))
        let others = rule.extensions.count > 3 ? " or \(rule.extensions.count - 3) more" : ""
        let actual = ext.isEmpty ? "no extension" : ".\(ext)"
        return Self(name: name, reason: "“\(rule.name)” needs \(expected)\(others). This file has \(actual).")
    }
}

extension Rule {
    func acceptsExtension(_ lowercased: String) -> Bool {
        extensions.isEmpty || extensions.contains { $0.lowercased() == lowercased }
    }
}

private extension Conditions {
    func metadataMismatch(name: String, size: Int64, modified: Date) -> String {
        if kind != .any {
            let actual = Kind.detect(name)
            if actual != kind {
                let result = actual.map { "This file is classified as \($0.rawValue)." }
                    ?? "The file kind is unknown."
                return "needs \(kind.rawValue). \(result)"
            }
        }
        if sizeOperator != .any {
            // Use the evaluator's byte conversion and exact boundary behavior.
            var sizeOnly = self
            sizeOnly.kind = .any
            sizeOnly.age = .any
            if !sizeOnly.matchesFile(name: name, size: size, modified: modified) {
                let expected = "\(sizeOperator.rawValue.lowercased()) \(amount) \(unit.rawValue)"
                let actual = size == 1 ? "1 byte" : "\(size.formatted()) bytes"
                return "needs \(expected). This file is \(actual)."
            }
        }
        let duration = days == "1" ? "1 day" : "\(days) days"
        let when = age == .older ? "more than \(duration) ago" : "within the last \(duration)"
        let date = modified.formatted(date: .abbreviated, time: .shortened)
        return "needs a file modified \(when). Last modified \(date)."
    }
}
