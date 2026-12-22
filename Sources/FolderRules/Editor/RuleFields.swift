import AppKit
import RuleCore
import SwiftUI

struct RuleFields: View {
    let folderTitle: String
    @Binding var draft: RuleDraft
    @Binding var problem: String?
    @FocusState private var nameFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                TextField("Rule name", text: $draft.rule.name, prompt: Text("Rule name, e.g. File receipts"))
                    .focused($nameFocused)
                Divider()
                ActionPicker(isNew: draft.isNew, effect: $draft.effect)
                Text("Match all of these conditions").fontWeight(.semibold)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                    GridRow {
                        Text("Extensions")
                        TextField("Extensions", text: $draft.extensions, prompt: Text("pdf, jpg, png")).labelsHidden()
                    }
                    GridRow {
                        Text("Name \(draft.conditions.nameOperator.rawValue)")
                        TextField("Filename filter", text: $draft.rule.contains, prompt: Text("Optional, e.g. receipt"))
                            .labelsHidden()
                    }
                }
                if draft.effect != .protect {
                    HStack(spacing: 8) {
                        Toggle("Keep the newest", isOn: $draft.limit).toggleStyle(.checkbox)
                        if draft.limit {
                            TextField("Number to keep", text: $draft.count).labelsHidden().frame(width: 66)
                            Text("matching files").foregroundStyle(.secondary)
                        }
                    }
                }
                ConditionsEditor(filters: $draft.conditions)
                if draft.hasRetention && draft.effect != .protect {
                    Text(draft.limit ? "The newest files by modification date stay put. Age applies to the rest."
                         : "Age uses the last edit, even for files added today. While watching, dates are checked every minute.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if draft.effect == .move {
                    Divider()
                    MoveDestination(folderTitle: folderTitle, rule: $draft.rule, problem: $problem)
                    RenameEditor(pattern: $draft.rule.renamePattern, prefix: $draft.rule.prefix)
                }
            }.padding(4).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(height: 402).textFieldStyle(.roundedBorder)
            .onAppear { nameFocused = true }
    }
}

private struct ActionPicker: View {
    let isNew: Bool
    @Binding var effect: RuleDraft.Effect

    var body: some View {
        Picker("Action", selection: $effect) {
            Text("Move to folder").tag(RuleDraft.Effect.move)
            Text("Move to Trash").tag(RuleDraft.Effect.trash)
            Text("Protect").tag(RuleDraft.Effect.protect)
        }.pickerStyle(.segmented)
        if effect == .trash {
            Label("Moves matches to macOS Trash. Undo works only while the file remains there. Folder Rules never empties Trash.", systemImage: "trash")
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        } else if effect == .protect {
            Label(isNew ? "This rule goes first. Matching files stay in place and skip all later rules."
                : "Matching files stay in place and skip later rules. Move this rule above any cleanup rules.",
                systemImage: "shield").font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MoveDestination: View {
    let folderTitle: String
    @Binding var rule: Rule
    @Binding var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Move to").fontWeight(.semibold)
                Spacer()
                if rule.externalDestination != nil || rule.needsDestination == true {
                    Button("Use Subfolder") { setDestination(nil) }
                }
                Button("Choose Folder…", action: chooseDestination)
            }
            if let target = rule.externalDestination {
                Label(target.path, systemImage: "folder").foregroundStyle(Color.pine)
                    .lineLimit(1).truncationMode(.middle).help(target.path)
            } else if rule.needsDestination == true {
                Text("This imported rule needs a local destination.").foregroundStyle(.secondary)
            } else {
                HStack {
                    Label(folderTitle, systemImage: "folder")
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(Color.pine)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    TextField("Subfolder name", text: $rule.destination, prompt: Text("Subfolder, e.g. Receipts"))
                }
            }
        }
    }

    private func chooseDestination() {
        let message = "Choose a folder on the same volume. Folder Rules needs access to move matches here and restore them on undo."
        guard let url = NSOpenPanel.chooseDirectory(prompt: "Use Destination", message: message) else { return }
        do {
            setDestination(try Destination.selected(path: url.resolvedDirectoryPath()))
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    private func setDestination(_ target: Destination?) {
        rule.externalDestination = target
        rule.needsDestination = nil
        rule.destination = ""
    }
}
