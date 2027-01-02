import RuleCore
import SwiftUI

struct DocumentOptions: View {
    @Binding var draft: RuleDraft

    var body: some View {
        Toggle("Match local text", isOn: Binding(get: { draft.rule.documentMatch != nil }, set: {
            draft.rule.documentMatch = $0 ? DocumentMatch() : nil
        })).toggleStyle(.checkbox)
        if let value = Binding($draft.rule.documentMatch) {
            HStack {
                Picker("Text", selection: value.negative) {
                    Text("Contains").tag(false)
                    Text("Does not contain").tag(true)
                }.frame(width: 192)
                TextField("Search phrase", text: value.term)
            }
            Text("While watching, Preview and rules read matching UTF-8 TXT, MD, CSV and TSV files up to 256 KiB in full. The body stays in memory. Pausing stops reads.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Allow text access for this rule in this folder", isOn: Binding(
                get: { draft.localSelection != nil && draft.rule.documentMatch?.approval == draft.localSelection },
                set: { draft.rule.documentMatch?.approval = $0 ? draft.localSelection : nil }
            )).toggleStyle(.checkbox).disabled(draft.localSelection == nil)
            if draft.effect == .move || draft.effect == .rename {
                InvoiceOptions(rule: $draft.rule)
            }
        }
    }
}
