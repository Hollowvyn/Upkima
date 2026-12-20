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

// Adapted from Forel's Models/RenamePatternTokens.swift, 2026-12-19.
// Limit the menu to metadata already available from a move preview. Always
// keep an explicitly inserted extension token at the end of the pattern.

import Foundation

public enum RenamePatternTokens {
    public struct Token: Sendable, Hashable {
        public let placeholder: String
        public let label: String
    }

    public struct Group: Sendable, Hashable {
        public let title: String
        public let tokens: [Token]
    }

    public static let groups = [
        Group(title: "File", tokens: [
            Token(placeholder: "{name}", label: "Original name"),
            Token(placeholder: "{extension}", label: "Original extension"),
            Token(placeholder: "{kind}", label: "File kind"),
        ]),
        Group(title: "Last modified", tokens: [
            Token(placeholder: "{date_modified}", label: "Date (YYYY-MM-DD)"),
            Token(placeholder: "{year}", label: "Year"),
            Token(placeholder: "{month}", label: "Month"),
            Token(placeholder: "{day}", label: "Day"),
            Token(placeholder: "{hour}", label: "Hour"),
            Token(placeholder: "{minute}", label: "Minute"),
            Token(placeholder: "{quarter}", label: "Quarter"),
        ]),
    ]
    static let placeholders = Set(groups.flatMap(\.tokens).map(\.placeholder))
    static let suffix = ".{extension}"
    private static let separators: Set<Character> = ["-", "_", " ", "."]

    public static func inserting(_ token: String, into pattern: String) -> String {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSuffix = trimmed.hasSuffix(suffix)
        if token == "{extension}" {
            guard !hasSuffix else { return trimmed }
            if trimmed.isEmpty { return "{name}" + suffix }
            return trimmed + (trimmed.hasSuffix(".") ? "" : ".") + token
        }
        let stem = hasSuffix ? String(trimmed.dropLast(suffix.count)) : trimmed
        let separator = stem.last.map { separators.contains($0) ? "" : "-" } ?? ""
        return stem + separator + token + (hasSuffix ? suffix : "")
    }
}
