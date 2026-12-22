import SharedUI
import SwiftUI

struct FileList<Item: Identifiable, Row: View>: View {
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 0) {
                        row(item)
                        Divider()
                    }
                }
            }
        }
    }
}

struct FileLine: View {
    let source: String
    let rule: String
    let target: String
    let error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(source).fontWeight(.medium).truncationMode(.middle).help(source)
                Spacer()
                Text(rule).font(.callout).foregroundStyle(.secondary).help(rule)
            }.lineLimit(1)
            Label(target, systemImage: "arrow.turn.down.right").foregroundStyle(Color.pine)
                .lineLimit(1).truncationMode(.middle).help(target)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
