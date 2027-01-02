import RuleApplication
import RuleCore
import SwiftUI

extension AppSession {
    func editGroup(_ group: FolderGroup? = nil) {
        guard !busy, !hasPresentation else { return }
        if let group, !config.sidebarGroups.contains(group) { return }
        sheet = .group(group)
    }

    func saveGroup(_ draft: FolderGroup, presentation: UUID) throws {
        guard !busy, let rules, presentedSheet?.id == presentation, case .group(let original) = sheet,
              original?.id == nil || original?.id == draft.id,
              config.sidebarGroups.first(where: { $0.id == draft.id }) == original else {
            throw StorageError("The group changed. Reopen it to review your edits.")
        }
        var next = config
        try next.setGroup(draft)
        try rules.commit(next, replacing: config)
        config = next
        sheet = nil
    }

    enum GroupAction { case toggle, up, down, ungroup }

    func changeGroup(_ group: FolderGroup, _ action: GroupAction) {
        guard !busy, !hasPresentation, let index = config.sidebarGroups.firstIndex(of: group) else { return }
        var next = config
        switch action {
        case .toggle: next.sidebarGroups[index].collapsed.toggle()
        case .up, .down:
            let target = index + (action == .up ? -1 : 1)
            guard next.sidebarGroups.indices.contains(target) else { return }
            next.sidebarGroups.swapAt(index, target)
        case .ungroup: next.sidebarGroups.remove(at: index)
        }
        save(next)
    }
}

struct GroupEditor: View {
    let config: Configuration
    let original: FolderGroup?
    let save: (FolderGroup) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: FolderGroup
    @State private var error: String?
    @FocusState private var nameFocused: Bool

    init(config: Configuration, original: FolderGroup?, selection: UUID?, save: @escaping (FolderGroup) throws -> Void) {
        self.config = config
        self.original = original
        self.save = save
        var initial = original ?? FolderGroup()
        if original == nil, let selection, !config.sidebarGroups.contains(where: { $0.members.contains(selection) }) {
            initial.members.insert(selection)
        }
        _draft = State(initialValue: initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(original == nil ? "New folder group" : "Edit folder group").font(.title2.bold())
            TextField("Group name", text: $draft.name).textFieldStyle(.roundedBorder)
                .focused($nameFocused).onAppear { nameFocused = true }
                .onSubmit(submit)
            Text("Select folders to include. Each folder belongs to one group.")
                .foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(config.folders) { folder in
                        let other = config.sidebarGroups.first { $0.id != draft.id && $0.members.contains(folder.id) }
                        Toggle(isOn: membership(folder.id)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder.title).fontWeight(.medium)
                                if let other { Text("From \(other.name)").foregroundStyle(.secondary) }
                                Text((folder.path as NSString).abbreviatingWithTildeInPath)
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }.toggleStyle(.checkbox).help(folder.path)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 185)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(original == nil ? "Create Group" : "Save", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width: 480)
    }

    private func submit() {
        guard !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do { try save(draft) }
        catch { self.error = error.localizedDescription }
    }

    private func membership(_ id: UUID) -> Binding<Bool> {
        Binding(get: { draft.members.contains(id) }, set: { included in
            if included { draft.members.insert(id) } else { draft.members.remove(id) }
        })
    }
}
