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

// Modified for Folder Rules, 2026-12-19. Adapted Forel's RuleMatchPreviewTests
// for first-match ordering, the production move planner and Swift cancellation.

import Foundation
import Testing
@testable import RuleCore

private final class DraftFolder {
    let url = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    let folder: WatchedFolder
    let rule = Rule(name: "File PDFs", extensions: ["pdf"], destination: "Archive", enabled: false)

    init(_ names: [String]) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        folder = try WatchedFolder.selected(path: url.path)
        for name in names { try Data(name.utf8).write(to: url.appending(component: name)) }
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

@Suite struct DraftPreviewTests {
    @Test func retentionCountsKeptFilesEvenWhenNothingWouldMove() throws {
        let fixture = try DraftFolder(["one.pdf", "two.pdf", "other.txt"])
        var draft = fixture.rule
        draft.keepNewest = 20
        let summary = try DraftPreview.scan(folder: fixture.folder, rule: draft, limit: 1)
        #expect(summary.isComplete && summary.protectedCount == 2 && summary.total == 0)
        draft.keepNewest = 1
        let smaller = try DraftPreview.scan(folder: fixture.folder, rule: draft)
        #expect(smaller.protectedCount == 1 && smaller.total == 1)
    }

    @Test func countsMatchesOfAnUnsavedDisabledRuleWithoutTouchingFiles() throws {
        let names = ["a.pdf", "b.txt", "c.PDF"]
        let fixture = try DraftFolder(names)
        let summary = try DraftPreview.scan(folder: fixture.folder, rule: fixture.rule)
        #expect(summary.isComplete)
        #expect(summary.checked == 3)
        #expect(summary.total == 2)
        #expect(summary.matches.map(\.name) == ["a.pdf", "c.PDF"])
        #expect(summary.matches.map(\.destination) == ["Archive/a.pdf", "Archive/c.PDF"])
        #expect(summary.matches.allSatisfy { $0.blockedReason == nil })
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.url.path).sorted() == names)
        #expect(!fixture.rule.enabled)
        #expect(fixture.folder.rules.isEmpty)
        #expect(!fixture.folder.watching)
    }

    @Test func replacingInPlacePreservesEarlierAndLaterRulesAndMatchesSavedPreview() throws {
        let fixture = try DraftFolder(["a.pdf", "b.pdf", "c.pdf"])
        var folder = fixture.folder
        let earlier = Rule(name: "First", extensions: ["pdf"], contains: "a.", destination: "Priority")
        let later = Rule(name: "Last", extensions: ["pdf"], destination: "Unsorted")
        folder.rules = [earlier, fixture.rule, later]
        var draft = fixture.rule
        draft.renamePattern = "Sorted-{name}"
        let sample = try DraftPreview.scan(folder: folder, rule: draft)
        #expect(sample.matches.map(\.name) == ["b.pdf", "c.pdf"])
        #expect(folder.rules[1] == fixture.rule)

        draft.enabled = true
        folder.rules[1] = draft
        let saved = try Engine.preview(folder).filter { $0.ruleID == draft.id }
        #expect(sample.matches.map(\.destination) == saved.map(\.displayDestination))
        #expect(sample.matches.map(\.blockedReason) == saved.map(\.blockedReason))
        #expect(sample.matches.map(\.destination) == ["Archive/Sorted-b.pdf", "Archive/Sorted-c.pdf"])
    }

    @Test func newRuleRespectsEarlierReservationsAndShowsBlockedReasons() throws {
        let fixture = try DraftFolder(["a.pdf", "b.pdf"])
        var earlier = Rule(name: "First", extensions: ["pdf"], contains: "a.", destination: "Archive")
        earlier.renamePattern = "same"
        var draft = fixture.rule
        draft.renamePattern = "same"
        var folder = fixture.folder
        folder.rules = [earlier]
        let sample = try DraftPreview.scan(folder: folder, rule: draft)
        #expect(sample.total == 1)
        let row = try #require(sample.matches.first)
        #expect(row.name == "b.pdf")
        #expect(row.destination == "Archive/same.pdf")
        #expect(row.blockedReason != nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.url.appending(component: "Archive").path))
    }

    @Test func emptyFolderAndNonmatchingFolderHaveDifferentCounts() throws {
        let fixture = try DraftFolder([])
        let empty = try DraftPreview.scan(folder: fixture.folder, rule: fixture.rule)
        #expect(empty.checked == 0)
        #expect(empty.total == 0)
        #expect(empty.isComplete)
        try Data("x".utf8).write(to: fixture.url.appending(component: "a.txt"))
        let other = try DraftPreview.scan(folder: fixture.folder, rule: fixture.rule)
        #expect(other.checked == 1)
        #expect(other.total == 0)
        #expect(other.matches.isEmpty)
    }

    @Test func invalidDraftAndUnselectedDestinationAreNotReportedAsNoMatches() throws {
        let fixture = try DraftFolder(["a.pdf"])
        var rule = fixture.rule
        rule.extensions = [".pdf"]
        #expect(throws: RuleError.self) { try DraftPreview.scan(folder: fixture.folder, rule: rule) }
        rule = fixture.rule
        rule.needsDestination = true
        #expect(throws: RuleError.self) { try DraftPreview.scan(folder: fixture.folder, rule: rule) }
    }

    @Test func scanLimitAndVisibleRowsAreIndependentlyBounded() throws {
        let fixture = try DraftFolder((0..<30).map { String(format: "%02d.pdf", $0) })
        let limited = try DraftPreview.scan(folder: fixture.folder, rule: fixture.rule, limit: 10, keep: 4)
        #expect(!limited.isComplete)
        #expect(limited.checked == 10)
        #expect(limited.total == 10)
        #expect(limited.matches.count == 4)
        let exact = try DraftPreview.scan(folder: fixture.folder, rule: fixture.rule, limit: 30, keep: 4)
        #expect(exact.isComplete)
        #expect(exact.total == 30)
        #expect(exact.matches.map(\.name) == ["00.pdf", "01.pdf", "02.pdf", "03.pdf"])
    }

    @Test func rapidEditsCancelOldRequestsAndOnlyTheLatestDraftProducesRows() async throws {
        let fixture = try DraftFolder(["a.pdf", "b.pdf"])
        let folder = fixture.folder
        let original = fixture.rule
        let stale = Task { try await DraftPreview.load(folder: folder, rule: original) }
        stale.cancel()
        var latest = original
        latest.contains = "b."
        latest.prefix = "Final-"
        let result = try await DraftPreview.load(folder: folder, rule: latest)
        #expect(result.matches.map(\.destination) == ["Archive/Final-b.pdf"])
        guard case .failure(let error) = await stale.result else {
            Issue.record("Superseded draft returned a result")
            return
        }
        #expect(error is CancellationError)
    }
}
