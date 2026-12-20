import SwiftUI
import RuleCore

struct RenameEditor: View {
    @Binding var pattern: String?
    @Binding var prefix: String
    @State private var lastPattern = "{date_modified}-{name}"

    private var useTemplate: Binding<Bool> {
        Binding(get: { pattern != nil }, set: { enabled in
            if enabled {
                pattern = lastPattern
            } else {
                if let pattern { lastPattern = pattern }
                pattern = nil
            }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Text("Filename")
                Picker("Filename style", selection: useTemplate) {
                    Text("Prefix").tag(false)
                    Text("Template").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 158)
                Spacer()
                if pattern != nil { tokens }
            }
            if let pattern {
                TextField("Filename template", text: Binding(get: { self.pattern ?? "" }, set: { self.pattern = $0 }))
                    .textFieldStyle(.roundedBorder).accessibilityIdentifier("rename-template")
                example(pattern)
                    .font(.caption).lineLimit(2).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                TextField("Optional prefix, e.g. paid-", text: $prefix).textFieldStyle(.roundedBorder)
            }
        }.frame(maxWidth: 450, alignment: .leading)
    }

    private var tokens: some View {
        Menu("Insert token") {
            ForEach(RenamePatternTokens.groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.tokens, id: \.placeholder) { token in
                        Button(token.label) {
                            pattern = RenamePatternTokens.inserting(token.placeholder, into: pattern ?? "")
                        }
                    }
                }
            }
        }.fixedSize()
    }

    private func example(_ pattern: String) -> Text {
        do {
            let result = try RenameTemplate.render(pattern, filename: "Invoice.pdf", modified: Date())
            return Text("Invoice.pdf → \(result)  ·  Original extension kept").foregroundColor(.secondary)
        } catch {
            return Text(error.localizedDescription).foregroundColor(.orange)
        }
    }
}
