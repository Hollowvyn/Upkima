import SharedUI
import RuleCore
import SwiftUI

struct RuleFields: View {
    let choose: () throws -> Destination?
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
                if draft.effect == .sequence { ActionRows(actions: $draft.actions) }
                if draft.supportsConflictPolicy {
                    Picker("If the name is taken", selection: Binding(
                        get: { draft.rule.conflictPolicy ?? .block },
                        set: { draft.rule.conflictPolicy = $0 == .block ? nil : $0 }
                    )) {
                        ForEach(ConflictPolicy.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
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
                DocumentOptions(draft: $draft)
                Toggle("Extract fields from the filename", isOn: Binding(
                    get: { draft.rule.filenamePattern != nil },
                    set: { draft.rule.filenamePattern = $0 ? FilenamePattern("{project}-{number}") : nil }
                )).toggleStyle(.checkbox)
                if draft.rule.filenamePattern != nil {
                    TextField("Filename pattern", text: Binding(
                        get: { draft.rule.filenamePattern?.text ?? "" },
                        set: { draft.rule.filenamePattern = FilenamePattern($0) }
                    ), prompt: Text("{project}-{number}"))
                    Text("Match the whole name without its extension. Use {fields} in the subfolder or filename template. Ambiguous matches are skipped.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ConditionRows(rows: $draft.rows)
                Picker("Capture type", selection: $draft.rule.captureKind) {
                    Text("Any file")
                        .tag(nil as Rule.CaptureKind?)
                    Text("macOS screenshot").tag(Optional(Rule.CaptureKind.screenshot))
                    Text("macOS screen recording").tag(Optional(Rule.CaptureKind.screenRecording))
                }
                if draft.effect != .protect && draft.effect != .rename && draft.effect != .sequence {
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
                    Text(retentionHelp)
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if draft.effect == .move {
                    Divider()
                    MoveDestination(choose: choose, folderTitle: folderTitle, rule: $draft.rule, problem: $problem)
                    if draft.rule.datedArchive != true {
                        DateFolderEditor(folders: $draft.rule.dateFolders)
                    }
                    if draft.rule.dateFolders == nil && draft.rule.externalDestination == nil && draft.rule.needsDestination != true {
                        Toggle("Create a dated batch inside this subfolder", isOn: datedArchive)
                            .toggleStyle(.checkbox)
                    }
                    if draft.rule.datedArchive == true {
                        Text("Use the local transfer date (YYYY-MM-DD) for each batch. Keep original filenames. Configure archive cleanup from Folder options.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        RenameEditor(pattern: $draft.rule.renamePattern, prefix: $draft.rule.prefix,
                                     fields: Array(Set(draft.rule.templateFields)).sorted())
                    }
                } else if draft.effect == .rename {
                    Divider()
                    if let kind = draft.rule.captureKind {
                        CaptureRenameExample(kind: kind)
                    } else {
                        RenameEditor(pattern: $draft.rule.renamePattern, prefix: $draft.rule.prefix,
                                     fields: Array(Set(draft.rule.templateFields)).sorted(), inPlace: true)
                    }
                }
            }.padding(4).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(height: 402).textFieldStyle(.roundedBorder)
            .onAppear { nameFocused = true }
    }

    private var datedArchive: Binding<Bool> {
        Binding(get: { draft.rule.datedArchive == true }, set: { draft.rule.datedArchive = $0 ? true : nil })
    }

    private var retentionHelp: String {
        if draft.limit && draft.effect != .rename {
            return "The newest files by modification date stay put. Age applies to the rest."
        }
        if draft.rows.contains(where: \.isTimed) {
            return "Each age uses its selected date. Watches check dates every minute. Files with missing date evidence stay in place for review."
        }
        switch draft.conditions.ageBasis ?? .modified {
        case .modified:
            return "Age uses the last edit, even for files added today. While watching, dates are checked every minute."
        case .arrival:
            return "Age uses arrival in this folder. A newly added file can have an older modification date."
        case .capture:
            return "Age uses confirmed original capture time. Files with an unknown capture time stay in place for review."
        case .archiveTransfer:
            return "Set archive transfer retention from Folder options."
        }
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
            Text("Rename in place").tag(RuleDraft.Effect.rename)
            Text("Sequence").tag(RuleDraft.Effect.sequence)
        }.pickerStyle(.menu)
        if effect == .trash {
            Label("Moves matches to macOS Trash. Undo works only while the file remains there. Upkima never empties Trash.", systemImage: "trash")
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        } else if effect == .protect {
            Label(isNew ? "This rule goes first. Matching files stay in place and skip all later rules."
                : "Matching files stay in place and skip later rules. Move this rule above any cleanup rules.",
                systemImage: "shield").font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if effect == .rename {
            Label("Keep the extension. Existing names and case-only changes are skipped. Native captures use their original time.", systemImage: "pencil")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct DateFolderEditor: View {
    @Binding var folders: DateFolders?

    var body: some View {
        Toggle("Sort into date folders", isOn: Binding(get: { folders != nil }, set: {
            folders = $0 ? DateFolders() : nil
        })).toggleStyle(.checkbox)
        if let value = Binding($folders) {
            HStack {
                Picker("Date", selection: value.source) {
                    ForEach(DateFolders.Source.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("Folders", selection: value.layout) {
                    ForEach(DateFolders.Layout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
            Text("Uses local dates. Missing dates stay in Preview for review. Archive retention does not apply.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MoveDestination: View {
    let choose: () throws -> Destination?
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
        do {
            guard let target = try choose() else { return }
            setDestination(target)
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    private func setDestination(_ target: Destination?) {
        rule.externalDestination = target
        rule.needsDestination = nil
        rule.destination = ""
        if target != nil { rule.datedArchive = nil }
    }
}

private struct CaptureRenameExample: View {
    let kind: Rule.CaptureKind?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Filename").fontWeight(.semibold)
            if let kind {
                Text(kind == .screenshot ? "2026-12-31_134257_screenshot.png" : "2026-12-31_134257_screen-recording.mov")
                    .font(.system(.caption, design: .monospaced))
            }
            Text("Existing canonical names stay put. The original extension is kept, and same-second captures receive a numbered suffix when needed.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
