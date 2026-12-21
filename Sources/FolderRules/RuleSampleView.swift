import RuleCore
import SwiftUI

struct RuleSampleView: View {
    let folder: WatchedFolder
    let rule: Rule

    private enum Phase {
        case reading
        case ready(DraftPreview)
        case problem(String)
    }

    private struct Input: Equatable {
        let folder: WatchedFolder
        let rule: Rule
    }

    @State private var phase = Phase.reading

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Live preview").font(.headline)
                Spacer()
                if case .reading = phase { ProgressView().controlSize(.small) }
            }
            Divider()
            switch phase {
            case .reading:
                Text("Checking files…").foregroundStyle(.secondary)
            case .problem(let message):
                Label(message, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .ready(let sample):
                results(sample)
            }
            Spacer(minLength: 0)
            if !rule.enabled {
                Text("Preview assumes this rule is enabled.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color.canvas, in: .rect(cornerRadius: 10))
        .task(id: Input(folder: folder, rule: rule)) {
            phase = .reading
            do {
                try await Task.sleep(for: .milliseconds(220))
                let sample = try await DraftPreview.load(folder: folder, rule: rule)
                if !Task.isCancelled { phase = .ready(sample) }
            } catch {
                if !Task.isCancelled { phase = .problem(error.localizedDescription) }
            }
        }
    }

    @ViewBuilder private func results(_ sample: DraftPreview) -> some View {
        if sample.checked == 0 {
            Text("This folder is empty.").foregroundStyle(.secondary)
        } else {
            let count = sample.total
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(count.formatted()).font(.title2.bold()).foregroundStyle(Color.pine)
                Text(rule.ignore == true ? "protected" : (count == 1 ? "match" : "matches"))
                Spacer()
                Text("\(sample.checked) checked").font(.caption).foregroundStyle(.secondary)
            }
            if sample.protectedCount > 0 {
                Label("Keeping the newest \(sample.protectedCount)", systemImage: "shield")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !sample.matches.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(sample.matches) { match in
                            row(match)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if !sample.isComplete || count > sample.matches.count {
                Text("Use ⌘R after saving to review the full folder.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ match: DraftPreview.Match) -> some View {
        let detail = match.blockedReason ?? match.destination
        let symbol = rule.ignore == true ? "shield" : "arrow.turn.down.right"
        return VStack(alignment: .leading, spacing: 3) {
            Text(match.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            Label(detail, systemImage: match.blockedReason == nil ? symbol : "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(match.blockedReason == nil ? Color.secondary : Color.orange)
                .lineLimit(match.blockedReason == nil ? 1 : 3)
                .truncationMode(.middle)
        }
        .help(match.name + "\n" + detail)
    }
}
