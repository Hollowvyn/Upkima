import RuleCore
import SwiftUI

struct ImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let model: Workspace
    private let backup: Backup
    private let sources: [Int]
    @State private var selected: Int

    init(model: Workspace, backup: Backup) {
        self.model = model
        self.backup = backup
        let folders = backup.configuration.folders
        sources = folders.indices.filter { !folders[$0].rules.isEmpty }
        _selected = State(initialValue: sources.first ?? 0)
    }

    var body: some View {
        let rules = sources.isEmpty ? [] : backup.configuration.folders[selected].rules
        VStack(alignment: .leading, spacing: 16) {
            Text("Import into \(model.folder?.title ?? "")").font(.title2.bold())
            Picker("From backup", selection: $selected) {
                ForEach(sources, id: \.self) { i in Text(backup.configuration.folders[i].path).tag(i) }
            }
            Text("Rules are appended disabled. Review each one before enabling it. Saved paths and settings aren’t applied.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    // Backup IDs can repeat. Positions stay fixed within each source.
                    ForEach(rules.indices, id: \.self) { i in
                        let rule = rules[i]
                        Text(rule.name).bold()
                        Text(rule.filterSummary + "  →  " + rule.outputSummary)
                            .foregroundStyle(.secondary)
                        Divider()
                    }
                }.id(selected)
            }.frame(height: 155)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import \(rules.count)", action: importRules)
                    .keyboardShortcut(.defaultAction).disabled(rules.isEmpty)
            }
        }.padding(24).frame(width: 480).background(Color.rail)
    }

    private func importRules() {
        let rules = backup.rules(forIndex: selected)
        guard !rules.isEmpty, model.changeRules({ $0.append(contentsOf: rules) }) else { return }
        model.settings = false
        model.tell("Imported \(rules.count) disabled rules.")
        dismiss()
    }
}
