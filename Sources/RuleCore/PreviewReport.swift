import Foundation

/// A single read-only scan. Only plans can ever be passed to the move engine.
public struct PreviewReport: Equatable, Sendable {
    public let plans: [Plan]
    public let unmatched: [UnmatchedFile]

    package let decisions: PreviewDecisions?

    package init(plans: [Plan], unmatched: [UnmatchedFile], decisions: PreviewDecisions? = nil) {
        self.decisions = decisions
        self.plans = plans
        self.unmatched = unmatched
    }

    package func holdingTransfers(_ waiting: [String: Int]) -> Self {
        guard !waiting.isEmpty else { return self }
        let reviewed = plans.map { plan in
            guard plan.blockedReason == nil, plan.archiveSource == nil, let seconds = waiting[plan.displaySource] else { return plan }
            var held = plan
            held.blockedReason = "Possible transfer. Auto-Move waits for \(seconds) seconds without changes. Refresh Preview after the write finishes."
            return held
        }
        return Self(plans: reviewed, unmatched: unmatched, decisions: decisions)
    }

    package func mergingArchive(_ archive: Self) -> Self {
        var reserved = Set(plans.filter { $0.blockedReason == nil }.map { $0.destination.path.lowercased() })
        let nested = archive.plans.map { plan in
            var plan = plan
            if plan.blockedReason == nil, !reserved.insert(plan.destination.path.lowercased()).inserted {
                plan.blockedReason = "Another file in this preview has the same destination."
            }
            return plan
        }
        return Self(plans: plans + nested, unmatched: unmatched + archive.unmatched, decisions: decisions)
    }
}

/// Kept in memory for this preview, without any file path or execution state.
public struct UnmatchedFile: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let reason: String
    public let protectedBy: UUID?

    package let skippedBy: UUID?
    package let stoppedBy: UUID?

    package init(name: String, reason: String, protectedBy: UUID? = nil, stoppedBy: UUID? = nil, skippedBy: UUID? = nil) {
        self.skippedBy = skippedBy
        self.stoppedBy = stoppedBy
        self.name = name
        self.reason = reason
        self.protectedBy = protectedBy
    }

    /// Explain the first rule that got furthest through the actual planner.
    /// A name mismatch is more useful than an unrelated rule's extension list.
    package static func explain(name: String, ext: String, size: Int64, modified: Date,
                        rules: [Rule], eligible: Rule?, evidence: Date? = nil) -> Self {
        if let rule = eligible, let conditions = rule.conditions {
            let detail = conditions.metadataMismatch(name: name, size: size, modified: modified, evidence: evidence)
            return Self(name: name, reason: "“\(rule.name)” \(detail)")
        }
        if let rule = rules.first(where: { $0.acceptsExtension(ext) }) {
            if let kind = rule.captureKind, !kind.accepts(name) {
                return Self(name: name, reason: "“\(rule.name)” needs a verifiable native \(kind.label.lowercased()) filename.")
            }
            if let pattern = rule.filenamePattern, pattern.captures(in: name) == nil {
                return Self(name: name, reason: "“\(rule.name)” needs one unambiguous, safe match for \(pattern.text).")
            }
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
    func metadataMismatch(name: String, size: Int64, modified: Date, evidence: Date?) -> String {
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
        let basis = ageBasis ?? .modified
        guard let clock = basis == .modified ? modified : evidence else {
            return "needs a reliable \(basis.label.lowercased()) date. Review this file manually."
        }
        let date = clock.formatted(date: .abbreviated, time: .shortened)
        let label = basis == .modified ? "Last modified" : basis.label
        return "needs a file \(basis.label.lowercased()) \(when). \(label) \(date)."
    }
}
