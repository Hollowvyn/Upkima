import SharedUI
import RuleCore
import SwiftUI

enum StartMode { case manual, arrivals, all }

@MainActor @Observable
final class RuleEditorViewModel {
    enum Action {
        case edit(RuleDraft)
        case selectStart(StartMode)
        case report(String?)
        case save
    }

    private(set) var draft: RuleDraft
    private(set) var start: StartMode
    private(set) var problem: String?
    private(set) var saved = false
    private let watching: Bool
    private let commit: (Rule, Bool?) throws -> Void

    init(original: Rule?, folder: WatchedFolder, watching: Bool, commit: @escaping (Rule, Bool?) throws -> Void) {
        let initial = RuleDraft(original, in: folder)
        draft = initial
        start = original == nil && folder.rules.isEmpty && !initial.usesLifecycleOptions ? .arrivals : .manual
        self.watching = watching
        self.commit = commit
    }

    var willStart: Bool { draft.canWatch && !watching && start != .manual }

    func send(_ action: Action) {
        guard !saved else { return }
        switch action {
        case .edit(let changed):
            if changed.usesLifecycleOptions && !draft.usesLifecycleOptions { start = .manual }
            draft = changed
        case .selectStart(let mode): start = mode
        case .report(let message): problem = message
        case .save:
            do {
                if let match = draft.rule.documentMatch, draft.rule.enabled,
                   match.approval == nil || match.approval != draft.localSelection {
                    problem = "Approve local text access for this folder or remove the text condition."
                    return
                }
                if let match = draft.rule.documentMatch, draft.rule.enabled, match.fields != nil && match.allowNames != true {
                    problem = "Approve the invoice details visible in Finder and Activity or remove the fields."
                    return
                }
                try commit(draft.parsedRule, willStart ? start == .all : nil)
                problem = nil
                saved = true
            } catch { problem = error.localizedDescription }
        }
    }
}

package struct RuleEditor: View {
    @Environment(\.dismiss) private var dismiss
    private let model: FolderScreen
    @State private var editor: RuleEditorViewModel
    @State private var showSample = true

    package init(model: FolderScreen, original: Rule?) {
        self.model = model
        _editor = State(initialValue: RuleEditorViewModel(original: original, folder: model.folder,
                                                         watching: model.watching, commit: model.save))
    }

    package var body: some View {
        let folder = model.folder
        let draft = editor.draft
        let editing = Binding(get: { editor.draft }, set: { editor.send(.edit($0)) })
        let problem = Binding(get: { editor.problem }, set: { editor.send(.report($0)) })
        let start = Binding(get: { editor.start }, set: { editor.send(.selectStart($0)) })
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
                Toggle("Enabled", isOn: editing.rule.enabled).toggleStyle(.switch).controlSize(.small)
            }
            HStack(spacing: 16) {
                RuleFields(choose: model.chooseDestination, folderTitle: folder.title, draft: editing, problem: problem)
                    .frame(width: 476).onSubmit(save)
                if showSample {
                    if draft.hasInput || draft.rule.conditions != nil {
                        RuleSampleView(sample: model.sample, folder: folder, draft: draft).frame(width: 260, height: 402)
                    } else {
                        SampleHint()
                    }
                }
            }
            Divider()
            if draft.canWatch {
                AfterSaving(running: model.watching, includesExisting: folder.includeExisting == true,
                            cleanup: draft.effect == .trash || draft.hasRetention, start: start)
            }
            if model.watching && (folder.archiveRetentionDays != nil
                || folder.rules.contains(where: { $0.enabled && $0.trash == true })) {
                Text("Cancel resumes the saved rules, including automatic moves to Trash.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let problem = editor.problem { Banner(notice: Notice(text: problem, error: true)) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(editor.willStart ? "Save & Start" : "Save Rule", action: save).keyboardShortcut(.defaultAction)
            }
        }.frame(width: showSample ? 752 : 476).padding(22).background(Color.rail)
    }

    private func save() {
        editor.send(.save)
        if editor.saved { dismiss() }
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
