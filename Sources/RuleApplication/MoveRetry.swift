import Foundation
import RuleCore

/// Retained alongside the original candidate, never a replacement for it.
struct MoveRetry: Codable, Equatable, Sendable, Error {
    let attempt: Int
    let due: Date
    let rule: UUID
    let destination: String
    let parent: Identity?
    let outputs: [ActionOutput]?

    init?(after prior: MoveRetry?, plan: Plan, now: Date = Date()) {
        let attempts = prior?.attempt ?? 0
        guard (0..<3).contains(attempts) else { return nil }
        let next = attempts + 1
        attempt = next
        due = now.addingTimeInterval([1, 2, 4][next - 1])
        rule = plan.ruleID
        destination = plan.destination.path
        parent = plan.destinationFolder
        outputs = plan.outputs.isEmpty ? nil : plan.outputs
    }

    func permits(_ plan: Plan) -> Bool {
        rule == plan.ruleID && destination.utf8.elementsEqual(plan.destination.path.utf8)
            && (outputs ?? []) == plan.outputs
            && (parent == nil || parent == plan.destinationFolder)
    }
}
