import SharedUI
import RuleCore
import SwiftUI

struct RenameEditor: View {
    @Binding var pattern: String?
    @Binding var prefix: String
    @State private var lastPattern = "{date_modified}-{name}"

    private var title: String {
        if pattern != nil { return "Rename · Template" }
        return prefix.isEmpty ? "Rename files (optional)" : "Rename · Prefix “\(prefix)”"
    }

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
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 10) {
                    Text("Filename")
                    Picker("Filename style", selection: useTemplate) {
                        Text("Prefix").tag(false)
                        Text("Template").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 158)
                    Spacer()
                    if let pattern = Binding($pattern) { TokenMenu(pattern: pattern) }
                }
                if let pattern = Binding($pattern) {
                    TextField("Filename template", text: pattern)
                        .textFieldStyle(.roundedBorder).accessibilityIdentifier("rename-template")
                    RenameExample(pattern: pattern.wrappedValue)
                        .font(.caption).lineLimit(2).truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    TextField("Optional prefix, e.g. paid-", text: $prefix).textFieldStyle(.roundedBorder)
                }
            }.frame(maxWidth: 450, alignment: .leading)
        } label: {
            Text(title).lineLimit(1)
        }
    }
}

private struct TokenMenu: View {
    @Binding var pattern: String

    var body: some View {
        Menu("Insert token") {
            ForEach(RenamePatternTokens.groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.tokens, id: \.placeholder) { token in
                        Button(token.label) {
                            pattern = RenamePatternTokens.inserting(token.placeholder, into: pattern)
                        }
                    }
                }
            }
        }.fixedSize()
    }
}

private struct RenameExample: View {
    let pattern: String

    var body: Text {
        do {
            let result = try RenameTemplate.render(pattern, filename: "Invoice.pdf", modified: Date())
            return Text("Invoice.pdf → \(result)  ·  Original extension kept").foregroundColor(.secondary)
        } catch {
            return Text(error.localizedDescription).foregroundColor(.orange)
        }
    }
}
