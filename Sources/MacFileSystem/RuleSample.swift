import Foundation
import RuleCore

extension DraftPreview {
    public static func load(folder: WatchedFolder, rule: Rule, userProtectedDirectories: [String] = []) async throws -> Self {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            try scan(folder: folder, rule: rule, userProtectedDirectories: userProtectedDirectories)
        }
        let sample = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
        try Task.checkCancellation()
        return sample
    }

    static func scan(folder: WatchedFolder, rule: Rule, limit: Int = scanLimit, keep: Int = displayLimit,
                     userProtectedDirectories: [String] = []) throws -> Self {
        var trial = folder
        trial.watching = false // An unsaved editor sample never reads documents.
        var candidate = rule
        candidate.enabled = true
        candidate.place(in: &trial.rules)

        var checked = 0
        var complete = true
        var protectedNames: [String] = []
        var protectionReason: String?
        let plans = try Engine.scan(trial, userProtectedDirectories: userProtectedDirectories, list: { directory, ranked in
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
        }, onSafetyProtected: { reason in
            if protectionReason == nil { protectionReason = reason }
        }, onUnavailable: { id in
            if id == candidate.id && protectionReason == nil {
                if candidate.documentMatch != nil {
                    protectionReason = "Text matching is off in editor samples. Save, start the watch and use Preview."
                    return
                }
                protectionReason = "Some files lack required metadata. They stay in place. See Why? in Preview."
            }
        })

        let visible = max(0, keep)
        if candidate.ignore == true {
            let examples = protectedNames.sorted().prefix(visible).map {
                Match(name: $0, destination: candidate.destinationLabel, blockedReason: nil)
            }
            return Self(checked: checked, isComplete: complete, total: protectedNames.count,
                        protectedCount: 0, matches: examples, protectionReason: protectionReason)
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
                    protectedCount: protectedNames.count, matches: rows, protectionReason: protectionReason)
    }
}
