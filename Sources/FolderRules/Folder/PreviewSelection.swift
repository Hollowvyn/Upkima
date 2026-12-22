import Foundation
import Observation
import RuleCore

@MainActor @Observable
final class PreviewSelection {
    private(set) var plans: [Plan]
    private(set) var unmatched: [UnmatchedFile]
    private(set) var selectedCount: Int
    private(set) var selectedTrashCount: Int
    private var selection: [URL: Bool]
    var showUnmatched = false

    var blockedCount: Int { plans.count - selection.count }
    var selectedPlans: [Plan] {
        if selectedCount == plans.count { return plans }
        return plans.filter { isSelected($0) }
    }

    nonisolated static func prepare(_ report: PreviewReport) async -> PreviewSelection {
        var selected = Dictionary<URL, Bool>(minimumCapacity: report.plans.count)
        var trash = 0
        for plan in report.plans where plan.blockedReason == nil {
            selected[plan.source] = true
            if plan.trash { trash += 1 }
        }
        return await PreviewSelection(report, selected: selected, trash: trash)
    }

    private init(_ report: PreviewReport, selected: [URL: Bool], trash: Int) {
        plans = report.plans
        unmatched = report.unmatched
        selection = selected
        selectedCount = selected.count
        selectedTrashCount = trash
    }

    func isSelected(_ plan: Plan) -> Bool { selection[plan.source] == true }

    func setSelected(_ plan: Plan, selected: Bool) {
        // Blocked files and rows removed by automation have no entry.
        guard let current = selection[plan.source], current != selected else { return }
        selection[plan.source] = selected
        selectedCount += selected ? 1 : -1
        if plan.trash { selectedTrashCount += selected ? 1 : -1 }
    }

    func toggleAll() {
        let select = selectedCount == 0
        selection = selection.mapValues { _ in select }
        selectedCount = select ? selection.count : 0
        selectedTrashCount = select ? plans.lazy.filter { $0.trash && $0.blockedReason == nil }.count : 0
    }

    func removeFiles(named names: Set<String>) {
        plans.removeAll { plan in
            guard names.contains(plan.source.lastPathComponent) else { return false }
            if selection.removeValue(forKey: plan.source) == true {
                selectedCount -= 1
                if plan.trash { selectedTrashCount -= 1 }
            }
            return true
        }
        unmatched.removeAll { names.contains($0.name) }
        if unmatched.isEmpty { showUnmatched = false }
    }
}
