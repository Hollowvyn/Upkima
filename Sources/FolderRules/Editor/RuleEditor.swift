import RuleCore
import SwiftUI

private enum StartMode { case manual, arrivals, all }

struct RuleEditor: View {
    @Environment(\.dismiss) private var dismiss
    private let model: Workspace
    @State private var draft: RuleDraft
    @State private var start: StartMode
    @State private var showSample = true
    @State private var problem: String?
    @State private var saved = false

    private var running: Bool { model.selection.map(model.active.contains) ?? false }
    private var willStart: Bool { draft.canWatch && !running && start != .manual }

    init(model: Workspace, original: Rule?) {
        self.model = model
        let folder = model.folder
        _draft = State(initialValue: RuleDraft(original, in: folder))
        _start = State(initialValue: original == nil && folder?.rules.isEmpty == true ? .arrivals : .manual)
    }

    var body: some View {
        let folder = model.folder
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(draft.isNew ? "New rule" : "Edit rule").font(.title2.bold())
                if draft.isNew && !draft.hasInput && draft.rule.destination.isEmpty {
                    TemplateMenu(model: model)
                }
                Spacer()
                Button { showSample.toggle() } label: {
                    Label(showSample ? "Hide Preview" : "Show Preview", systemImage: "sidebar.right")
                }.buttonStyle(.borderless).help("Toggle the read-only sample")
                Divider().frame(height: 16)
                Toggle("Enabled", isOn: $draft.rule.enabled).toggleStyle(.switch).controlSize(.small)
            }
            HStack(spacing: 16) {
                RuleFields(folderTitle: folder?.title ?? "This folder", draft: $draft, problem: $problem)
                    .frame(width: 476).onSubmit(save)
                if showSample, let folder {
                    if draft.hasInput || draft.rule.conditions != nil {
                        RuleSampleView(folder: folder, draft: draft).frame(width: 260, height: 402)
                    } else {
                        SampleHint()
                    }
                }
            }
            Divider()
            if draft.canWatch {
                AfterSaving(running: running, includesExisting: folder?.includeExisting == true,
                            cleanup: draft.effect == .trash || draft.hasRetention, start: $start)
            }
            if let problem { Banner(notice: Notice(text: problem, error: true)) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(willStart ? "Save & Start" : "Save Rule", action: save).keyboardShortcut(.defaultAction)
            }
        }.frame(width: showSample ? 752 : 476).padding(22).background(Color.rail)
    }

    private func save() {
        guard !saved else { return }
        let activate = willStart
        let result = draft.parsedRule
        do {
            try Engine.validate(result)
            guard model.changeRules({ result.place(in: &$0) }) else {
                problem = model.notice?.text ?? "Couldn’t save the rule. Try again."
                return
            }
            saved = true
            dismiss()
            if activate { model.toggleWatch(includingExisting: start == .all) }
        } catch { problem = error.localizedDescription }
    }
}

private struct AfterSaving: View {
    let running: Bool
    let includesExisting: Bool
    let cleanup: Bool
    @Binding var start: StartMode

    private var detail: String? {
        switch start {
        case .manual: cleanup ? "For a self-cleaning folder, choose existing & new files above. Each folder runs independently." : nil
        case .all: "All enabled rules will run on existing and new files in this folder."
        case .arrivals: "All enabled rules will run on new arrivals, including files added while the app is closed. Existing files stay in place."
        }
    }

    var body: some View {
        if running {
            Text(includesExisting
                ? "Saving checks existing files again. New matches will also move automatically."
                : "New files only is on. To clean older files too, choose Auto-Move Existing & New Files after saving.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            Picker("After saving", selection: $start) {
                Text("Keep auto-move off").tag(StartMode.manual)
                Text("Auto-move new files only").tag(StartMode.arrivals)
                Text("Auto-move existing & new files").tag(StartMode.all)
            }
            if let detail {
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
