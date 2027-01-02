import RuleCore
import SharedUI
import SwiftUI

struct ExplainButton: View {
    let name: String
    let first: Bool
    let trace: () -> [PreviewDecisions.Step]
    @State private var showing = false

    var body: some View {
        Button("Why?") { showing = true }
            .buttonStyle(.borderless)
            .accessibilityLabel("Explain \(name)")
            .help(first ? "Explain this result (⌘I)" : "Explain this result")
            .keyboardShortcut(first ? KeyboardShortcut("i") : nil)
            .sheet(isPresented: $showing) {
                DecisionSheet(name: name, steps: trace())
            }
    }
}

private struct DecisionSheet: View {
    let name: String
    let steps: [PreviewDecisions.Step]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(name).font(.title2.bold()).lineLimit(2).truncationMode(.middle)
            Text("Rule decisions at the last preview").foregroundStyle(.secondary)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(steps.indices, id: \.self) { index in
                        let step = steps[index]
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(step.title).fontWeight(step.depth == 0 ? .semibold : .regular)
                                .foregroundStyle(step.result == .skipped ? Color.secondary : .primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Text(step.result.rawValue).font(.callout.weight(.medium))
                                .foregroundStyle(color(step.result)).fixedSize()
                        }
                        .padding(.leading, CGFloat(step.depth) * 14)
                        .padding(.top, step.depth == 0 && index > 0 ? 10 : 0)
                        .accessibilityElement(children: .combine)
                    }
                }.padding(.trailing, 8)
            }.frame(height: 310)
            Divider()
            HStack {
                Text("Refresh Preview to check for changes.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 520)
    }

    private func color(_ result: PreviewDecisions.Step.Result) -> Color {
        switch result {
        case .passed, .winner, .protected: .pine
        case .failed: .primary
        case .skipped: .secondary
        case .blocked, .unavailable: .orange
        }
    }
}
