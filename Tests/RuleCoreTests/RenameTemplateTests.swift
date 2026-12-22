import RuleApplication
import Foundation
import Testing
@testable import RuleCore
@testable import MacFileSystem
import LocalStore

@Suite struct RenameTemplateTests {
    private func localDate(month: Int = 2, day: Int = 9) throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = DateComponents(year: 2024, month: month, day: day, hour: 23, minute: 6, second: 47)
        return try #require(calendar.date(from: components))
    }

    @Test func menuTokensProduceSpecificValuesForALeapDayRecording() throws {
        let date = try localDate(day: 29)
        let menu = RenamePatternTokens.groups.flatMap(\.tokens)
        let outputs = [
            "{name}": "Take.007", "{kind}": "Audio", "{extension}": "Take.007",
            "{date_modified}": "2024-02-29", "{year}": "2024", "{month}": "02",
            "{day}": "29", "{hour}": "23", "{minute}": "06", "{quarter}": "1"
        ]
        #expect(menu.count == outputs.count)
        #expect(Set(menu.map(\.placeholder)) == Set(outputs.keys))
        for item in menu {
            let pattern = RenamePatternTokens.inserting(item.placeholder, into: "")
            try RenameTemplate.validate(pattern)
            let actual = try RenameTemplate.render(pattern, filename: "Take.007.WaV", modified: date)
            let expected = try #require(outputs[item.placeholder])
            #expect(actual == expected + ".WaV")
        }
    }

    @Test func quarterAndDateAreLocalToTheFile() throws {
        for month in 1...12 {
            let stamp = try localDate(month: month)
            let result = try RenameTemplate.render("Q{quarter}-{day}-{hour}{minute}", filename: "x.txt", modified: stamp)
            let quarter = "111222333444".map(String.init)[month - 1]
            #expect(result == "Q\(quarter)-09-2306.txt")
        }
    }

    @Test func insertionKeepsTheExtensionLastAndRespectsTypedSeparators() {
        let samples = [
            ("", "{extension}", "{name}.{extension}"),
            ("  Team  ", "{year}", "Team-{year}"),
            ("{name}_", "{month}", "{name}_{month}"),
            ("{name}.", "{day}", "{name}.{day}"),
            ("{name}.", "{extension}", "{name}.{extension}"),
            ("{name}-", "{kind}", "{name}-{kind}"),
            ("{year}.{extension}", "{month}", "{year}-{month}.{extension}"),
            ("{name}.{extension}", "{extension}", "{name}.{extension}"),
            ("Set .{extension}", "{name}", "Set {name}.{extension}")
        ]
        for (original, added, expected) in samples {
            #expect(RenamePatternTokens.inserting(added, into: original) == expected)
        }
    }

    @Test func interpolatedTextIsNeverReadAsMoreTemplateSyntax() throws {
        let file = "Draft.{year}-{missing}-{name}.{extension}.txt"
        let result = try RenameTemplate.render("{name}_{kind}_{name}", filename: file, modified: localDate())
        let stem = "Draft.{year}-{missing}-{name}.{extension}"
        #expect(result == stem + "_Text_" + stem + ".txt")
    }

    @Test func stemNormalizationDoesNotRewriteExtensionBytes() throws {
        let file = "Cafe\u{301}.ne\u{301}w"
        let expected = "Café-2024.ne\u{301}w"
        for pattern in ["{name}-{year}", "{name}-{year}.{extension}"] {
            let target = try RenameTemplate.render(pattern, filename: file, modified: localDate())
            #expect(Array(target.utf8) == Array(expected.utf8))
        }
        #expect(!RenameTemplate.keepsExtension(of: "A.TXT", in: "B.txt"))
        #expect(!RenameTemplate.keepsExtension(of: "LICENSE", in: "B.txt"))
    }

    @Test func sourceAndPatternBothHaveToBeSafe() {
        let patterns = [
            "", ".", " ../x", ".{name}", "a/b", "a\\b", "x:y", "{name}\n", "{name} ", " .{extension}",
            "{", "a}", "a{}b", "{year", "}}", "{{name}}", "{capture:1}", "{0}", "{unknown}",
            "{extension}", "{extension}.txt", "a{extension}", "a..{extension}", "a.{extension}.{extension}",
            "a.{extension}-{kind}", "x.", "{name}.part", "a\u{0}b", String(repeating: "é", count: 128)
        ]
        for pattern in patterns {
            #expect(throws: RuleError.self) { try RenameTemplate.validate(pattern) }
            #expect(throws: RuleError.self) {
                try RenameTemplate.render(pattern, filename: "File.txt", modified: .now)
            }
        }
        for source in ["", ".hidden", "dir/file.txt", "x:photo.png", "x.part"] {
            #expect(throws: RuleError.self) {
                try RenameTemplate.render("replacement", filename: source, modified: .now)
            }
        }
    }

    @Test func aMissingFieldOrNewExtensionBlocksOnlyThatRendering() throws {
        let stamp = try localDate()
        let pattern = "{year}-{name}"
        #expect(try RenameTemplate.render(pattern, filename: "LICENSE", modified: stamp) == "2024-LICENSE")
        for (template, file) in [("{kind}", "a.opaque"), ("{name}.{extension}", "LICENSE"), ("new.txt", "LICENSE")] {
            try RenameTemplate.validate(template)
            #expect(throws: RuleError.self) { try RenameTemplate.render(template, filename: file, modified: stamp) }
        }
        #expect(try RenameTemplate.render("new.txt", filename: "a.PDF", modified: stamp) == "new.txt.PDF")
    }

    @Test func outputLengthUsesUTF8AfterExpansion() throws {
        let filename = String(repeating: "ø", count: 124) + ".PNG"
        let exact = try RenameTemplate.render("OK-{name}", filename: filename, modified: .now)
        #expect(exact.utf8.count == 255)
        #expect(throws: RuleError.self) {
            try RenameTemplate.render("YES-{name}", filename: filename, modified: .now)
        }
    }

    @Test func mutuallyExclusiveRenameStylesAreRejectedWhenSaving() {
        var mixed = Rule(name: "Tax", extensions: ["pdf"], destination: "Tax", prefix: "Filed ")
        mixed.renamePattern = "{year} {name}"
        #expect(throws: RuleError.self) { try Engine.validate(mixed) }
    }

    @Test @MainActor func journalAndUndoFollowTheSamePlanAsTheEditorAndAutomaticRun() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(component: UUID().uuidString)
        let inbox = root.appending(component: "Inbox")
        try manager.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let stamp = try localDate(month: 10)
        for name in ["A.csv", "B.csv", "C.unknown"] {
            let source = inbox.appending(component: name)
            try Data(name.utf8).write(to: source)
            try manager.setAttributes([.modificationDate: stamp], ofItemAtPath: source.path)
        }
        var rule = Rule(name: "Monthly", extensions: ["csv", "unknown"], destination: "Reports")
        rule.renamePattern = "{month}-{kind}"
        var folder = try WatchedFolder.selected(path: inbox.path)
        folder.rules = [rule]
        var config = Configuration()
        config.folders = [folder]
        let store = try Store(directory: root, testing: true)
        try store.save(config)

        let review = try Engine.preview(folder)
        #expect(review.filter { $0.blockedReason != nil }.map(\.source.lastPathComponent) == ["B.csv", "C.unknown"])
        let arrivals = try Engine.preview(folder, only: ["A.csv", "B.csv", "C.unknown"])
        #expect(arrivals == review)
        let plan = try #require(arrivals.first)
        #expect(plan.blockedReason == nil)
        #expect(plan.displayDestination == "Reports/10-Spreadsheet.csv")
        #expect(!manager.fileExists(atPath: plan.destination.deletingLastPathComponent().path))

        let entry = try await store.move(plan, in: folder, batchID: UUID(), automatic: true)
        #expect(entry.error == nil)
        #expect(entry.destination == plan.displayDestination)
        #expect(try Data(contentsOf: plan.destination) == Data("A.csv".utf8))
        #expect(try store.history().first == entry)
        let restored = try await store.undo(entry.id, in: folder)
        #expect(restored.undoneAt != nil)
        #expect(!manager.fileExists(atPath: plan.destination.path))
        for name in ["A.csv", "B.csv", "C.unknown"] {
            #expect(try Data(contentsOf: inbox.appending(component: name)) == Data(name.utf8))
        }
    }
}
