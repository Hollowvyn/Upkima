import AppKit
import SwiftUI
import RuleCore

struct RuleEditor: View {
    private enum StartMode { case manual, arrivals, all }
    private enum Effect { case move, trash, protect }
    @State private var effect: Effect
    @State private var limit: Bool
    @State private var count: String
    let model: Workspace
    let original: Rule?
    @State private var draft: Rule
    @State private var extensions: String
    @State private var start: StartMode
    @State private var showSample = true
    @State private var problem: String?
    @State private var saved = false
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool

    init(model: Workspace, original: Rule?) {
        self.model = model
        self.original = original.flatMap { draft in model.folder?.rules.first { $0.id == draft.id } }
        let rule = original ?? Rule(name: "", extensions: [], destination: "")
        _draft = State(initialValue: rule)
        _effect = State(initialValue: rule.ignore == true ? .protect : rule.trash == true ? .trash : .move)
        _limit = State(initialValue: rule.keepNewest != nil)
        _count = State(initialValue: String(rule.keepNewest ?? 20))
        _extensions = State(initialValue: rule.extensions.joined(separator: ", "))
        _start = State(initialValue: original == nil && model.folder?.rules.isEmpty == true ? .arrivals : .manual)
    }

    private var running: Bool { model.folder.map { model.active.contains($0.id) } ?? false }
    private var willStart: Bool { effect != .protect && !running && start != .manual && draft.enabled }

    private var cleanup: Bool {
        effect == .trash || limit || (draft.conditions?.age ?? .any) != .any
    }

    private func previewFolder(_ folder: WatchedFolder) -> WatchedFolder {
        guard effect == .protect, original == nil else { return folder }
        var test = folder
        test.rules.insert(parsedRule, at: 0)
        return test
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(original == nil ? "New rule" : "Edit rule").font(.title2.bold())
                if original == nil && draft.name.isEmpty && draft.contains.isEmpty && extensions.isEmpty && draft.destination.isEmpty {
                    TemplateMenu(model: model)
                }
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
                            .frame(width: 260, height: 402)
                            .background(Color.canvas, in: .rect(cornerRadius: 10))
                    } else {
                        RuleDraftPreview(folder: previewFolder(folder), rule: parsedRule).frame(width: 260, height: 402)
                    }
                }
            }
            Divider()
            if draft.enabled && effect != .protect {
                if running {
                    Text(model.folder?.includeExisting == true
                        ? "Saving checks existing files again. New matches will also move automatically."
                        : "New files only is on. To clean older files too, choose Auto-Move Existing & New Files after saving.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Picker("After saving", selection: $start) {
                        Text("Keep auto-move off").tag(StartMode.manual)
                        Text("Auto-move new files only").tag(StartMode.arrivals)
                        Text("Auto-move existing & new files").tag(StartMode.all)
                    }
                    if cleanup && start == .manual {
                        Text("For a self-cleaning folder, choose existing & new files above. Each folder runs independently.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else if start != .manual {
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
        }.frame(width: showSample ? 752 : 476).padding(22).background(Color.rail)
            .onAppear { nameFocused = true }
            .onChange(of: effect) { old, new in
                guard original == nil, old != .protect, new != .protect else { return }
                for starter in [RuleTemplate.cleanup, .downloads, .screenshots] {
                    let trashName = starter.title.replacingOccurrences(of: "Archive ", with: "Trash ")
                    if new == .trash && draft.name == starter.title { draft.name = trashName }
                    if new == .move && draft.name == trashName { draft.name = starter.title }
                }
            }
    }

    private var fields: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                TextField("Rule name", text: $draft.name, prompt: Text("Rule name, e.g. File receipts"))
                    .focused($nameFocused)
                Divider()
                Picker("Action", selection: $effect) {
                    Text("Move to folder").tag(Effect.move)
                    Text("Move to Trash").tag(Effect.trash)
                    Text("Protect").tag(Effect.protect)
                }.pickerStyle(.segmented)
                if effect == .trash {
                    Label("Moves matches to macOS Trash. Undo works only while the file remains there. Folder Rules never empties Trash.", systemImage: "trash")
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else if effect == .protect {
                    Label(original == nil ? "This rule goes first. Matching files stay in place and skip all later rules."
                        : "Matching files stay in place and skip later rules. Move this rule above any cleanup rules.",
                        systemImage: "shield").font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
                if effect != .protect {
                    HStack(spacing: 8) {
                        Toggle("Keep the newest", isOn: $limit).toggleStyle(.checkbox)
                        if limit {
                            TextField("Number to keep", text: $count).labelsHidden().frame(width: 66)
                            Text("matching files").foregroundStyle(.secondary)
                        }
                    }
                }
                ConditionsEditor(conditions: $draft.conditions)
                if (limit || (draft.conditions?.age ?? .any) != .any) && effect != .protect {
                    Text(limit ? "The newest files by modification date stay put. Age applies to the rest."
                         : "Age uses the last edit, even for files added today. While watching, dates are checked every minute.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if effect == .move {
                    Divider()
                    destination
                    DisclosureGroup {
                        RenameEditor(pattern: $draft.renamePattern, prefix: $draft.prefix)
                    } label: {
                        Text(draft.renamePattern != nil ? "Rename · Template" : draft.prefix.isEmpty
                             ? "Rename files (optional)" : "Rename · Prefix “\(draft.prefix)”").lineLimit(1)
                    }
                }
            }.padding(4).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(height: 402).textFieldStyle(.roundedBorder).onSubmit { save() }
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
        result.ignore = effect == .protect ? true : nil
        result.trash = effect == .trash ? true : nil
        result.keepNewest = limit && effect != .protect
            ? (count.allSatisfy { $0.isNumber && $0.isASCII } ? Int(count) ?? 0 : 0) : nil
        if effect != .move {
            result.prefix = ""
            result.renamePattern = nil
            result.externalDestination = nil
            result.needsDestination = nil
            result.destination = ""
        }
        return result
    }

    private func save() {
        guard !saved else { return }
        let activate = willStart
        let result = parsedRule
        do {
            try Engine.validate(result)
            guard model.changeRules({ rules in
                if let index = rules.firstIndex(where: { $0.id == result.id }) { rules[index] = result }
                else if result.ignore == true { rules.insert(result, at: 0) }
                else { rules.append(result) }
            }) else {
                problem = model.notice?.text ?? "Couldn’t save the rule. Try again."
                return
            }
            saved = true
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
