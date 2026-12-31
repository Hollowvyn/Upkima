import SharedUI
import RuleCore
import SwiftUI

struct RuleSampleView: View {
    private enum Phase {
        case reading
        case ready(DraftPreview)
        case problem(String)
    }

    private struct Input: Equatable {
        let folder: WatchedFolder
        let draft: RuleDraft
    }

    let sample: @Sendable (WatchedFolder, Rule) async throws -> DraftPreview
    let folder: WatchedFolder
    let draft: RuleDraft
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
                SampleResults(sample: sample, protecting: draft.effect == .protect)
            }
            Spacer(minLength: 0)
            if !draft.rule.enabled {
                Text("Preview assumes this rule is enabled.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color.canvas, in: .rect(cornerRadius: 10))
        .task(id: Input(folder: folder, draft: draft)) { await load() }
    }

    private func load() async {
        phase = .reading
        do {
            try await Task.sleep(for: .milliseconds(220))
            let sample = try await sample(folder, draft.parsedRule)
            if !Task.isCancelled { phase = .ready(sample) }
        } catch {
            if !Task.isCancelled { phase = .problem(error.localizedDescription) }
        }
    }
}

struct SampleHint: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.text.magnifyingglass").font(.largeTitle)
            Text("Live preview").font(.headline).foregroundStyle(.primary)
            Text("Add a condition and a destination to see which files would move.")
                .multilineTextAlignment(.center)
        }.foregroundStyle(.secondary).padding(22)
            .frame(width: 260, height: 402)
            .background(Color.canvas, in: .rect(cornerRadius: 10))
    }
}

private struct SampleResults: View {
    let sample: DraftPreview
    let protecting: Bool

    var body: some View {
        if let reason = sample.protectionReason {
            Label(reason, systemImage: "shield")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if sample.checked == 0 {
            if sample.protectionReason == nil {
                Text("This folder is empty.").foregroundStyle(.secondary)
            }
        } else {
            let count = sample.total
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(count.formatted()).font(.title2.bold()).foregroundStyle(Color.pine)
                Text(protecting ? "protected" : (count == 1 ? "match" : "matches"))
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
                            SampleRow(match: match, protecting: protecting)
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
}

private struct SampleRow: View {
    let match: DraftPreview.Match
    let protecting: Bool

    var body: some View {
        let detail = match.blockedReason ?? match.destination
        let symbol = protecting ? "shield" : "arrow.turn.down.right"
        VStack(alignment: .leading, spacing: 3) {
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
