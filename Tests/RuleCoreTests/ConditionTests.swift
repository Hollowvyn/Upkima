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

// Modified for Folder Rules, 2026-12-19. Adapted Forel’s
// CaseInsensitiveTextMatchingTests and relative date checks to typed filters.

import Foundation
import RuleCore
import Testing

@Suite struct ConditionTests {
    @Test func filenameModesPreserveLegacyCaseAndExtensionMatching() throws {
        let file = "Invoice-Café 2026.02.PDF"
        var filter = Conditions()
        #expect(filter.matchesName(file, text: "invoice"))
        #expect(filter.matchesName(file, text: "CAFÉ 2026"))
        #expect(!filter.matchesName(file, text: "cafe"))
        #expect(filter.matchesName(file, text: ".pdf"))
        filter.nameOperator = .doesNotContain
        #expect(!filter.matchesName(file, text: "INVOICE"))
        filter.nameOperator = .startsWith
        #expect(filter.matchesName(file, text: "INVOICE-"))
        #expect(!filter.matchesName(file, text: "CAFÉ"))
        filter.nameOperator = .endsWith
        #expect(filter.matchesName(file, text: ".02.pdf"))
        #expect(!filter.matchesName(file, text: ".02"))
        filter.ignoreExtension = true
        #expect(filter.matchesName(file, text: ".02"))
        filter.nameOperator = .isEqual
        #expect(filter.matchesName(file, text: "invoice-café 2026.02"))
        filter.matchCase = true
        #expect(!filter.matchesName(file, text: "invoice-café 2026.02"))
        #expect(filter.matchesName(file, text: "Invoice-Café 2026.02"))
        filter.nameOperator = .isNot
        #expect(!filter.matchesName(file, text: "Invoice-Café 2026.02"))
        #expect(filter.matchesName(file, text: "Invoice-Café 2026"))
        #expect(throws: (any Error).self) { try filter.validate(text: "") }
        #expect(throws: (any Error).self) { try filter.validate(text: "  ") }
    }

    @Test func kindsUseOnlyKnownExtensions() {
        var filter = Conditions()
        let examples: [(String, Conditions.Kind)] = [
            ("IMG_0001.HeIC", .image), ("clip.mov", .movie), ("music.flac", .audio),
            ("file.PdF", .pdf), ("report.pages", .document), ("notes.MD", .text),
            ("export.csv", .spreadsheet), ("deck.key", .presentation),
            ("backup.tar.gz", .archive), ("app.DMG", .diskImage)
        ]
        for (name, kind) in examples {
            filter.kind = kind
            #expect(filter.matchesFile(name: name, size: 0, modified: .now))
            #expect(!filter.matchesFile(name: "untrusted.exe", size: 0, modified: .now))
            #expect(!filter.matchesFile(name: "missing_extension", size: 0, modified: .now))
        }
    }

    @Test func sizeBoundariesAndOverflowFailClosed() throws {
        var filter = Conditions()
        filter.sizeOperator = .equal
        filter.unit = .kib
        filter.amount = "1"
        try filter.validate()
        #expect(filter.matchesFile(name: "a", size: 1024, modified: .now))
        #expect(!filter.matchesFile(name: "a", size: 1023, modified: .now))
        filter.sizeOperator = .greater
        #expect(!filter.matchesFile(name: "a", size: 1024, modified: .now))
        #expect(filter.matchesFile(name: "a", size: 1025, modified: .now))
        filter.sizeOperator = .less
        #expect(!filter.matchesFile(name: "a", size: 1024, modified: .now))
        #expect(filter.matchesFile(name: "a", size: 0, modified: .now))
        filter.sizeOperator = .equal
        filter.amount = "0"
        #expect(filter.matchesFile(name: "empty", size: 0, modified: .now))
        filter.unit = .gib
        for invalid in ["", "-1", "0.5", "+1", "nan", "1 KB", String(Int64.max), String(repeating: "9", count: 90)] {
            filter.amount = invalid
            #expect(throws: (any Error).self) { try filter.validate() }
            #expect(!filter.matchesFile(name: "empty", size: 0, modified: .now))
        }
    }

    @Test func ageUsesCalendarDaysAndChecksCutoffAtEvaluation() throws {
        let now = Date(timeIntervalSince1970: 1_742_146_200)
        let cutoff = try #require(Calendar.current.date(byAdding: .day, value: -7, to: now))
        var filter = Conditions()
        filter.age = .older
        filter.days = "7"
        try filter.validate()
        #expect(!filter.matchesFile(name: "a", size: 0, modified: cutoff, now: now))
        #expect(filter.matchesFile(name: "a", size: 0, modified: cutoff.addingTimeInterval(-1), now: now))
        filter.age = .within
        #expect(filter.matchesFile(name: "a", size: 0, modified: cutoff, now: now))
        #expect(!filter.matchesFile(name: "a", size: 0, modified: cutoff.addingTimeInterval(-1), now: now))
        #expect(!filter.matchesFile(name: "a", size: 0, modified: now.addingTimeInterval(1), now: now))
        for invalid in ["", "0", "-1", "one", "3600000"] {
            filter.days = invalid
            #expect(throws: (any Error).self) { try filter.validate() }
            #expect(!filter.matchesFile(name: "a", size: 0, modified: cutoff, now: now))
        }
    }

    @Test func combinedFiltersSurviveExportAndRetainDescriptions() throws {
        var filter = Conditions()
        filter.matchCase = true
        filter.ignoreExtension = true
        filter.kind = .image
        filter.sizeOperator = .greater
        filter.amount = "2"
        filter.unit = .kib
        filter.age = .within
        filter.days = "3"
        let data = try JSONEncoder().encode(filter)
        let decoded = try JSONDecoder().decode(Conditions.self, from: data)
        #expect(decoded == filter)
        #expect(decoded.summary == "Match case · Ignore extension · Image · Larger than 2 KiB · Modified within last 3 days")
        #expect(decoded.matchesFile(name: "a.jpg", size: 2049, modified: .now))
        #expect(!decoded.matchesFile(name: "a.pdf", size: 2049, modified: .now))
        #expect(!decoded.matchesFile(name: "a.jpg", size: 2048, modified: .now))
        #expect(!decoded.matchesFile(name: "a.jpg", size: 2049, modified: .distantPast))
    }

    @Test func backupPreservesFiltersAndAcceptsRulesWithoutConditions() throws {
        let original = Rule(name: "Legacy", extensions: [], contains: ".pdf", destination: "Inbox")
        var rule = original
        var filter = Conditions()
        filter.kind = .pdf
        filter.nameOperator = .endsWith
        rule.conditions = filter
        var config = Configuration()
        config.folders = [WatchedFolder(path: "/sample", rules: [original, rule])]
        let backup = try Backup.decode(Backup(config).encoded())
        let imported = backup.rules(forIndex: 0)
        try #require(imported.count == 2)
        #expect(imported[0].conditions == nil)
        #expect(imported[1].conditions == filter)
        #expect(!imported[1].enabled)
        rule.contains = ""
        #expect(throws: (any Error).self) { try Engine.validate(rule) }
        rule.conditions?.nameOperator = .contains
        try Engine.validate(rule) // Kind alone is a valid rule.
    }

    @Test @MainActor func previewAndAutomaticMovesSelectTheSameFiles() async throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.resolvingSymlinksInPath()
            .appending(component: UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        let wanted = "Invoice-Café 2026.02.PDF"
        let files = [wanted: 1024, "Old-Café 2026.01.PDF": 1024,
                     "Image-Café 2026.02.JPG": 1024, "Small-Café 2026.02.PDF": 1023]
        for (name, size) in files {
            try Data(repeating: 7, count: size).write(to: directory.appending(component: name))
        }
        var filter = Conditions()
        filter.nameOperator = .endsWith
        filter.ignoreExtension = true
        filter.kind = .pdf
        filter.sizeOperator = .equal
        filter.unit = .kib
        filter.amount = "1"
        var rule = Rule(name: "Invoices", extensions: [], contains: "café 2026.02", destination: "Filed")
        rule.conditions = filter
        let folder = WatchedFolder(path: directory.path, watching: true, rules: [rule])
        let manual = try Engine.preview(folder)
        #expect(manual.map(\.source.lastPathComponent) == [wanted])
        var delivered: Set<String> = []
        let watcher = ArrivalWatcher(onArrival: { _, names in delivered.formUnion(names) },
                                     onIssue: { _, message in Issue.record("Watch failed: \(message)") })
        try await watcher.start(folder, includingExisting: true)
        defer { watcher.stop(folder.id) }
        let deadline = ContinuousClock.now + .seconds(10)
        while delivered.count < files.count && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(delivered == Set(files.keys))
        let automatic = try Engine.preview(folder, only: delivered)
        try #require(automatic == manual)
        try #require(watcher.isCurrent(folderID: folder.id, filename: wanted))
        let plan = try #require(automatic.first)
        try Engine.apply(plan)
        #expect(try Data(contentsOf: plan.destination) == Data(repeating: 7, count: 1024))
        for file in files.keys {
            #expect(manager.fileExists(atPath: directory.appending(component: file).path) == (file != wanted))
        }
    }
}
