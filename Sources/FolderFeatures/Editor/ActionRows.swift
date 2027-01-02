import RuleCore
import SwiftUI

struct ActionRows: View {
    @Binding var actions: [RuleAction]

    var body: some View {
        ForEach(actions.indices, id: \.self) { index in
            HStack(spacing: 6) {
                Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary)
                Picker("Action \(index + 1)", selection: $actions[index].kind) {
                    ForEach(RuleAction.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
                }.labelsHidden().frame(width: 116)
                TextField(actions[index].kind == .rename ? "Prefix" : "Subfolder", text: $actions[index].value)
                Button("Move up", systemImage: "chevron.up") { actions.swapAt(index, index - 1) }
                    .disabled(index == 0)
                Button("Move down", systemImage: "chevron.down") { actions.swapAt(index, index + 1) }
                    .disabled(index + 1 >= actions.count)
                Button("Remove action", systemImage: "minus.circle") { actions.remove(at: index) }
                    .disabled(actions.count <= 2)
            }.labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        HStack {
            Button("Add action", systemImage: "plus") { actions.append(RuleAction(.move, "")) }
                .disabled(actions.count >= 5)
            Text("Each step uses the previous output. A conflict stops the sequence.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if actions.contains(where: { $0.kind == .copy }) {
            Text("Copy requires a volume that supports cloning. Undo moves the unchanged copy to macOS Trash.")
                .font(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }
}
