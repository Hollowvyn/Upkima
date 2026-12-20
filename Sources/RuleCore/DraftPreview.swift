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

        // One extra entry distinguishes a complete scan from a sample. Keep
        // the whole rule list so first-match priority and conflicts between
        // rules are identical to Preview for the entries in this sample.
        let directory = try Directory(folder.path, expected: folder.selection)
        let names = try directory.list(limit: limit + 1)
        let candidates = Set(names.prefix(limit))
        let matches = try Engine.preview(preview, only: candidates).filter { $0.ruleID == draft.id }
        try Task.checkCancellation()
        return Self(checked: candidates.count, isComplete: names.count <= limit, total: matches.count,
                    matches: matches.prefix(keep).map {
                        Match(name: $0.source.lastPathComponent, destination: $0.displayDestination,
                              blockedReason: $0.blockedReason)
                    })
    }
}
