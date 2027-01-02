import RuleCore
import SwiftUI

struct ConditionRows: View {
    @Binding var rows: [RuleCondition]
    @FocusState private var editing: UUID?

    var body: some View {
        ForEach($rows) { $row in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.field.rawValue).frame(width: 70, alignment: .leading)
                switch row.field {
                case .filename:
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            choice("Filename comparison", $row.options.nameOperator)
                            TextField("Text", text: $row.text).focused($editing, equals: row.id)
                        }
                        HStack {
                            Toggle("Match case", isOn: $row.options.matchCase)
                            Toggle("Ignore extension", isOn: $row.options.ignoreExtension)
                        }.toggleStyle(.checkbox)
                    }
                case .extensions:
                    TextField("pdf, jpg, png", text: $row.text).focused($editing, equals: row.id)
                case .kind:
                    choice("File kind", $row.options.kind, excluding: .any)
                case .size:
                    choice("Size comparison", $row.options.sizeOperator, excluding: .any)
                    TextField("Amount", text: $row.options.amount).focused($editing, equals: row.id)
                    choice("Size unit", $row.options.unit)
                case .age:
                    Picker("Measure from", selection: $row.options.ageBasis) {
                        Text("Modified").tag(nil as Conditions.AgeBasis?)
                        Text("Arrival").tag(Optional(Conditions.AgeBasis.arrival))
                        Text("Captured").tag(Optional(Conditions.AgeBasis.capture))
                    }.labelsHidden().fixedSize()
                    choice("Age comparison", $row.options.age, excluding: .any)
                    TextField("Days", text: $row.options.days).focused($editing, equals: row.id)
                    Text("days")
                }
                Spacer(minLength: 0)
                let id = row.id
                Button { rows.removeAll { $0.id == id } } label: {
                    Image(systemName: "minus.circle")
                }.buttonStyle(.borderless).accessibilityLabel("Remove \(row.field.rawValue) condition")
            }.controlSize(.small)
        }
        HStack(spacing: 10) {
            Button { add(.filename) } label: {
                Label("Add filename", systemImage: "plus")
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .help("Add a filename condition (⇧⌘N)")
            Menu("Add condition") {
                ForEach(RuleCondition.Field.allCases, id: \.self) { field in
                    Button(field.rawValue) { add(field) }
                }
            }.fixedSize()
        }.controlSize(.small).disabled(rows.count >= 32)
    }

    private func add(_ field: RuleCondition.Field) {
        let row = RuleCondition(field)
        rows.append(row)
        editing = row.id
    }

    private func choice<T: CaseIterable & RawRepresentable & Hashable>(
        _ label: String, _ value: Binding<T>, excluding omitted: T? = nil
    ) -> some View where T.RawValue == String {
        Picker(label, selection: value) {
            ForEach(Array(T.allCases).filter { $0 != omitted }, id: \.self) { item in
                Text(item.rawValue).tag(item)
            }
        }.labelsHidden().fixedSize().accessibilityLabel(label)
    }
}
