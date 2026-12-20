import AppKit
import SwiftUI
import RuleCore

struct RuleEditor: View {
    private enum StartMode { case manual, arrivals, all }
    let model: Workspace
    let original: Rule?
    @State private var draft: Rule
    @State private var extensions: String
    @State private var start: StartMode
    @State private var showSample = true
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool

    init(model: Workspace, original: Rule?) {
        self.model = model
        self.original = original
        let rule = original ?? Rule(name: "", extensions: [], destination: "")
        _draft = State(initialValue: rule)
        _extensions = State(initialValue: rule.extensions.joined(separator: ", "))
        _start = State(initialValue: model.folder?.rules.isEmpty == true ? .arrivals : .manual)
    }

    private var running: Bool { model.folder.map { model.active.contains($0.id) } ?? false }
    private var willStart: Bool { !running && start != .manual && draft.enabled }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(original == nil ? "New rule" : "Edit rule").font(.title2.bold())
                Spacer()
                Button { showSample.toggle() } label: {
                    Label(showSample ? "Hide Preview" : "Show Preview", systemImage: "sidebar.right")
                }.buttonStyle(.borderless).help("Toggle the read-only sample")
                Divider().frame(height: 16)
                Toggle("Enabled", isOn: $draft.enabled).toggleStyle(.switch).controlSize(.small)
            }
            HStack(spacing: 16) {
                fields.frame(width: 476)
                if showSample, let folder = model.folder {
                    if draft.name.isEmpty && extensions.isEmpty && draft.contains.isEmpty && draft.conditions == nil {
                        VStack(spacing: 12) {
                            Image(systemName: "doc.text.magnifyingglass").font(.largeTitle)
                            Text("Live preview").font(.headline).foregroundStyle(.primary)
                            Text("Add a condition and a destination to see which files would move.")
                                .multilineTextAlignment(.center)
                        }.foregroundStyle(.secondary).padding(22)
                            .frame(width: 260, height: 350)
                            .background(Color.canvas, in: .rect(cornerRadius: 10))
                    } else {
                        RuleDraftPreview(folder: folder, rule: parsedRule).frame(width: 260, height: 350)
                    }
                }
            }
            Divider()
            if draft.enabled {
                if running {
                    Text(model.folder?.includeExisting == true
                        ? "Saving checks existing files again. New matches will also move automatically."
                        : "Auto-move is on for new files. Use Preview to check existing files.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Picker("After saving", selection: $start) {
                        Text("Keep auto-move off").tag(StartMode.manual)
                        Text("Auto-move new files only").tag(StartMode.arrivals)
                        Text("Auto-move existing & new files").tag(StartMode.all)
                    }
                    if start != .manual {
                        Text(start == .all
                             ? "All enabled rules will run on existing and new files in this folder."
                             : "All enabled rules will run on new arrivals, including files added while the app is closed. Existing files stay in place.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let problem { Banner(notice: Notice(text: problem, error: true)) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(willStart ? "Save & Start" : "Save Rule", action: save).keyboardShortcut(.defaultAction)
            }
        }.frame(width: showSample ? 752 : 476).padding(22).background(Color.rail).onAppear { nameFocused = true }
    }

    private var fields: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Rule name", text: $draft.name, prompt: Text("Rule name, e.g. File receipts"))
                    .focused($nameFocused)
                Divider()
                Text("Match all of these conditions").fontWeight(.semibold)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                    GridRow {
                        Text("Extensions")
                        TextField("Extensions", text: $extensions, prompt: Text("pdf, jpg, png")).labelsHidden()
                    }
                    GridRow {
                        Text("Name \(draft.conditions?.nameOperator.rawValue ?? "contains")")
                        TextField("Filename filter", text: $draft.contains, prompt: Text("Optional, e.g. receipt"))
                            .labelsHidden()
                    }
                }
                ConditionsEditor(conditions: $draft.conditions)
                Divider()
                destination
                RenameEditor(pattern: $draft.renamePattern, prefix: $draft.prefix)
            }.padding(4).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(height: 350).textFieldStyle(.roundedBorder)
    }

    private var destination: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Move to").fontWeight(.semibold)
                Spacer()
                if draft.externalDestination != nil || draft.needsDestination == true {
                    Button("Use Subfolder") {
                        draft.externalDestination = nil
                        draft.needsDestination = nil
                        draft.destination = ""
                    }
                }
                Button("Choose Folder…", action: chooseDestination)
            }
            if let target = draft.externalDestination {
                Label(target.path, systemImage: "folder").foregroundStyle(Color.pine)
                    .lineLimit(1).truncationMode(.middle).help(target.path)
            } else if draft.needsDestination == true {
                Text("This imported rule needs a local destination.").foregroundStyle(.secondary)
            } else {
                HStack {
                    Label(model.folder?.title ?? "This folder", systemImage: "folder")
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(Color.pine)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    TextField("Subfolder name", text: $draft.destination, prompt: Text("Subfolder, e.g. Receipts"))
                }
            }
        }
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a folder on the same volume. Folder Rules needs access to move matches here and restore them on undo."
        panel.prompt = "Use Destination"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let path = realpath(url.path, nil) else {
            problem = "Couldn’t open that folder. Check access and try again."
            return
        }
        defer { free(path) }
        do {
            draft.externalDestination = try Destination.selected(path: String(cString: path))
            draft.destination = ""
            draft.needsDestination = nil
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    private var parsedRule: Rule {
        var result = draft
        result.name = result.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let entered = extensions.trimmingCharacters(in: .whitespacesAndNewlines)
        result.extensions = entered.isEmpty ? [] : entered.components(separatedBy: ",").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        if result.renamePattern != nil { result.prefix = "" }
        return result
    }

    private func save() {
        let activate = willStart
        let result = parsedRule
        do {
            try Engine.validate(result)
            guard model.changeRules({ rules in
                if let index = rules.firstIndex(where: { $0.id == result.id }) { rules[index] = result }
                else { rules.append(result) }
            }) else {
                problem = model.notice?.text ?? "Couldn’t save the rule. Try again."
                return
            }
            dismiss()
            if activate { model.toggleWatch(includingExisting: start == .all) }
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
                        Text(rule.filterSummary + "  →  " + rule.outputSummary)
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
