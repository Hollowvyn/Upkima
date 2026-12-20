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

// Adapted for Folder Rules on 2026-12-19 from Forel's OnboardingRecipe.
// Each choice creates one editable rule for the already selected folder.
// Use only filenames, metadata and relative destinations.

import Foundation

public enum RuleTemplate: String, CaseIterable, Sendable {
    case cleanup, downloads, screenshots, keepNewest, invoices, protect

    public var title: String {
        switch self {
        case .cleanup: "Archive old files"
        case .downloads: "Archive installers"
        case .screenshots: "Archive screenshots"
        case .keepNewest: "Keep the newest files"
        case .invoices: "File invoices"
        case .protect: "Protect marked files"
        }
    }

    public var detail: String {
        switch self {
        case .cleanup: "Move files last modified more than 30 days ago to Archive."
        case .downloads: "Move disk images and installers older than 14 days to Installers."
        case .screenshots: "Move images named “Screenshot…” older than 7 days to Screenshots."
        case .keepNewest: "Keep the 20 most recently modified files and move the rest to Archive."
        case .invoices: "Move PDFs with “invoice” in the filename to Invoices."
        case .protect: "Skip all later rules for filenames starting with “Keep-”."
        }
    }

    public var symbol: String {
        switch self {
        case .cleanup: "archivebox"
        case .downloads: "arrow.down.circle"
        case .screenshots: "camera.viewfinder"
        case .keepNewest: "clock.arrow.circlepath"
        case .invoices: "doc.text"
        case .protect: "shield"
        }
    }

    public func draft(existing: [Rule]) -> Rule {
        let taken = Set(existing.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var name = title
        var suffix = 2
        while taken.contains(name.lowercased()) {
            name = "\(title) \(suffix)"
            suffix += 1
        }

        func archive(after days: Int, extensions: [String], destination: String) -> Rule {
            var rule = Rule(name: name, extensions: extensions, destination: destination)
            var conditions = Conditions()
            conditions.age = .older
            conditions.days = String(days)
            rule.conditions = conditions
            return rule
        }

        switch self {
        case .cleanup:
            return archive(after: 30, extensions: [], destination: "Archive")
        case .downloads:
            return archive(after: 14, extensions: ["dmg", "pkg", "mpkg", "iso", "img", "sparseimage"],
                           destination: "Installers")
        case .screenshots:
            var rule = archive(after: 7, extensions: ["png", "jpg", "jpeg", "heic", "tif", "tiff"],
                               destination: "Screenshots")
            rule.contains = "Screenshot"
            rule.conditions?.nameOperator = .startsWith
            return rule
        case .keepNewest:
            var rule = Rule(name: name, extensions: [], destination: "Archive")
            rule.keepNewest = 20
            return rule
        case .invoices:
            return Rule(name: name, extensions: ["pdf"], contains: "invoice", destination: "Invoices")
        case .protect:
            var rule = Rule(name: name, extensions: [], contains: "Keep-", destination: "")
            var conditions = Conditions()
            conditions.nameOperator = .startsWith
            rule.conditions = conditions
            rule.ignore = true
            return rule
        }
    }
}
