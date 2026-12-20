import RuleCore
import SwiftUI

/// Every entry opens an editable draft. Choosing a template has no side effects.
struct TemplateMenu: View {
    let model: Workspace

    var body: some View {
        Menu {
            Section("Clean up") {
                ForEach([RuleTemplate.cleanup, .keepNewest, .downloads, .screenshots], id: \.rawValue) {
                    choice($0)
                }
            }
            Section("Organize and protect") {
                choice(.invoices)
                choice(.protect)
            }
        } label: {
            Label("Templates", systemImage: "square.grid.2x2")
        }.fixedSize().help("Start with an editable rule")
    }

    private func choice(_ starter: RuleTemplate) -> some View {
        Button { model.startTemplate(starter) } label: {
            Label(starter.title, systemImage: starter.symbol)
        }.help(starter.detail)
    }
}

struct RuleStarters: View {
    let model: Workspace

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Start with a rule").font(.title3.bold())
                    Spacer()
                    Button("Import…") { model.importRules() }
                    Button { model.newRule() } label: { Label("New Rule", systemImage: "plus") }
                        .buttonStyle(ActionStyle())
                }
                Text("Pick a template to edit and preview it. You choose when this folder runs.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
                    ForEach([RuleTemplate.cleanup, .keepNewest, .downloads, .screenshots, .protect, .invoices],
                            id: \.rawValue) { item in
                        Button { model.startTemplate(item) } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: item.symbol).font(.title3)
                                    .frame(width: 30, height: 30).foregroundStyle(Color.pine)
                                    .background(Color.pine.opacity(0.11), in: .rect(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(item.title).fontWeight(.semibold)
                                    Text(item.detail).font(.callout).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }.padding(12)
                                .frame(maxWidth: .infinity, minHeight: 89, alignment: .topLeading)
                                .background(Color.primary.opacity(0.024), in: .rect(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.hairline))
                                .contentShape(.rect)
                        }.buttonStyle(.plain)
                    }
                }
            }.padding(.vertical, 20).padding(.horizontal, 2)
        }
    }
}

extension Workspace {
    func startTemplate(_ template: RuleTemplate) {
        guard !busy, let folder else { return }
        settings = false
        sheet = .editor(template.draft(existing: folder.rules))
    }
}
