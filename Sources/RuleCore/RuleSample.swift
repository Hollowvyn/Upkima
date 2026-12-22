import Foundation

extension Rule {
    /// The editor and the preview must agree on which rules get first refusal.
    public func place(in rules: inout [Rule]) {
        let position = rules.firstIndex { $0.id == id }
        if let position {
            rules[position] = self
        } else {
            rules.insert(self, at: ignore == true ? rules.startIndex : rules.endIndex)
        }
    }
}

public struct DraftPreview: Equatable, Sendable {
    public struct Match: Identifiable, Equatable, Sendable {
        public var id: String { name }
        public let name: String
        public let destination: String
        public let blockedReason: String?
    }

    public let checked: Int
    public let isComplete: Bool
    public let total: Int
    public let protectedCount: Int
    public let matches: [Match]

    public static let scanLimit = 500
    public static let displayLimit = 6

    public static func load(folder: WatchedFolder, rule: Rule) async throws -> Self {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            try scan(folder: folder, rule: rule)
        }
        let sample = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
        try Task.checkCancellation()
        return sample
    }

    static func scan(folder: WatchedFolder, rule: Rule, limit: Int = scanLimit, keep: Int = displayLimit) throws -> Self {
        var trial = folder
        var candidate = rule
        candidate.enabled = true
        candidate.place(in: &trial.rules)

        var checked = 0
        var complete = true
        var protectedNames: [String] = []
        let plans = try Engine.scan(trial, list: { directory, ranked in
            // A single extra entry distinguishes an exact-sized sample from a
            // truncated one. Ranking requires the entire set of competing files.
            let cap = ranked ? Int.max : max(0, limit)
            var entries = try directory.list(limit: cap == .max ? nil : cap + 1)
            if entries.count > cap {
                complete = false
                entries.removeLast()
            }
            checked = entries.count
            return entries
        }, onProtected: { name, id in
            // Asking for full skip reasons also inspects every unrelated file.
            if id == candidate.id { protectedNames.append(name) }
        })

        let visible = max(0, keep)
        if candidate.ignore == true {
            let examples = protectedNames.sorted().prefix(visible).map {
                Match(name: $0, destination: candidate.destinationLabel, blockedReason: nil)
            }
            return Self(checked: checked, isComplete: complete, total: protectedNames.count,
                        protectedCount: 0, matches: examples)
        }

        var count = 0
        var rows: [Match] = []
        for plan in plans where plan.ruleID == candidate.id {
            count += 1
            if rows.count < visible {
                rows.append(Match(name: plan.source.lastPathComponent, destination: plan.displayDestination,
                                  blockedReason: plan.blockedReason))
            }
        }
        return Self(checked: checked, isComplete: complete, total: count,
                    protectedCount: protectedNames.count, matches: rows)
    }
}
