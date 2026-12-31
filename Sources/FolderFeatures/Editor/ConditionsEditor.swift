import RuleCore
import SwiftUI

struct ConditionsEditor: View {
    @Binding var filters: Conditions
    @State private var expanded = false

    private var advancedSummary: String {
        var advanced = filters
        advanced.age = .any
        advanced.ageBasis = nil
        let name = advanced.nameOperator == .contains ? "" : "Name \(advanced.nameOperator.rawValue)"
        return [name, advanced.summary].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 10) {
            Text("Age")
            choice("Age comparison", $filters.age, width: 142)
            if filters.age != .any {
                number("Days", $filters.days, prompt: "30")
                Text("days")
            }
        }
        if filters.age != .any {
            HStack(spacing: 10) {
                Text("Measure from")
                Picker("Age basis", selection: ageBasis) {
                    Text("Last modified").tag(Conditions.AgeBasis.modified)
                    Text("Arrival in this folder").tag(Conditions.AgeBasis.arrival)
                    Text("Original capture time").tag(Conditions.AgeBasis.capture)
                }.labelsHidden().frame(width: 220, alignment: .leading)
                    .accessibilityLabel("Age basis")
            }
        }
        DisclosureGroup(isExpanded: $expanded) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Filename")
                    choice("Name comparison", $filters.nameOperator)
                    HStack(spacing: 9) {
                        Toggle("Match case", isOn: $filters.matchCase)
                        Toggle("Ignore extension", isOn: $filters.ignoreExtension)
                    }.toggleStyle(.checkbox)
                }
                GridRow {
                    Text("Kind")
                    choice("File kind", $filters.kind)
                    Text("By extension").font(.caption).foregroundStyle(.secondary)
                }
                GridRow {
                    Text("Size")
                    choice("File size", $filters.sizeOperator)
                    if filters.sizeOperator != .any {
                        HStack(spacing: 6) {
                            number("File size amount", $filters.amount, prompt: "0")
                            choice("Size unit", $filters.unit, width: 69)
                        }
                    }
                }
            }
            .controlSize(.small)
            .padding(.top, 6)
        } label: {
            HStack {
                Text("More conditions").fixedSize()
                if !expanded {
                    Text(advancedSummary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    private var ageBasis: Binding<Conditions.AgeBasis> {
        Binding(get: { filters.ageBasis ?? .modified }, set: { basis in
            filters.ageBasis = basis == .modified ? nil : basis
        })
    }

    private func choice<T: RawRepresentable & CaseIterable & Hashable>(_ label: String,
                                                                       _ selection: Binding<T>,
                                                                       width: CGFloat = 128) -> some View
    where T.RawValue == String {
        Picker(label, selection: selection) {
            ForEach(Array(T.allCases), id: \.self) { item in Text(item.rawValue).tag(item) }
        }.labelsHidden().frame(width: width, alignment: .leading).accessibilityLabel(label)
    }

    private func number(_ label: String, _ binding: Binding<String>, prompt: String) -> some View {
        TextField(label, text: binding, prompt: Text(prompt))
            .textFieldStyle(.roundedBorder).frame(width: 88).labelsHidden()
    }
}
