import SharedUI
import RuleCore
import SwiftUI

struct PreviewList: View {
    let model: FolderScreen

    var body: some View {
        let review = model.review
        VStack(alignment: .leading, spacing: 0) {
            if let review, !review.unmatched.isEmpty {
                HStack {
                    Picker("Preview results", selection: Binding(
                        get: { review.showUnmatched },
                        set: { review.displayUnmatched($0) }
                    )) {
                        Text("Matches (\(review.plans.count))").tag(false)
                        Text("Unmatched (\(review.unmatched.count))").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                    Button("Refresh", action: { model.send(.preview) }).help("Check files again (⌘R)")
                }.padding(.top, 12)
            }
            if let review, review.showUnmatched {
                UnmatchedList(files: review.unmatched, decisions: review.decisions)
            } else if let review, !review.plans.isEmpty {
                MatchToolbar(review: review, refresh: { model.send(.preview) })
                FileList(items: review.plans) { plan in
                    MatchRow(plan: plan, review: review)
                }
                MoveSelection(review: review, move: { model.send(.applySelection) })
            } else if !model.loading {
                EmptyPreview(model: model, canPreview: model.canPreview)
            } else {
                Spacer()
            }
        }
    }
}

private struct UnmatchedList: View {
    let files: [UnmatchedFile]
    let decisions: PreviewDecisions?

    var body: some View {
        Text("These files won’t move. Your selection in Matches is unchanged.")
            .font(.callout).foregroundStyle(.secondary).padding(.vertical, 12)
        FileList(items: files) { file in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(file.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(file.name)
                    Spacer()
                    if let decisions {
                        ExplainButton(name: file.name, first: files.first?.id == file.id) { decisions.trace(file) }
                    }
                }
                Text(file.reason).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(.vertical, 11)
        }
    }
}

private struct MatchToolbar: View {
    let review: PreviewSelection
    let refresh: () -> Void

    var body: some View {
        HStack {
            Text("\(review.selectedCount) selected · \(review.blockedCount) blocked").foregroundStyle(.secondary)
            Spacer()
            Button(review.selectedCount > 0 ? "Deselect All" : "Select All", action: review.toggleAll)
                .disabled(review.plans.count == review.blockedCount)
            if review.unmatched.isEmpty { Button("Refresh", action: refresh) }
        }.padding(.vertical, 14)
    }
}

private struct MatchRow: View {
    let plan: Plan
    let review: PreviewSelection

    private var selected: Binding<Bool> {
        Binding(get: { review.isSelected(plan) }, set: { review.setSelected(plan, selected: $0) })
    }

    var body: some View {
        let name = plan.displaySource
        HStack(spacing: 12) {
            Toggle("Select \(name)", isOn: selected).labelsHidden().disabled(plan.blockedReason != nil)
            VStack(alignment: .leading, spacing: 4) {
                FileLine(source: name, rule: plan.ruleName, target: plan.displayDestination, error: plan.blockedReason)
                ForEach(plan.actionPreview, id: \.self) { line in
                    Text(line).font(.callout).textSelection(.enabled)
                }
                if let policy = plan.conflictPolicy {
                    Text("If taken · \(policy.rawValue)").font(.caption).foregroundStyle(.secondary)
                }
                if !plan.captures.isEmpty {
                    Text(plan.captures.sorted { $0.key < $1.key }.map { "\($0.key) = \($0.value)" }.joined(separator: "   ·   "))
                        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            if let decisions = review.decisions {
                ExplainButton(name: name, first: review.plans.first?.id == plan.id) { decisions.trace(plan) }
            }
        }.padding(.vertical, 11)
    }
}

private struct MoveSelection: View {
    let review: PreviewSelection
    let move: () -> Void

    var body: some View {
        HStack {
            if review.selectedTrashCount > 0 {
                Label("\(review.selectedTrashCount) selected for macOS Trash", systemImage: "trash")
                    .font(.callout).foregroundStyle(.orange)
            } else {
                Text("Existing files are never replaced.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Apply \(review.selectedCount) Selected", action: move).buttonStyle(ActionStyle())
                .disabled(review.selectedCount == 0).help("Apply selected file actions (⌘↩)")
        }.padding(.vertical, 16)
    }
}

private struct EmptyPreview: View {
    let model: FolderScreen
    let canPreview: Bool

    private var title: String {
        guard canPreview else { return "No enabled rules" }
        return model.review == nil ? "Preview files" : "No matches"
    }

    private var message: String {
        if !canPreview {
            return "Create or enable a rule, then preview its matches."
        } else if model.folder.archiveRetentionDays != nil {
            return "Preview checks completed files in this folder and tracked files in dated archive batches. Adjust a rule or refresh."
        } else {
            return "Only completed files directly inside this folder are checked. Adjust a rule or refresh the preview."
        }
    }

    var body: some View {
        EmptyPane(symbol: "eye", title: title, message: message) {
            Button("Show Rules") { model.send(.select(.rules)) }.buttonStyle(ActionStyle(primary: false))
            if let review = model.review, !review.unmatched.isEmpty {
                Button("See Why Files Didn’t Match") { review.displayUnmatched(true) }.buttonStyle(ActionStyle())
            } else if canPreview {
                Button("Refresh", action: { model.send(.preview) }).buttonStyle(ActionStyle())
            }
        }
    }
}
