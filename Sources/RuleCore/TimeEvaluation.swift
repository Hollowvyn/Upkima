import Foundation

extension Snapshot {
    var modificationDate: Date {
        Date(timeIntervalSince1970: Double(modified[0]) + Double(modified[1]) / 1_000_000_000)
    }
}

/// Track changes to the answers of date predicates, including the expiry
/// of a protection rule. The planner still decides which action wins.
struct TimeEvaluation: Sendable {
    private let timed: [Rule]
    private let ranked: [Rule]
    private var previous: [String: Set<UUID>] = [:]
    var ranking: Bool { !ranked.isEmpty }
    var needsStableFiles: Bool { ranking || !timed.isEmpty }

    init(_ rules: [Rule]) {
        timed = rules.filter { $0.enabled && ($0.conditions?.age ?? .any) != .any }
        ranked = rules.filter { $0.enabled && $0.keepNewest != nil }
    }

    private func accepts(_ rule: Rule, _ name: String) -> Bool {
        rule.acceptsExtension((name as NSString).pathExtension.lowercased())
            && (rule.conditions ?? Conditions()).matchesName(name, text: rule.contains)
    }

    func awaitsChange(_ name: String) -> Bool {
        canRank(name) || timed.contains { accepts($0, name) }
    }

    func canRank(_ name: String) -> Bool {
        ranked.contains { accepts($0, name) }
    }

    mutating func ready(_ newlySettled: Set<String>, among delivered: [String: Snapshot], now: Date) -> Set<String> {
        var due = newlySettled
        if !timed.isEmpty {
            let checks = timed.map { ($0, $0.conditions?.ageBoundary(at: now)) }
            var next: [String: Set<UUID>] = [:]
            next.reserveCapacity(delivered.count)
            for (name, file) in delivered {
                var passes = Set<UUID>()
                for (rule, boundary) in checks where accepts(rule, name) {
                    if rule.conditions?.matchesFile(name: name, size: file.size,
                                                    modified: file.modificationDate, now: now, boundary: boundary) == true {
                        passes.insert(rule.id)
                    }
                }
                if let last = previous[name], last != passes { due.insert(name) }
                next[name] = passes
            }
            previous = next
        }

        if ranking && due.contains(where: canRank) {
            due.formUnion(delivered.keys.filter(canRank))
        }
        return due
    }
}
