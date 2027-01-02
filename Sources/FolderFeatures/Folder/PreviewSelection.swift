import Foundation
import Observation
import RuleCore

@MainActor @Observable
package final class PreviewSelection {
    package let decisions: PreviewDecisions?
    package private(set) var plans: [Plan]
    package private(set) var unmatched: [UnmatchedFile]
    package private(set) var selectedCount: Int
    package private(set) var selectedTrashCount: Int
    private struct Choice: Sendable {
        let plan: Plan
        var selected: Bool
    }
    private var selection: [URL: Choice]
    package private(set) var showUnmatched = false

    package func displayUnmatched(_ show: Bool) {
        showUnmatched = show && !unmatched.isEmpty
    }

    package var blockedCount: Int { plans.count - selection.count }
    package var selectedPlans: [Plan] {
        if selectedCount == plans.count { return plans }
        return plans.filter { isSelected($0) }
    }

    package nonisolated static func prepare(_ report: PreviewReport) async -> PreviewSelection {
        var selected = Dictionary<URL, Choice>(minimumCapacity: report.plans.count)
        var trash = 0
        for plan in report.plans where plan.blockedReason == nil {
            selected[plan.source] = Choice(plan: plan, selected: true)
            if plan.trash { trash += 1 }
        }
        return await PreviewSelection(report, selected: selected, trash: trash)
    }

    private init(_ report: PreviewReport, selected: [URL: Choice], trash: Int) {
        decisions = report.decisions
        plans = report.plans
        unmatched = report.unmatched
        selection = selected
        selectedCount = selected.count
        selectedTrashCount = trash
    }

    package func isSelected(_ plan: Plan) -> Bool {
        guard let choice = selection[plan.source] else { return false }
        return choice.selected && choice.plan == plan
    }

    package func setSelected(_ plan: Plan, selected: Bool) {
        // Blocked files and rows removed by automation have no entry.
        guard let current = selection[plan.source], current.plan == plan, current.selected != selected else { return }
        selection[plan.source]?.selected = selected
        selectedCount += selected ? 1 : -1
        if plan.trash { selectedTrashCount += selected ? 1 : -1 }
    }

    package func toggleAll() {
        let select = selectedCount == 0
        selection = selection.mapValues { Choice(plan: $0.plan, selected: select) }
        selectedCount = select ? selection.count : 0
        selectedTrashCount = select ? plans.lazy.filter { $0.trash && $0.blockedReason == nil }.count : 0
    }

    package func removeFiles(named names: Set<String>) {
        plans.removeAll { plan in
            guard names.contains(plan.displaySource) else { return false }
            if selection.removeValue(forKey: plan.source)?.selected == true {
                selectedCount -= 1
                if plan.trash { selectedTrashCount -= 1 }
            }
            return true
        }
        unmatched.removeAll { names.contains($0.name) }
        if unmatched.isEmpty { showUnmatched = false }
    }
}
