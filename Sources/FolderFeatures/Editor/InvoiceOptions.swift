import RuleCore
import SwiftUI

struct InvoiceOptions: View {
    @Binding var rule: Rule

    private func use(_ field: InvoiceField) -> Binding<Bool> {
        Binding(get: { rule.documentMatch?.fields?.contains(field) == true }, set: { enabled in
            var fields = rule.documentMatch?.fields ?? []
            fields.removeAll { $0 == field }
            if enabled { fields.append(field) }
            rule.documentMatch?.fields = fields.isEmpty ? nil : fields
            rule.documentMatch?.allowNames = nil
        })
    }

    var body: some View {
        HStack {
            Text("Invoice fields")
            ForEach(InvoiceField.allCases, id: \.self) { field in
                Toggle("{\(field.rawValue)}", isOn: use(field)).toggleStyle(.checkbox)
            }
        }
        if let fields = rule.documentMatch?.fields {
            Text(fields.map { "\($0.label) · \($0.example)" }.joined(separator: "    "))
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Allow these details in filenames visible in Finder and Activity", isOn: Binding(
                get: { rule.documentMatch?.allowNames == true },
                set: { rule.documentMatch?.allowNames = $0 ? true : nil }
            )).toggleStyle(.checkbox)
            Text(example).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var example: String {
        let fields = rule.fieldExamples
        let file = "April.txt"
        do {
            let name = try Engine.renderedName(for: rule, filename: file, modified: Date(), fields: fields)
            let folder = try rule.destination.isEmpty || rule.externalDestination != nil
                ? "" : RenameTemplate.subfolder(rule.destination, fields: fields) + "/"
            return "Example · \(file) → \(folder)\(name)"
        } catch { return "Use approved fields in the subfolder or filename template below." }
    }
}
