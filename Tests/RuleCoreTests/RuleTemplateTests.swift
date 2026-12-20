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

// Adapted Forel's OnboardingRecipeTests for Folder Rules on 2026-12-19.
// Preview drafts inside isolated temporary folders using only local metadata.

import Foundation
import Testing
@testable import RuleCore

@Suite struct RuleTemplateTests {
    private func withInbox(_ test: (URL, WatchedFolder) throws -> Void) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        try test(root, WatchedFolder.selected(path: root.path))
    }

    private func create(_ name: String, in root: URL, daysAgo: Int = 0) throws {
        let file = root.appending(component: name)
        try Data().write(to: file)
        let date = try #require(Calendar.current.date(byAdding: .day, value: -daysAgo, to: .now))
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }

    @Test(arguments: RuleTemplate.allCases)
    func freshDraftReservesAUniqueNameWithoutReusingAccess(_ template: RuleTemplate) throws {
        let first = template.draft(existing: [])
        try Engine.validate(first)
        #expect(first.name == template.title)
        #expect(first.enabled && first.externalDestination == nil && first.needsDestination == nil)
        #expect(!template.detail.isEmpty && !template.symbol.isEmpty)
        var existing = first
        existing.name = " \(template.title.uppercased()) "
        existing.enabled = false
        let second = template.draft(existing: [existing])
        #expect(second.name == "\(template.title) 2")
        #expect(second.enabled)
        #expect(second.id != first.id)
        let third = template.draft(existing: [second, existing])
        #expect(third.name == "\(template.title) 3")
        #expect(template.draft(existing: [third, existing]).name == second.name)
    }

    @Test func cancellationLeavesRulesWatchAndFolderUntouched() throws {
        try withInbox { root, folder in
            try create("Invoice-002.PDF", in: root)
            try create("receipt.pdf", in: root)
            try create("invoice.txt", in: root)
            var draft = RuleTemplate.invoices.draft(existing: folder.rules)
            let preview = try DraftPreview.scan(folder: folder, rule: draft)
            #expect(preview.matches.map(\.name) == ["Invoice-002.PDF"])
            #expect(preview.matches.first?.destination == "Invoices/Invoice-002.PDF")
            draft.destination = "Bills"
            draft.contains = "receipt"
            let edited = try DraftPreview.scan(folder: folder, rule: draft)
            #expect(edited.matches.map(\.destination) == ["Bills/receipt.pdf"])
            #expect(folder.rules.isEmpty && !folder.watching)
            let fresh = RuleTemplate.invoices.draft(existing: folder.rules)
            #expect(fresh.destination == "Invoices" && fresh.contains == "invoice")
            let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
            #expect(Set(names) == ["Invoice-002.PDF", "receipt.pdf", "invoice.txt"])
        }
    }

    @Test func occupiedDestinationBlocksTheMoveUntilEdited() throws {
        try withInbox { root, folder in
            try create("Invoices", in: root)
            try create("invoice-001.pdf", in: root)
            var rule = RuleTemplate.invoices.draft(existing: [])
            let blocked = try #require(DraftPreview.scan(folder: folder, rule: rule).matches.first)
            #expect(blocked.blockedReason != nil)
            rule.destination = "Available"
            let fixed = try #require(DraftPreview.scan(folder: folder, rule: rule).matches.first)
            #expect(fixed.blockedReason == nil)
            #expect(!FileManager.default.fileExists(atPath: root.appending(component: "Available").path))
        }
    }

    @Test func ageTemplatesUseModificationDatesAndOnlyTheirIntendedFileTypes() throws {
        try withInbox { root, folder in
            try create("Notes", in: root, daysAgo: 31)
            try create("Recent.txt", in: root, daysAgo: 29)
            try create("App.PKG", in: root, daysAgo: 16)
            try create("Tool.dmg", in: root, daysAgo: 15)
            try create("Fresh.dmg", in: root, daysAgo: 13)
            try create("Screenshot 1.png", in: root, daysAgo: 8)
            try create("Screenshot 2.png", in: root, daysAgo: 6)
            try create("Screenshot 3.mov", in: root, daysAgo: 9)
            try create("Photo.png", in: root, daysAgo: 12)
            func targets(_ template: RuleTemplate) throws -> [String] {
                let draft = template.draft(existing: folder.rules)
                return try DraftPreview.scan(folder: folder, rule: draft).matches.map(\.destination).sorted()
            }
            #expect(try targets(.cleanup) == ["Archive/Notes"])
            #expect(try targets(.downloads) == ["Installers/App.PKG", "Installers/Tool.dmg"])
            #expect(try targets(.screenshots) == ["Screenshots/Screenshot 1.png"])
        }
    }

    @Test func protectionStopsLaterRulesOnlyForTheSpecifiedPrefix() throws {
        try withInbox { root, original in
            try create("Keep-invoice.pdf", in: root)
            try create("My-Keep-invoice.pdf", in: root)
            var folder = original
            folder.rules = [RuleTemplate.protect.draft(existing: []), RuleTemplate.invoices.draft(existing: [])]
            let plans = try Engine.preview(folder)
            #expect(plans.map(\.displayDestination) == ["Invoices/My-Keep-invoice.pdf"])
        }
    }

    @Test func retentionTemplateArchivesOnlyTheExcessFiles() throws {
        try withInbox { root, original in
            var folder = original
            folder.rules = [RuleTemplate.keepNewest.draft(existing: [])]
            for index in 0..<22 {
                try create("file-\(index).txt", in: root, daysAgo: index)
            }
            let plans = try Engine.preview(folder)
            #expect(plans.map(\.displayDestination).sorted() == ["Archive/file-20.txt", "Archive/file-21.txt"])
        }
    }
}
