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

// Modified for Folder Rules, 2026-12-19. Adapted Forel's RuleMatchPreview
// and RuleEditorView.refreshMatches to run the production planner on an
// ordered copy of the folder's rules. Return display data only.

import Foundation

public struct DraftPreview: Sendable, Equatable {
    public struct Match: Identifiable, Sendable, Equatable {
        public let name: String
        public let destination: String
        public let blockedReason: String?
        public var id: String { name }
    }

    public static let scanLimit = 500
    public static let displayLimit = 6
    public let checked: Int
    public let isComplete: Bool
    public let total: Int
    public let protectedCount: Int
    public let matches: [Match]

    /// The editor's task is cancelled when the draft changes or the pane
    /// closes. Forward cancellation to the worker doing blocking file I/O.
    public static func load(folder: WatchedFolder, rule: Rule) async throws -> Self {
        try await Task.sleep(for: .milliseconds(250))
        let work = Task.detached(priority: .utility) {
            try scan(folder: folder, rule: rule)
        }
        return try await withTaskCancellationHandler {
            let result = try await work.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            work.cancel()
        }
    }

    static func scan(folder: WatchedFolder, rule: Rule,
                     limit: Int = scanLimit, keep: Int = displayLimit) throws -> Self {
        try Task.checkCancellation()
        var draft = rule
        draft.enabled = true
        try Engine.validate(draft)
        var preview = folder
        if let index = preview.rules.firstIndex(where: { $0.id == draft.id }) {
            preview.rules[index] = draft
        } else {
            preview.rules.append(draft)
        }

        // A rank depends on every eligible file in the folder. In that case
        // count all matches while still bounding the list of displayed rows.
        let ranked = preview.rules.contains { $0.enabled && $0.keepNewest != nil }
        let directory = try Directory(folder.path, expected: folder.selection)
        let names = try directory.list(limit: ranked ? nil : limit + 1)
        let candidates = ranked ? nil : Set(names.prefix(limit))
        let checked = candidates?.count ?? names.count
        let complete = ranked || names.count <= limit
        if draft.ignore == true {
            let ignored = try Engine.review(preview, only: candidates).unmatched.filter { $0.protectedBy == draft.id }
            try Task.checkCancellation()
            return Self(checked: checked, isComplete: complete, total: ignored.count, protectedCount: ignored.count,
                        matches: ignored.prefix(keep).map {
                            Match(name: $0.name, destination: "Keep in place", blockedReason: nil)
                        })
        }
        var protectedCount = 0
        let plans: [Plan]
        if draft.keepNewest != nil {
            let ruleID = draft.id
            plans = try Engine.scan(preview, only: candidates, report: { file in
                if file.protectedBy == ruleID { protectedCount += 1 }
            })
        } else {
            plans = try Engine.preview(preview, only: candidates)
        }
        let matches = plans.filter { $0.ruleID == draft.id }
        try Task.checkCancellation()
        return Self(checked: checked, isComplete: complete, total: matches.count, protectedCount: protectedCount,
                    matches: matches.prefix(keep).map {
                        Match(name: $0.source.lastPathComponent, destination: $0.displayDestination,
                              blockedReason: $0.blockedReason)
                    })
    }
}
