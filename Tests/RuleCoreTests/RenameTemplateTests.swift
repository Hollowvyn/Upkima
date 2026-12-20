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

// Modified for Folder Rules, 2026-12-19. Adapted from Forel's
// RenamePatternTokensTests.swift and RenameTokenTests.swift. Resolve dates
// from modification time and reject unknown or missing substitutions.

import Foundation
import Testing
@testable import RuleCore

@Suite struct RenameTemplateTests {
    private func modificationDate(month: Int = 3) throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = DateComponents(year: 2026, month: month, day: 7, hour: 8, minute: 30)
        return try #require(calendar.date(from: parts))
    }

    @Test func everyTokenHasAnEditorButtonAndRenders() throws {
        let tokens = RenamePatternTokens.groups.flatMap(\.tokens)
        #expect(tokens.map(\.placeholder).sorted() == [
            "{date_modified}", "{day}", "{extension}", "{hour}", "{kind}",
            "{minute}", "{month}", "{name}", "{quarter}", "{year}"
        ])
        for token in tokens {
            #expect(!token.label.isEmpty)
            let pattern = RenamePatternTokens.inserting(token.placeholder, into: "")
            try RenameTemplate.validate(pattern)
            let output = try RenameTemplate.render(pattern, filename: "scan.pdf", modified: modificationDate())
            #expect(!output.contains("{"))
        }
    }

    @Test(arguments: [
        ("", "{year}", "{year}"),
        ("{name}", "{year}", "{name}-{year}"),
        ("Invoice ", "{year}", "Invoice-{year}"),
        ("{year}-", "{month}", "{year}-{month}"),
        ("{name}", "{extension}", "{name}.{extension}"),
        ("{name}.", "{extension}", "{name}.{extension}"),
        ("{name}.{extension}", "{year}", "{name}-{year}.{extension}"),
        ("{name}.{extension}", "{extension}", "{name}.{extension}")
    ])
    func insertingAddsASeparator(pattern: String, token: String, expected: String) {
        #expect(RenamePatternTokens.inserting(token, into: pattern) == expected)
    }

    @Test(arguments: [
        ("{year}-{month}-{day} {name}", "2026-03-07 scan.PDF"),
        ("{name} {hour}h{minute}", "scan 08h30.PDF"),
        ("{year} - Q{quarter} - {name}", "2026 - Q1 - scan.PDF"),
        ("{kind} {name}.{extension}", "PDF scan.PDF"),
        ("{date_modified} {name}", "2026-03-07 scan.PDF")
    ])
    func dateAndKindTokensResolve(pattern: String, expected: String) throws {
        #expect(try RenameTemplate.render(pattern, filename: "scan.PDF", modified: modificationDate()) == expected)
    }

    @Test(arguments: [(1, "1"), (4, "2"), (9, "3"), (12, "4")])
    func quarterFollowsTheModificationMonth(month: Int, quarter: String) throws {
        let output = try RenameTemplate.render("Q{quarter}", filename: "scan.pdf", modified: modificationDate(month: month))
        #expect(output == "Q\(quarter).pdf")
    }

    @Test func tokensInTheFileNameAreKeptLiterally() throws {
        let name = "draft {year}.{extension} $(echo) {{kind}}.txt"
        let output = try RenameTemplate.render("{year} {name}", filename: name, modified: modificationDate())
        #expect(output == "2026 " + name)
    }

    @Test func generatedStemIsNFCAndOriginalExtensionIsPreserved() throws {
        let name = "Cafe\u{301}.final.PDF"
        let output = try RenameTemplate.render("Re\u{301}sume\u{301}-{name}", filename: name, modified: modificationDate())
        #expect(output.utf8.elementsEqual("Résumé-Café.final.PDF".utf8))
    }

    @Test(arguments: [
        "", " ", " leading", "trailing ", "trailing.", "{name}/{kind}", "..\\{year}", ".{name}", "{name}:bad",
        "{name}\0", "{name}\n", "{capture1}", "{capture:1}", "{unknown}", "{{year}}", "name}", "{name", "{}",
        "{name}{extension}", "{extension}.{name}", ".{extension}", "{name}.{extension}.{extension}",
        String(repeating: "X", count: 256)
    ])
    func invalidPatternsAndMissingCapturesAreRejected(pattern: String) {
        #expect(throws: RuleError.self) { try RenameTemplate.validate(pattern) }
    }

    @Test(arguments: [
        ("{kind}", "document.unknown"), ("{name}.{extension}", "README"), ("{name}.txt", "README"),
        ("{name}", "../escape.pdf"), ("{name}", "bad:name.pdf"), ("{name}", ".hidden")
    ])
    func unsafeOrEmptyValuesBlockTheMove(pattern: String, filename: String) {
        #expect(throws: RuleError.self) {
            try RenameTemplate.render(pattern, filename: filename, modified: modificationDate())
        }
    }

    @Test func extensionlessNamesStayExtensionless() throws {
        let output = try RenameTemplate.render("{year}-{name}", filename: "README", modified: modificationDate())
        #expect(output == "2026-README")
    }

    @Test func lengthIncludesExpandedNameAndExtensionInUTF8Bytes() throws {
        let filename = String(repeating: "é", count: 125) + ".pdf"
        let output = try RenameTemplate.render("x{name}", filename: filename, modified: modificationDate())
        #expect(output.utf8.count == 255)
        #expect(throws: RuleError.self) {
            try RenameTemplate.render("xx{name}", filename: filename, modified: modificationDate())
        }
    }
}

extension RenameTemplateTests {
    @Test func previewWatcherAndJournalUseTheSameNameAndUndoRestoresTheOriginal() throws {
        let fm = FileManager.default
        let inbox = fm.temporaryDirectory.appending(component: UUID().uuidString)
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: inbox) }
        let source = inbox.appending(component: "Invoice {year}.PDF")
        let bytes = Data("hello".utf8)
        try bytes.write(to: source)
        try fm.setAttributes([.modificationDate: modificationDate()], ofItemAtPath: source.path)
        var folder = try WatchedFolder.selected(path: inbox.path)
        var rule = Rule(name: "Invoices", extensions: ["pdf"], destination: "Archive")
        rule.renamePattern = "{date_modified} Q{quarter} {kind} {name}.{extension}"
        folder.rules = [rule]
        let plan = try #require(try Engine.preview(folder).first)
        let watcher = try #require(try Engine.preview(folder, only: [source.lastPathComponent]).first)
        #expect(plan == watcher)
        #expect(plan.blockedReason == nil)
        #expect(plan.displayDestination == "Archive/2026-03-07 Q1 PDF Invoice {year}.PDF")
        #expect(!fm.fileExists(atPath: plan.destination.path))
        let prepared = try Engine.prepare(watcher)
        let receipt = try Engine.perform(prepared)
        #expect(receipt.destination == plan.displayDestination)
        #expect(try Engine.recover(prepared) == receipt)
        #expect(try Data(contentsOf: plan.destination) == bytes)
        try Engine.undo(receipt)
        #expect(try Engine.recoveredUndo(receipt))
        #expect(try Data(contentsOf: source) == bytes)
        #expect(!fm.fileExists(atPath: plan.destination.path))
    }

    @Test func missingMetadataAndCollisionsAreBlockedIndividually() throws {
        let fm = FileManager.default
        let inbox = fm.temporaryDirectory.appending(component: UUID().uuidString)
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: inbox) }
        for name in ["a.pdf", "b.pdf", "c.unknown"] {
            try Data(name.utf8).write(to: inbox.appending(component: name))
        }
        var folder = try WatchedFolder.selected(path: inbox.path)
        var rule = Rule(name: "By kind", extensions: ["pdf", "unknown"], destination: "Archive")
        rule.renamePattern = "{kind}"
        folder.rules = [rule]
        let plans = try Engine.preview(folder)
        #expect(plans.count == 3)
        #expect(plans.filter { $0.blockedReason == nil }.map(\.displayDestination) == ["Archive/PDF.pdf"])
        #expect(plans.filter { $0.blockedReason != nil }.map(\.source.lastPathComponent) == ["b.pdf", "c.unknown"])
        for plan in plans where plan.blockedReason != nil {
            #expect(throws: RuleError.self) { try Engine.prepare(plan) }
            #expect(fm.fileExists(atPath: plan.source.path))
        }
        #expect(!fm.fileExists(atPath: inbox.appending(component: "Archive").path))
    }

    @Test func mixedPrefixAndTemplateIsRejected() {
        var rule = Rule(name: "Invoices", extensions: ["pdf"], destination: "Archive", prefix: "paid-")
        rule.renamePattern = "{name}"
        #expect(throws: RuleError.self) { try Engine.validate(rule) }
    }
}
