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

// Modified for Folder Rules, 2026-12-19. Adapt Forel’s
// RelativeDateConditionTests to a simulated calendar and a live watcher.

import Foundation
@testable import RuleCore
import Testing

@Suite @MainActor struct WatchTimingTests {
    @MainActor private final class Clock {
        let start = Date(timeIntervalSince1970: 1_785_600_000.25)
        var now: Date
        var pulses = 0

        init() { now = start }

        func watcher(_ fixture: WatchFixture) -> ArrivalWatcher {
            ArrivalWatcher(now: { self.pulses += 1; return self.now },
                           reconciliationInterval: .milliseconds(120),
                           onArrival: { _, names in fixture.deliveries.append(names) },
                           onIssue: { _, issue in fixture.issues.append(issue) })
        }

        func write(_ name: String, in fixture: WatchFixture, seconds: TimeInterval = 0) throws {
            try fixture.write(name)
            try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(seconds)],
                                                  ofItemAtPath: fixture.directory.appending(component: name).path)
        }

        func advance(days: Int, seconds: TimeInterval = 0) throws {
            let date = try #require(Calendar.current.date(byAdding: .day, value: days, to: start))
            now = date.addingTimeInterval(seconds)
        }

        func waitForPulses(in fixture: WatchFixture) async throws {
            let count = pulses
            try await fixture.wait { self.pulses >= count + 4 }
        }
    }

    private func age(_ kind: Conditions.Age, days: Int = 7) -> Conditions {
        var filter = Conditions()
        filter.age = kind
        filter.days = String(days)
        return filter
    }

    @Test func sevenDayBoundaryNeedsNoFileEventAndRepeatedWakeOnlyMovesOnce() async throws {
        let fixture = try WatchFixture()
        let time = Clock()
        let watcher = time.watcher(fixture)
        var folder = fixture.folder
        defer { watcher.stop(folder.id); try? fixture.cleanup() }
        folder.rules[0].conditions = age(.older)
        try time.write("invoice.pdf", in: fixture)
        try time.write("ordinary.txt", in: fixture)
        try await watcher.start(folder, includingExisting: true)
        try await fixture.wait { !fixture.deliveries.isEmpty }
        #expect(try Engine.preview(folder, now: time.now).isEmpty)
        try time.advance(days: 7)
        try await time.waitForPulses(in: fixture)
        #expect(fixture.deliveries.count == 1)
        #expect(try Engine.preview(folder, now: time.now).isEmpty)
        try time.advance(days: 7, seconds: 1)
        try await fixture.wait { fixture.deliveries.count == 2 }
        #expect(fixture.deliveries.last == ["invoice.pdf"])
        let plans = try Engine.preview(folder, only: fixture.deliveries.last, now: time.now)
        try #require(plans.count == 1)
        try #require(watcher.isCurrent(folderID: folder.id, filename: "invoice.pdf"))
        try Engine.apply(plans[0])
        watcher.didMove(folderID: folder.id, names: ["invoice.pdf"])
        try time.advance(days: 30)
        try await time.waitForPulses(in: fixture)
        #expect(fixture.deliveries.count == 2)
        #expect(FileManager.default.fileExists(atPath: plans[0].destination.path))
    }

    @Test func ignoreExpiresOnceAndDisabledDateRulesDoNotWakeFiles() async throws {
        let fixture = try WatchFixture()
        let time = Clock()
        let watcher = time.watcher(fixture)
        var folder = fixture.folder
        defer { watcher.stop(folder.id); try? fixture.cleanup() }
        var ignore = Rule(name: "Recent", extensions: ["pdf"], destination: "")
        ignore.ignore = true
        ignore.conditions = age(.within)
        var disabled = Rule(name: "Disabled", extensions: ["txt"], destination: "Notes", enabled: false)
        disabled.conditions = age(.older)
        folder.rules.insert(contentsOf: [ignore, disabled], at: 0)
        try time.write("invoice.pdf", in: fixture)
        try time.write("ordinary.txt", in: fixture)
        try await watcher.start(folder, includingExisting: true)
        try await fixture.wait { !fixture.deliveries.isEmpty }
        #expect(try Engine.preview(folder, now: time.now).isEmpty)
        try time.advance(days: 8)
        try await fixture.wait { fixture.deliveries.count == 2 }
        #expect(fixture.deliveries.last == ["invoice.pdf"])
        #expect(try Engine.preview(folder, now: time.now).count == 1)
        try await time.waitForPulses(in: fixture)
        #expect(fixture.deliveries.count == 2)
        try time.advance(days: 3) // A backward clock adjustment restores the ignore.
        try await fixture.wait { fixture.deliveries.count == 3 }
        #expect(fixture.deliveries.last == ["invoice.pdf"])
        #expect(try Engine.preview(folder, now: time.now).isEmpty)
    }

    @Test func editedRulesAndCleanRelaunchKeepOldBaselineOutOfAgeChecks() async throws {
        let fixture = try WatchFixture()
        let time = Clock()
        let watcher = time.watcher(fixture)
        var folder = fixture.folder
        defer { watcher.stop(folder.id); try? fixture.cleanup() }
        folder.rules[0].conditions = age(.older, days: 30)
        try time.write("before.pdf", in: fixture)
        try await watcher.start(folder)
        try time.write("arrival.pdf", in: fixture)
        try await fixture.wait { !fixture.deliveries.isEmpty }
        folder.rules[0].conditions = age(.older)
        watcher.updateRules(folder)
        try await fixture.wait { fixture.deliveries.count == 2 }
        #expect(fixture.deliveries == [["arrival.pdf"], ["arrival.pdf"]])
        let saved = try #require(watcher.checkpoint(folderID: folder.id))
        watcher.stop(folder.id)
        try time.advance(days: 8)
        try await Task.sleep(for: .milliseconds(400))
        #expect(fixture.deliveries.count == 2)
        try await watcher.start(folder, restoring: saved)
        try await fixture.wait { fixture.deliveries.count == 3 }
        #expect(fixture.deliveries.last == ["arrival.pdf"])
        #expect(try Engine.preview(folder, only: fixture.deliveries.last, now: time.now).count == 1)
    }

    @Test func unobservedAndStillChangingPeersCannotDisplaceProtectedFiles() async throws {
        let fixture = try WatchFixture()
        let time = Clock()
        let watcher = time.watcher(fixture)
        var folder = fixture.folder
        defer { watcher.stop(folder.id); try? fixture.cleanup() }
        folder.rules[0].keepNewest = 1
        try time.write("baseline.pdf", in: fixture, seconds: -10)
        try await watcher.start(folder)
        try time.write("kept.pdf", in: fixture)
        try await fixture.wait { !fixture.deliveries.isEmpty }
        #expect(try Engine.preview(folder, only: fixture.deliveries.last, now: time.now).isEmpty)

        // A ranking scan can see a file before its arrival event is delivered.
        try time.write("incoming.pdf", in: fixture, seconds: 1)
        let early = try #require(try Engine.preview(folder, only: ["kept.pdf"], now: time.now).first)
        #expect(!watcher.isCurrent(early))
        try await Task.sleep(for: .milliseconds(600))
        try time.write("incoming.pdf", in: fixture, seconds: 2)
        let lastEdit = ContinuousClock.now
        try await fixture.wait { fixture.deliveries.count == 2 }
        #expect(lastEdit.duration(to: .now) >= .milliseconds(1500))
        #expect(fixture.deliveries.last == ["kept.pdf", "incoming.pdf"])
        let ready = try #require(try Engine.preview(folder, only: fixture.deliveries.last, now: time.now).first)
        #expect(ready.source.lastPathComponent == "kept.pdf")
        #expect(watcher.isCurrent(ready))

        // A file from the original baseline may influence the rank, while
        // remaining out of scope for automatic movement itself.
        try time.write("baseline.pdf", in: fixture, seconds: 3)
        let changed = try Engine.preview(folder, only: fixture.deliveries.last, now: time.now)
        try #require(changed.count == 2)
        #expect(!watcher.isCurrent(changed[0]))
        try await fixture.wait { fixture.deliveries.count == 3 }
        #expect(fixture.deliveries.last == ["kept.pdf", "incoming.pdf"])
        #expect(watcher.isCurrent(changed[0]))
    }

    @Test func rankingRechecksPriorArrivalsOnNewOrEditedFilesButSkipsUndoAndFailures() async throws {
        let fixture = try WatchFixture()
        let time = Clock()
        let watcher = time.watcher(fixture)
        var folder = fixture.folder
        defer { watcher.stop(folder.id); try? fixture.cleanup() }
        folder.rules[0].keepNewest = 1
        try time.write("before.pdf", in: fixture, seconds: -10)
        try await watcher.start(folder)
        try time.write("first.pdf", in: fixture)
        try time.write("returned.pdf", in: fixture, seconds: 1)
        try await fixture.wait { !fixture.deliveries.isEmpty }
        #expect(fixture.deliveries.last == ["first.pdf", "returned.pdf"])
        watcher.didRestore(folderID: folder.id, names: ["returned.pdf"])
        try time.write("second.pdf", in: fixture, seconds: 2)
        try await fixture.wait { fixture.deliveries.count == 2 }
        #expect(fixture.deliveries.last == ["first.pdf", "second.pdf"])
        let first = try Engine.preview(folder, only: fixture.deliveries.last, now: time.now)
        #expect(first.map(\.source.lastPathComponent) == ["first.pdf"])
        watcher.didFail(folderID: folder.id, names: ["first.pdf"])
        try time.write("third.pdf", in: fixture, seconds: 3)
        try await fixture.wait { fixture.deliveries.count == 3 }
        #expect(fixture.deliveries.last == ["second.pdf", "third.pdf"])
        try time.write("second.pdf", in: fixture, seconds: 4)
        try await fixture.wait { fixture.deliveries.count == 4 }
        #expect(fixture.deliveries.last == ["second.pdf", "third.pdf"])
        let edited = try Engine.preview(folder, only: fixture.deliveries.last, now: time.now)
        #expect(edited.map(\.source.lastPathComponent) == ["third.pdf"])
        try time.advance(days: 30)
        try await time.waitForPulses(in: fixture)
        #expect(fixture.deliveries.count == 4)
        folder.rules[0].keepNewest = 2
        watcher.updateRules(folder)
        try await fixture.wait { fixture.deliveries.count == 5 }
        #expect(fixture.deliveries.last == ["first.pdf", "second.pdf", "third.pdf"])
    }
}
