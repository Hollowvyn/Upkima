import SwiftUI
import RuleCore

struct RuleEditor: View {
    let model: Workspace
    let original: Rule?
    @State private var draft: Rule
    @State private var extensions: String
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool

    init(model: Workspace, original: Rule?) {
        self.model = model
        self.original = original
        let rule = original ?? Rule(name: "", extensions: [], destination: "")
        _draft = State(initialValue: rule)
        _extensions = State(initialValue: rule.extensions.joined(separator: ", "))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(original == nil ? "New rule" : "Edit rule").font(.title2.bold())
                Spacer()
                Toggle("Enabled", isOn: $draft.enabled).toggleStyle(.switch).controlSize(.small)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                field("Rule name", "File receipts", $draft.name).focused($nameFocused)
                Divider().gridCellUnsizedAxes(.horizontal)
                field("Extensions", "pdf, jpg, png", $extensions)
                field("Name contains", "Optional, e.g. receipt", $draft.contains)
                Divider().gridCellUnsizedAxes(.horizontal)
                field("Move into", "Receipts", $draft.destination)
                field("Add prefix", "Optional, e.g. paid-", $draft.prefix)
            }
            .textFieldStyle(.roundedBorder)
            Text("Match any listed extension and the name filter, ignoring case. The destination is one subfolder inside \(model.folder?.title ?? "this folder").")
                .lineSpacing(2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Image(systemName: "folder")
                Text((draft.destination.isEmpty ? "Subfolder" : draft.destination) + "/" + draft.prefix + "{filename}")
                    .lineLimit(1).truncationMode(.middle)
            }.foregroundStyle(Color.pine).font(.system(.callout, design: .monospaced))
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.pine.opacity(0.07), in: .rect(cornerRadius: 9))
            if let problem { Banner(notice: Notice(text: problem, error: true)) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Rule", action: save).keyboardShortcut(.defaultAction)
            }
        }.frame(width: 440).padding(24).background(Color.rail).onAppear { nameFocused = true }
    }

    private func field(_ title: String, _ placeholder: String, _ text: Binding<String>) -> some View {
        GridRow {
            Text(title)
            TextField(title, text: text, prompt: Text(placeholder)).labelsHidden()
        }
    }

    private func save() {
        var result = draft
        result.name = result.name.trimmingCharacters(in: .whitespacesAndNewlines)
        result.extensions = extensions.components(separatedBy: ",").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        do {
            try Engine.validate(result)
            if model.changeRules({ rules in
                if let index = rules.firstIndex(where: { $0.id == result.id }) { rules[index] = result }
                else { rules.append(result) }
            }) { dismiss() }
            else { problem = model.notice?.text ?? "Couldn’t save the rule. Try again." }
        } catch { problem = error.localizedDescription }
    }
}

struct ImportSheet: View {
    let model: Workspace
    let backup: Backup
    @State private var index = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let groups = backup.configuration.folders.filter { !$0.rules.isEmpty }
        let source = groups[index]
        VStack(alignment: .leading, spacing: 16) {
            Text("Import into \(model.folder?.title ?? "")").font(.title2.bold())
            Picker("From backup", selection: $index) {
                ForEach(groups.indices, id: \.self) { i in Text(groups[i].path).tag(i) }
            }
            Text("Rules are appended disabled. Review each one before enabling it. Saved paths and settings aren’t applied.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(source.rules.indices, id: \.self) { i in
                        let rule = source.rules[i]
                        Text(rule.name).bold()
                        Text(rule.extensions.joined(separator: ", ") + "  →  " + rule.destination + "/" + rule.prefix + "{filename}")
                            .foregroundStyle(.secondary)
                        Divider()
                    }
                }
            }.frame(height: 155)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import \(source.rules.count)") {
                    guard let position = backup.configuration.folders.firstIndex(of: source) else { return }
                    if model.changeRules({ $0.append(contentsOf: backup.rules(forIndex: position)) }) {
                        model.settings = false
                        model.tell("Imported \(source.rules.count) disabled rules.")
                        dismiss()
                    }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 480).background(Color.rail)
    }
}
