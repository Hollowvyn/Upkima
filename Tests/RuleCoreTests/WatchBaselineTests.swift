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

// Modified for Folder Rules, 2026-12-19. Adapt Forel's CatchUpTests
// to identity-based checkpoints instead of a wall-clock cutoff.

import Foundation
@testable import RuleCore
import Testing

@Suite @MainActor struct WatchBaselineTests {
    @Test func catchesMissedArrivalsAndReplacementsWithoutReplayingExistingFiles() async throws {
        let fixture = try WatchFixture()
        defer { try? fixture.cleanup() }
        let folder = fixture.folder
        let watcher = fixture.watcher
        let old = "confidential-Café.pdf"
        try fixture.write(old)
        try fixture.write("same.pdf")
        try fixture.write("replace.pdf")
        try await watcher.start(folder)
        let first = try #require(watcher.checkpoint(folderID: folder.id))
        #expect(!first.overflow)
        watcher.stop(folder.id)
        #expect(watcher.checkpoint(folderID: folder.id) == nil)

        let encoded = try JSONEncoder().encode(first)
        let record = String(decoding: encoded, as: UTF8.self)
        #expect(!record.contains("confidential"))
        #expect(!record.contains(folder.path))
        let restored = try JSONDecoder().decode(WatchBaseline.self, from: encoded)
        #expect(first == restored)
        let directory = try Directory(folder.path)
        let file = try #require(try directory.readyFile(old))
        #expect(restored.contains(old.decomposedStringWithCanonicalMapping, file))
        try fixture.write(old, value: "in-place edit")
        try Data("new download".utf8).write(to: fixture.directory.appending(component: "replace.pdf"), options: .atomic)
        try fixture.write("offline.pdf")
        let start = ContinuousClock.now
        try await watcher.start(folder, restoring: restored)
        try await fixture.wait { !fixture.deliveries.isEmpty }
        #expect(start.duration(to: .now) >= .milliseconds(1500))
        #expect(fixture.deliveries == [["offline.pdf", "replace.pdf"]])
        let arrivals = try #require(fixture.deliveries.first)
        for plan in try Engine.preview(folder, only: arrivals) {
            try Engine.apply(plan)
            watcher.didMove(folderID: folder.id, names: [plan.source.lastPathComponent])
        }
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)) == [old, "same.pdf", "Receipts"])
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path + "/Receipts")) ==
            ["paid-offline.pdf", "paid-replace.pdf"])
    }

    @Test func quitLeavesUnsettledAndQueuedFilesEligibleAndRemembersUndo() async throws {
        let fixture = try WatchFixture()
        defer { try? fixture.cleanup() }
        let folder = fixture.folder
        let watcher = fixture.watcher
        try await watcher.start(folder)
        try fixture.write("returned.pdf")
        try fixture.write("queued.pdf")
        try fixture.write("handled.txt")
        let expected: Set<String> = ["returned.pdf", "queued.pdf", "handled.txt"]
        try await fixture.wait { Set(fixture.deliveries.flatMap { $0 }) == expected }
        let plan = try #require(try Engine.preview(folder, only: ["returned.pdf"]).first)
        let receipt = try Engine.perform(Engine.prepare(plan))
        watcher.didMove(folderID: folder.id, names: ["returned.pdf"])
        try Engine.undo(receipt)
        watcher.didRestore(folderID: folder.id, names: ["returned.pdf"])
        try fixture.write("unsettled.pdf")
        try await Task.sleep(for: .milliseconds(600))
        let checkpoint = try #require(watcher.checkpoint(folderID: folder.id, excluding: ["queued.pdf"]))
        watcher.stop(folder.id)
        fixture.deliveries.removeAll()
        try await watcher.start(folder, restoring: checkpoint)
        try await fixture.wait { !fixture.deliveries.isEmpty }
        #expect(fixture.deliveries == [["queued.pdf", "unsettled.pdf"]])
        let second = try #require(watcher.checkpoint(folderID: folder.id))
        watcher.stop(folder.id)
        fixture.deliveries.removeAll()
        try fixture.write("more.pdf")
        try await watcher.start(folder, restoring: second)
        try await fixture.wait { !fixture.deliveries.isEmpty }
        #expect(fixture.deliveries == [["more.pdf"]])
    }

    @Test func overflowDropsTheWholeBaselineAndStartsFresh() async throws {
        let fixture = try WatchFixture()
        defer { try? fixture.cleanup() }
        let folder = fixture.folder
        try fixture.write("existing.pdf")
        let directory = try Directory(folder.path)
        let file = try #require(try directory.readyFile("existing.pdf"))
        let stamp = directory.stamp
        let overflow = await Task.detached {
            var names = Dictionary(uniqueKeysWithValues: (0..<10_000).map { ("old-\($0).pdf", file) })
            let full = WatchBaseline(folderID: folder.id, stamp: stamp, observed: names)
            #expect(!full.overflow)
            #expect(full.contains("old-9999.pdf", file))
            #expect(!full.applies(to: UUID(), stamp: stamp))
            let another = FolderStamp(inode: stamp.inode, seconds: stamp.seconds + 1, nanos: stamp.nanos)
            #expect(!full.applies(to: folder.id, stamp: another))
            names["another.pdf"] = file
            let overflow = WatchBaseline(folderID: folder.id, stamp: stamp, observed: names)
            #expect(overflow.overflow)
            #expect(!overflow.contains("old-9999.pdf", file))
            return overflow
        }.value
        #expect(try JSONEncoder().encode(overflow).count < 512)
        try await fixture.watcher.start(folder, restoring: overflow)
        try fixture.write("new.pdf")
        try await fixture.wait { !fixture.deliveries.isEmpty }
        #expect(fixture.deliveries == [["new.pdf"]])
    }

    @Test func explicitlyIncludingExistingFilesIgnoresCheckpoint() async throws {
        let fixture = try WatchFixture()
        defer { try? fixture.cleanup() }
        let folder = fixture.folder
        try fixture.write("existing.pdf")
        try await fixture.watcher.start(folder)
        let checkpoint = try #require(fixture.watcher.checkpoint(folderID: folder.id))
        try await fixture.watcher.start(folder, includingExisting: true, restoring: checkpoint)
        #expect(fixture.watcher.checkpoint(folderID: folder.id) == nil)
        try await fixture.wait { !fixture.deliveries.isEmpty }
        #expect(fixture.deliveries == [["existing.pdf"]])
    }
}
