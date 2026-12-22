import Foundation
import Testing
@testable import RuleCore
@testable import MacFileSystem

@Suite struct ConditionTests {
    @Test func operatorsUseTheSelectedPartOfTheName() throws {
        let file = "Blue.Résumé.TXT"
        let comparisons: [(Conditions.NameOperator, String, Bool, Bool)] = [
            (.contains, ".txt", true, false),
            (.doesNotContain, ".TXT", false, true),
            (.startsWith, "BLUE.", true, true),
            (.startsWith, "Résumé", false, false),
            (.endsWith, "Résumé", false, true),
            (.endsWith, "Blue", false, false),
            (.isEqual, "blue.résumé", false, true),
            (.isNot, "BLUE.RÉSUMÉ.txt", false, true)
        ]
        for (mode, query, full, stem) in comparisons {
            var filter = Conditions()
            filter.nameOperator = mode
            try filter.validate(text: query)
            #expect(filter.matchesName(file, text: query) == full)
            filter.ignoreExtension = true
            #expect(filter.matchesName(file, text: query) == stem)
            #expect(!filter.hasFileFilter)
        }
    }

    @Test func matchingRespectsAccentsAndCanonicalEquivalence() {
        var filter = Conditions()
        let file = "Straße-Re\u{301}sume\u{301}.docx"
        #expect(filter.matchesName(file, text: "STRASSE"))
        #expect(!filter.matchesName(file, text: "Resume"))
        #expect(filter.matchesName(file, text: "résumé"))
        filter.matchCase = true
        #expect(!filter.matchesName(file, text: "résumé"))
        #expect(filter.matchesName(file, text: "Résumé"))
    }

    @Test func editingNameControlsCannotAccidentallyEnableABroadRule() throws {
        var rule = Rule(name: "Recordings", extensions: ["wav"], destination: "Audio")
        var filter = Conditions()
        try filter.validate(text: "")
        #expect(filter.matchesName("sound.wav", text: ""))
        #expect(filter.summary.isEmpty)
        #expect(throws: RuleError.self) { try filter.validate(text: "   ") }

        for mode in Conditions.NameOperator.allCases where mode != .contains {
            filter.nameOperator = mode
            rule.conditions = filter
            #expect(throws: RuleError.self) { try Engine.validate(rule) }
        }
        filter.nameOperator = .contains
        filter.matchCase = true
        #expect(throws: RuleError.self) { try filter.validate(text: "") }
        filter.matchCase = false
        filter.ignoreExtension = true
        #expect(throws: RuleError.self) { try filter.validate(text: "") }
    }

    @Test func onlyTheLastSuffixCanSupplyAKind() {
        let examples: [(String, Conditions.Kind)] = [
            ("raw.NEF", .image), ("holiday.MKV", .movie), ("lecture.opus", .audio),
            ("doc.PdF", .pdf), ("chapter.pages", .document), ("chapter.rtf", .text),
            ("receipts.tsv", .spreadsheet), ("demo.key", .presentation),
            ("codes.tar.zst", .archive), ("vm.sparseimage", .diskImage)
        ]
        #expect(Set(examples.map { $0.1 }) == Set(Conditions.Kind.allCases).subtracting([.any]))
        for (filename, kind) in examples {
            var filter = Conditions()
            filter.kind = kind
            #expect(filter.hasFileFilter)
            #expect(filter.matchesFile(name: filename, size: 0, modified: .distantPast))
            #expect(!filter.matchesFile(name: filename + ".xyzzy", size: 1, modified: .now))
        }
        for unknown in ["pdf", "camera.", ".jpeg", "installer.pkg", "data.xyzzy"] {
            #expect(Conditions.Kind.detect(unknown) == nil)
        }
    }

    @Test func sizesAreComparedAsWholeBinaryUnits() throws {
        let measurements: [(Conditions.Unit, Int64)] = [
            (.bytes, 1), (.kib, 1_024), (.mib, 1_048_576), (.gib, 1_073_741_824)
        ]
        for (unit, bytes) in measurements {
            var filter = Conditions()
            filter.unit = unit
            filter.amount = "2"
            let samples = [2 * bytes - 1, 2 * bytes, 2 * bytes + 1]
            for (index, mode) in [Conditions.SizeOperator.less, .equal, .greater].enumerated() {
                filter.sizeOperator = mode
                try filter.validate()
                let selected = samples.filter { filter.matchesFile(name: "Mix", size: $0, modified: .now) }
                #expect(selected == [samples[index]])
            }
        }
    }

    @Test func sizeValidationAndEvaluationAgreeAtTheIntegerLimit() throws {
        var filter = Conditions()
        filter.unit = .bytes
        filter.sizeOperator = .equal
        for size in [Int64.zero, Int64.max] {
            filter.amount = String(size)
            try filter.validate()
            #expect(filter.matchesFile(name: "Mix", size: size, modified: .now))
        }
        filter.unit = .gib
        filter.sizeOperator = .less
        for invalid in ["", "0.3", "+1", "4 ", "4M", "-1", "٣", "8589934592", "9223372036854775808"] {
            filter.amount = invalid
            #expect(throws: RuleError.self) { try filter.validate() }
            #expect(!filter.matchesFile(name: "Mix", size: 0, modified: .now))
        }
    }

    @Test func calendarWindowIncludesBothEndpointsButExcludesFutureWrites() throws {
        let now = Date(timeIntervalSince1970: 1_710_178_600)
        let boundary = try #require(Calendar.current.date(byAdding: .day, value: -7, to: now))
        let writes = [boundary.addingTimeInterval(-1), boundary, now, now.addingTimeInterval(1)]
        var filter = Conditions()
        filter.days = "7"
        filter.age = .within
        let recent = writes.filter { filter.matchesFile(name: "a", size: 12, modified: $0, now: now) }
        #expect(recent == [boundary, now])
        filter.age = .older
        let old = writes.filter { filter.matchesFile(name: "a", size: 12, modified: $0, now: now) }
        #expect(old == [writes[0]])
        #expect(filter.matchesFile(name: "a", size: 12, modified: boundary, now: now.addingTimeInterval(1)))

        for valid in ["1", "002", "36500"] {
            filter.days = valid
            try filter.validate()
        }
        for invalid in ["", " 1", "-3", "0", "30.1", "36501", "1e4"] {
            filter.days = invalid
            #expect(throws: RuleError.self) { try filter.validate() }
            #expect(!filter.matchesFile(name: "a", size: 12, modified: .distantPast, now: now))
        }
    }

    @Test func importedRulesKeepTheirCriteriaAndOlderRulesStillLoad() throws {
        let json = #"""
        {
          "nameOperator": "is not", "matchCase": true, "ignoreExtension": true,
          "kind": "Video", "sizeOperator": "Smaller than", "amount": "9",
          "unit": "GiB", "age": "Older than", "days": "12"
        }
        """#
        let saved = try JSONDecoder().decode(Conditions.self, from: Data(json.utf8))
        #expect(saved.summary == "Match case · Ignore extension · Video · Smaller than 9 GiB · Modified older than 12 days")
        var rule = Rule(name: "Outtakes", extensions: [], contains: "Final", destination: "Cut")
        rule.conditions = saved
        let plain = Rule(name: "Notes", extensions: ["md"], destination: "Notes")
        var configuration = Configuration()
        configuration.folders = [WatchedFolder(path: "/media", rules: [rule, plain])]
        let exported = try Backup(configuration).encoded()
        let imported = try Backup.decode(exported).rules(forIndex: 0)
        #expect(imported.map(\.conditions) == [saved, nil])
        #expect(imported.allSatisfy { !$0.enabled })
    }

    @Test func fullAndArrivalScansAgreeWhenEachRejectedFileFailsOneCriterion() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(component: UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        var folder = try WatchedFolder.selected(path: root.path)
        var rule = Rule(name: "Camera", extensions: [], contains: "IMG-", destination: "Selects")
        var criteria = Conditions()
        criteria.kind = .image
        criteria.nameOperator = .startsWith
        criteria.matchCase = true
        criteria.unit = .bytes
        criteria.sizeOperator = .equal
        criteria.amount = "2"
        criteria.age = .older
        criteria.days = "3"
        rule.conditions = criteria
        folder.rules = [rule]
        let clock = Date(timeIntervalSince1970: 1_757_034_100)
        let old = clock.addingTimeInterval(-400_000)
        let files = [
            ("IMG-A.JPG", 2, old), ("img-B.JPG", 2, old), ("IMG-C.txt", 2, old),
            ("IMG-D.JPG", 1, old), ("IMG-E.JPG", 2, clock)
        ]
        for (name, bytes, modified) in files {
            let url = root.appending(component: name)
            try Data(repeating: 42, count: bytes).write(to: url)
            try fm.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
        let all = try Engine.preview(folder, now: clock)
        #expect(all.map(\.source.lastPathComponent) == ["IMG-A.JPG"])
        let arrivals = try Engine.preview(folder, only: Set(files.map { $0.0 }), now: clock)
        #expect(arrivals == all)
        #expect(try Engine.preview(folder, only: ["IMG-E.JPG"], now: clock).isEmpty)
    }
}
