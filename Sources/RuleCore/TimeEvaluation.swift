import Foundation

/// Track changes to the answers of date predicates, including the expiry
/// of a protection rule. The planner still decides which action wins.
package struct TimeEvaluation: Sendable {
    private let timed: [Rule]
    private let ranked: [Rule]
    private var previous: [String: Set<UUID>] = [:]
    package var ranking: Bool { !ranked.isEmpty }
    package var needsLastOpened: Bool { timed.contains(where: \.needsLastOpened) }
    package var needsArrivalEvidence: Bool { timed.contains(where: \.needsArrivalEvidence) }
    package var needsStableFiles: Bool { ranking || !timed.isEmpty }

    package init(_ rules: [Rule]) {
        timed = rules.filter { $0.enabled && $0.isTimed }
        ranked = rules.filter { $0.enabled && $0.keepNewest != nil }
    }

    private func accepts(_ rule: Rule, _ name: String) -> Bool {
        rule.acceptsName((name as NSString).lastPathComponent, ext: (name as NSString).pathExtension.lowercased())
    }

    package func awaitsChange(_ name: String) -> Bool {
        canRank(name) || timed.contains { accepts($0, name) }
    }

    package func canRank(_ name: String) -> Bool {
        ranked.contains { accepts($0, name) }
    }

    package mutating func ready(_ newlySettled: Set<String>, among delivered: [String: Snapshot], now: Date) -> Set<String> {
        var due = newlySettled
        if !timed.isEmpty {
            let checks = timed.map { rule in
                (rule, rule.conditions?.ageBoundary(at: now), rule.additionalConditions?.map { ConditionCheck($0, now: now) })
            }
            var next: [String: Set<UUID>] = [:]
            next.reserveCapacity(delivered.count)
            for (path, file) in delivered {
                let name = (path as NSString).lastPathComponent
                var passes = Set<UUID>()
                for (rule, boundary, rows) in checks where accepts(rule, name) {
                    if let rows, rows.result(for: rule, name: name, ext: (name as NSString).pathExtension.lowercased(),
                                             file: file, now: now) != true { continue }
                    if rule.conditions?.matchesFile(name: name, size: file.size,
                                                    date: rule.clock(for: name, file: file, now: now), now: now, boundary: boundary) ?? true {
                        passes.insert(rule.id)
                    }
                }
                if let last = previous[path], last != passes { due.insert(path) }
                next[path] = passes
            }
            previous = next
        }

        if ranking && due.contains(where: canRank) {
            due.formUnion(delivered.keys.filter(canRank))
        }
        return due
    }
}
