// Forel - A native macOS file-automation app
// Copyright (C) 2026  Lab421
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

// Modified for Folder Rules, 2026-12-19. Adapted Forel's RuleMatchPreviewCard
// from RuleEditorView.swift for the compact, read-only rule editor pane.

import RuleCore
import SwiftUI

struct RuleDraftPreview: View {
    let folder: WatchedFolder
    let rule: Rule

    private struct Request: Equatable {
        let folder: WatchedFolder
        let rule: Rule
        let refresh: Int
    }

    @State private var refresh = 0
    @State private var result: Result<DraftPreview, Error>?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Live preview").fontWeight(.semibold)
                Spacer()
                Button {
                    refresh += 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Refresh preview")
                .help("Check this folder again")
            }
            if !rule.enabled {
                Label("Disabled. Showing what would match if enabled.", systemImage: "pause.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            switch result {
            case .none:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking files…").foregroundStyle(.secondary)
                }
                Spacer()
            case .failure(let error):
                Label("Can’t preview yet", systemImage: "exclamationmark.circle")
                    .fontWeight(.medium)
                ScrollView {
                    Text(error.localizedDescription)
                        .foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            case .success(let summary):
                content(summary)
            }
            Divider()
            Text("Preview only. No files are moved.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.canvas, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.hairline))
        .task(id: Request(folder: folder, rule: rule, refresh: refresh)) {
            guard !Task.isCancelled else { return }
            result = nil
            do {
                let summary = try await DraftPreview.load(folder: folder, rule: rule)
                try Task.checkCancellation()
                result = .success(summary)
            } catch {
                if !Task.isCancelled { result = .failure(error) }
            }
        }
    }

    @ViewBuilder private func content(_ summary: DraftPreview) -> some View {
        if !summary.isComplete {
            Text("Sample limited to \(summary.checked) entries. Use Preview after saving for the full folder.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if rule.keepNewest != nil {
            Label("Keeping \(summary.protectedCount) newest", systemImage: "shield")
                .foregroundStyle(Color.pine).font(.callout)
        }
        if summary.matches.isEmpty {
            if summary.protectedCount > 0 {
                Text("Nothing to clean up.").fontWeight(.medium)
                Text("No other files meet this rule’s conditions.").foregroundStyle(.secondary)
            } else if summary.checked == 0 {
                Text("This folder is empty.")
            } else {
                Text(summary.isComplete ? "No matching files" : "No matches in this sample")
                    .fontWeight(.medium)
                Text("Try changing the conditions. Earlier rules get the first match.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        } else {
            Text(summary.total > summary.matches.count
                 ? "Showing \(summary.matches.count) of \(summary.total) matches"
                 : summary.total == 1 ? "1 match" : "\(summary.total) matches")
                .font(.callout.weight(.medium)).monospacedDigit()
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(summary.matches) { match in
                        if match.id != summary.matches.first?.id { Divider() }
                        row(match)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func row(_ match: DraftPreview.Match) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: match.name).fontWeight(.medium)
            Label {
                Text(verbatim: match.destination)
            } icon: {
                Image(systemName: rule.trash == true ? "trash" : rule.ignore == true ? "shield" : "arrow.turn.down.right")
            }
            .foregroundStyle(match.blockedReason == nil ? (rule.trash == true ? Color.orange : .pine) : .secondary)
            if let reason = match.blockedReason {
                Label(reason, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .font(.callout)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
}
