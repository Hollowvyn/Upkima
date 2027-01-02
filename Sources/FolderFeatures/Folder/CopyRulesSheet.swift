import RuleCore
import SwiftUI

package struct CopyRulesSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let source: WatchedFolder
    private let destinations: [WatchedFolder]
    private let copy: (Set<UUID>, WatchedFolder) throws -> Void
    @State private var selected: Set<UUID>
    @State private var destination: UUID?
    @State private var error: String?

    package init(source: WatchedFolder, initial: UUID?, destinations: [WatchedFolder],
                 copy: @escaping (Set<UUID>, WatchedFolder) throws -> Void) {
        self.source = source
        self.destinations = destinations
        self.copy = copy
        _selected = State(initialValue: initial.map { [$0] } ?? Set(source.rules.map(\.id)))
        _destination = State(initialValue: destinations.first?.id)
    }

    package var body: some View {
        let target = destinations.first { $0.id == destination }
        VStack(alignment: .leading, spacing: 16) {
            Text("Copy rules from \(source.title)").font(.title2.bold()).lineLimit(1)
            Picker("To folder", selection: $destination) {
                ForEach(destinations) { folder in
                    Text(folder.title).tag(Optional(folder.id))
                }
            }
            if let target {
                Text((target.path as NSString).abbreviatingWithTildeInPath)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(target.path)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(source.rules) { rule in
                        Toggle(isOn: binding(for: rule.id)) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(rule.name).fontWeight(.medium)
                                Text(rule.filterSummary + " → " + rule.outputSummary)
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        }.toggleStyle(.checkbox)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 165)
            Text("Copies start disabled, in the order shown. Choose external destinations again before enabling them.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(selected.count == 1 ? "Copy 1 Rule" : "Copy \(selected.count) Rules") {
                    guard let target else { return }
                    do { try copy(selected, target) }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(selected.isEmpty || target == nil)
            }
        }.padding(24).frame(width: 480)
    }

    private func binding(for id: UUID) -> Binding<Bool> {
        Binding(get: { selected.contains(id) }, set: { included in
            if included { selected.insert(id) } else { selected.remove(id) }
        })
    }
}
