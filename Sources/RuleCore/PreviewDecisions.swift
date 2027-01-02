import Foundation

/// A trace is materialized only when the user asks. Never reopen the source,
/// inspect a destination, or run an action to explain a previous preview.
package struct PreviewDecisions: Sendable, Equatable {
    package struct Step: Equatable, Sendable {
        package enum Result: String, Sendable {
            case passed = "True", failed = "False", unavailable = "Unavailable", skipped = "Skipped"
            case winner = "Winner", blocked = "Blocked", protected = "Protected"
        }
        package let title: String
        package let result: Result
        package let depth: Int
        init(_ title: String, _ result: Result, _ depth: Int = 0) {
            self.title = title
            self.result = result
            self.depth = depth
        }
    }

    private let rules: [Rule]
    private let now: Date
    private let unmatched: [String: Snapshot]

    package init(rules: [Rule], now: Date, unmatched: [String: Snapshot]) {
        self.rules = rules
        self.now = now
        self.unmatched = unmatched
    }

    package func trace(_ plan: Plan) -> [Step] {
        if plan.archiveSource != nil {
            return [Step(plan.ruleName, .winner), Step(plan.blockedReason ?? plan.displayDestination,
                                                       plan.blockedReason == nil ? .passed : .blocked, 1)]
        }
        return trace(name: plan.source.lastPathComponent, file: plan.original, plan: plan, rejection: nil)
    }

    package func trace(_ rejection: UnmatchedFile) -> [Step] {
        trace(name: (rejection.name as NSString).lastPathComponent, file: unmatched[rejection.name], plan: nil, rejection: rejection)
    }

    private func trace(name: String, file: Snapshot?, plan: Plan?, rejection: UnmatchedFile?) -> [Step] {
        guard let file else {
            return [Step(rejection?.reason ?? "File information unavailable.", .blocked)]
                + rules.map { Step($0.name + " · File excluded before matching", .skipped) }
        }
        let ext = (name as NSString).pathExtension.lowercased()
        var steps: [Step] = []
        var stopped: String?
        for rule in rules {
            if !rule.enabled {
                steps.append(Step(rule.name + " · Disabled", .skipped))
                continue
            }
            if let stopped {
                steps.append(Step(rule.name + " · Stopped at “\(stopped)”", .skipped))
                continue
            }
            let retained = rejection?.protectedBy == rule.id && rule.keepNewest != nil
            let outcome: Step.Result
            if plan?.ruleID == rule.id { outcome = .winner }
            else if rejection?.protectedBy == rule.id { outcome = .protected }
            else if rejection?.skippedBy == rule.id { outcome = .skipped }
            else if rejection?.stoppedBy == rule.id { outcome = .unavailable }
            else { outcome = .failed }
            steps.append(Step(rule.name, outcome))
            let details = comparisons(rule, name: name, ext: ext, file: file, retained: retained)
            steps += details
            if rule.documentMatch != nil {
                let failed = details.contains { $0.depth == 1 && ($0.result == .failed || $0.result == .unavailable) }
                let result: Step.Result = failed ? .skipped : (outcome == .failed || outcome == .unavailable ? outcome : .passed)
                steps.append(Step("Local text condition", result, 1))
            }
            if outcome != .failed {
                stopped = rule.name
                if let plan {
                    steps.append(Step(plan.blockedReason ?? "Proposed destination · \(plan.displayDestination)",
                                      plan.blockedReason == nil ? .passed : .blocked, 1))
                } else if let rejection {
                    steps.append(Step(rejection.reason, outcome, 1))
                }
            }
        }
        if stopped == nil, let rejection { steps.append(Step(rejection.reason, .failed)) }
        return steps
    }

    private func comparisons(_ rule: Rule, name: String, ext: String, file: Snapshot, retained: Bool) -> [Step] {
        var steps: [Step] = []
        var evaluating = true
        func check(_ title: String, _ value: @autoclosure () -> Bool?) {
            guard evaluating else { steps.append(Step(title, .skipped, 1)); return }
            let answer = value()
            steps.append(Step(title, answer.map { $0 ? .passed : .failed } ?? .unavailable, 1))
            evaluating = answer == true
        }
        let options = rule.conditions ?? Conditions()
        if !rule.extensions.isEmpty {
            check("Extension in \(rule.extensions.joined(separator: ", "))", rule.acceptsExtension(ext))
        }
        if !rule.contains.isEmpty {
            let field = options.ignoreExtension ? "Stem" : "Filename"
            let suffix = options.matchCase ? " (match case)" : ""
            check("\(field) \(options.nameOperator.rawValue) “\(rule.contains)”\(suffix)", options.matchesName(name, text: rule.contains))
        }
        if let kind = rule.captureKind {
            check("Native \(kind.label.lowercased())", kind.accepts(name))
        }
        if let pattern = rule.filenamePattern {
            check("Unique fields in \(pattern.text)", pattern.captures(in: name) != nil)
        }
        let checks = rule.additionalConditions?.map { ConditionCheck($0, now: now) }
        var results: [UUID: Step.Result] = [:]
        // Ranking and capture safety preflight the non-age rows before reading the rule clock.
        if evaluating, let checks, rule.keepNewest != nil || rule.needsClockEvidence {
            let pool = checks.result(for: rule, name: name, ext: ext, file: file, now: now, skippingAge: true) { row, value in
                if let value { results[row.id] = value ? .passed : .failed }
            }
            if pool == false { evaluating = false }
        }
        if let kind = rule.captureKind {
            check("Verified capture time", kind.capturedAt(name, file: file, now: now) == nil ? nil : true)
            if rule.renameInPlace == true { check("Needs a new capture name", !kind.isCanonical(name)) }
        }
        if options.kind != .any {
            check("Kind is \(options.kind.rawValue)", Conditions.Kind.detect(name) == options.kind)
        }
        if options.sizeOperator != .any {
            var size = options
            size.kind = .any
            size.age = .any
            check("\(size.sizeOperator.rawValue) \(size.amount) \(size.unit.rawValue)",
                  size.matchesFile(name: name, size: file.size, modified: file.modificationDate, now: now))
        }
        if let count = rule.keepNewest {
            check("Outside the newest \(count) matches", !retained)
        }
        if options.age != .any {
            let date = rule.clock(for: name, file: file, now: now)
            let basis = (options.ageBasis ?? .modified).label
            check("\(basis) \(options.age.rawValue.lowercased()) \(options.days) days",
                  date == nil ? nil : options.matchesFile(name: name, size: file.size, date: date,
                                                         now: now, boundary: options.ageBoundary(at: now)))
        }
        if let rows = rule.additionalConditions, let checks {
            if evaluating {
                _ = checks.result(for: rule, name: name, ext: ext, file: file, now: now) { row, value in
                    results[row.id] = value.map { $0 ? .passed : .failed } ?? .unavailable
                }
            }
            func append(_ row: RuleCondition, at depth: Int) {
                let title = row.match.map { "\($0.rawValue) of these conditions" } ?? row.summary
                steps.append(Step(title, results[row.id] ?? .skipped, depth))
                for child in row.children ?? [] { append(child, at: depth + 1) }
            }
            for row in rows { append(row, at: 1) }
        }
        return steps
    }
}
