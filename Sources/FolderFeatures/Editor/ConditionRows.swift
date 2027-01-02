import RuleCore
import SwiftUI

struct ConditionRows: View {
    @Binding var rows: [RuleCondition]
    var depth = 0
    var available: Int?

    private var remaining: Int {
        available ?? (RuleCondition.maximumCount - rows.reduce(0) { $0 + $1.rowCount })
    }
    @FocusState private var editing: UUID?

    var body: some View {
        ForEach($rows) { $row in
            if row.field == .group {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Picker("Match", selection: $row.match) {
                            ForEach(RuleCondition.Match.allCases, id: \.self) { mode in
                                Text(mode.rawValue).tag(Optional(mode))
                            }
                        }.pickerStyle(.segmented).frame(width: 205)
                        Text("of these").foregroundStyle(.secondary)
                        Spacer()
                        remove(row)
                    }
                    ConditionRows(rows: children($row), depth: depth + 1, available: remaining)
                }
                .controlSize(.small).padding(7)
                .background(.secondary.opacity(0.07), in: .rect(cornerRadius: 8))
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.field.rawValue)
                        Toggle("Not", isOn: negation($row)).toggleStyle(.checkbox)
                            .help("Invert a known comparison. Missing information stays unknown.")
                    }.frame(width: 61, alignment: .leading)
                    switch row.field {
                    case .group: EmptyView()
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
                    case .date:
                        if let date = Binding($row.date) { DateComparisonEditor(date: date) }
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
                    remove(row)
                }.controlSize(.small)
            }
        }
        HStack(spacing: 8) {
            if depth == 0 {
                Button { add(.filename) } label: {
                    Label("Add filename", systemImage: "plus")
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .help("Add a filename condition (⇧⌘N)")
            }
            Menu("Add condition") {
                ForEach(RuleCondition.Field.allCases, id: \.self) { field in
                    Button(field.rawValue) { add(field) }
                        .disabled(field == .group && (depth >= RuleCondition.maximumDepth || remaining < 2))
                }
            }.fixedSize()
            if depth == 0, rows.count > 1 {
                Button("Group as Any") {
                    var group = RuleCondition(.group)
                    group.match = .any
                    group.children = rows
                    rows = [group]
                }
                .disabled(rows.contains { $0.levels >= RuleCondition.maximumDepth })
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .help("Match any of these extra rows (⇧⌘G). The original fields still apply.")
            }
        }.controlSize(.small).disabled(remaining <= 0)
        if depth == 0, rows.contains(where: { $0.field == .group || $0.negated == true }) {
            Text("Also require " + rows.map(\.summary).joined(separator: " and "))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func remove(_ row: RuleCondition) -> some View {
        Button { rows.removeAll { $0.id == row.id } } label: {
            Image(systemName: "minus.circle")
        }.buttonStyle(.borderless).accessibilityLabel("Remove \(row.field.rawValue) condition")
    }

    private func children(_ row: Binding<RuleCondition>) -> Binding<[RuleCondition]> {
        Binding(get: { row.wrappedValue.children ?? [] }, set: { row.wrappedValue.children = $0 })
    }

    private func negation(_ row: Binding<RuleCondition>) -> Binding<Bool> {
        Binding(get: { row.wrappedValue.negated == true }, set: { row.wrappedValue.negated = $0 ? true : nil })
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

private extension RuleCondition {
    var rowCount: Int { 1 + (children?.reduce(0) { $0 + $1.rowCount } ?? 0) }
    var levels: Int { field == .group ? 1 + (children?.map(\.levels).max() ?? 0) : 0 }
}

private struct DateComparisonEditor: View {
    @Binding var date: DateCondition

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Date source", selection: Binding(get: { date.source }, set: { source in
                date.source = source
                if !date.comparisons.contains(date.comparison) {
                    date.comparison = .on
                    date.value = ""
                }
            })) {
                ForEach(DateCondition.Source.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().fixedSize()
            HStack {
                Picker("Date comparison", selection: $date.comparison) {
                    ForEach(date.comparisons, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().fixedSize()
                TextField(date.comparison.prompt, text: $date.value)
                    .accessibilityLabel("Date value \(date.comparison.prompt)")
            }
            if date.source == .opened {
                Text("Files without a last-opened date stay in place when this check is required.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
