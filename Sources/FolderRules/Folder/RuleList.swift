import RuleCore
import SwiftUI

struct RuleList: View {
    let model: Workspace
    let folder: WatchedFolder

    var body: some View {
        HStack {
            Text("First match wins, top to bottom.").font(.callout).foregroundStyle(.secondary)
            Spacer()
            TemplateMenu(model: model)
            Button("New Rule", systemImage: "plus", action: model.newRule)
                .buttonStyle(ActionStyle(primary: false))
        }.padding(.vertical, 16)
        ScrollView {
            LazyVStack(spacing: 9) {
                ForEach(Array(folder.rules.enumerated()), id: \.element.id) { index, rule in
                    RuleRow(model: model, rule: rule, index: index, total: folder.rules.count)
                }
            }
        }
        Divider()
        HStack {
            WatchStatus(watching: model.active.contains(folder.id), cleanup: folder.hasCleanup,
                        includeExisting: folder.includeExisting == true)
            Spacer()
            Button("Preview Matches", systemImage: "eye", action: model.preview)
                .buttonStyle(ActionStyle()).disabled(!model.canPreview).help("Preview matches (⌘R)")
        }.padding(.vertical, 16)
    }
}

private struct WatchStatus: View {
    let watching: Bool
    let cleanup: Bool
    let includeExisting: Bool

    private var title: String {
        guard watching else { return "Auto-move is off" }
        return cleanup ? "Automatic cleanup is on" : "Auto-move is on"
    }

    private var detail: String {
        guard watching else { return "Choose Start Auto-Move to run enabled rules." }
        if cleanup {
            return includeExisting ? "Checks this folder every minute and on arrivals."
                                   : "Only new arrivals are checked as they age."
        }
        return includeExisting ? "Matches run on start, on rule edits and as files arrive."
                               : "Catches up after quitting. Pause to skip new arrivals."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).fontWeight(.medium).foregroundStyle(watching ? Color.pine : .primary)
            Text(detail).foregroundStyle(.secondary).font(.callout)
        }
    }
}

private struct RuleRow: View {
    let model: Workspace
    let rule: Rule
    let index: Int
    let total: Int

    private var enabled: Binding<Bool> {
        Binding(get: { rule.enabled }, set: { value in
            changeRules { $0[index].enabled = value }
        })
    }

    var body: some View {
        HStack(spacing: 13) {
            Text("\(index + 1)").font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(Color.pine).frame(width: 28, height: 28)
                .background(Color.pine.opacity(0.09), in: .circle)
            Button(action: edit) { RuleSummary(rule: rule) }
                .buttonStyle(.plain).opacity(rule.enabled ? 1 : 0.6).help("Edit \(rule.name)")
            Toggle("Enable \(rule.name)", isOn: enabled)
                .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(rule.needsDestination == true)
            Menu {
                Button("Edit Rule…", action: edit)
                Button("Move Up") { changeRules { $0.swapAt(index, index - 1) } }.disabled(index == 0)
                Button("Move Down") { changeRules { $0.swapAt(index, index + 1) } }.disabled(index + 1 == total)
                Divider()
                Button("Delete Rule…", role: .destructive, action: delete)
            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton)
                .menuIndicator(.hidden).fixedSize().accessibilityLabel("Rule options")
        }.padding(15).background(Color.primary.opacity(0.024), in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.hairline))
    }

    private func edit() { model.sheet = .editor(rule) }

    private func changeRules(_ edit: (inout [Rule]) -> Void) {
        // A menu or confirmation can outlive the row at this position.
        guard let rules = model.folder?.rules, rules.count == total, rules[index] == rule else { return }
        model.changeRules(edit)
    }

    private func delete() {
        guard model.confirm("Delete \(rule.name)?", "Already moved files stay in place.", "Delete") else { return }
        changeRules { $0.remove(at: index) }
    }
}

private struct RuleSummary: View {
    let rule: Rule

    var body: some View {
        let filter = rule.filterSummary
        let output = rule.outputSummary
        VStack(alignment: .leading, spacing: 6) {
            Text(rule.name).font(.system(size: 14, weight: .semibold))
            Text(filter).foregroundStyle(.secondary).help(filter)
            HStack(spacing: 6) {
                Image(systemName: rule.ignore == true ? "shield" : rule.trash == true ? "trash" : "folder")
                Text(output).truncationMode(.middle).help(output)
            }.foregroundStyle(rule.trash == true ? Color.orange : Color.pine)
        }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
    }
}

extension Rule {
    var filterSummary: String {
        var parts: [String] = []
        if let keepNewest { parts.append("Keep newest \(keepNewest)") }
        if !extensions.isEmpty { parts.append(extensions.map { "." + $0 }.joined(separator: ", ")) }
        let comparison = conditions?.nameOperator.rawValue ?? "contains"
        if !contains.isEmpty { parts.append("name \(comparison) “\(contains)”") }
        if let info = conditions?.summary, !info.isEmpty { parts.append(info) }
        return parts.joined(separator: " · ")
    }

    var outputSummary: String {
        if ignore == true { return "Keep in place · Skip later rules" }
        if trash == true { return "Move to macOS Trash" }
        if needsDestination == true { return "Edit to choose a destination" }
        return destinationLabel + "/" + (renamePattern ?? prefix + "{filename}")
    }
}
