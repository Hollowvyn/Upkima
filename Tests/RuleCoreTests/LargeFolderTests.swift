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

// Modified for Folder Rules, 2026-12-19. Scale Forel's WatcherCoordinator
// rescan and partial-download fixtures to a live burst of files, using the
// same preview and journaled move APIs as the application.

import Darwin
import Foundation
import RuleCore
import Testing

@Suite struct LargeFolderTests {
    private struct Fixture: Sendable {
        let root: URL
        var inbox: URL { root.appending(component: "Inbox") }
        var filed: URL { inbox.appending(component: "Filed") }
        var nested: URL { inbox.appending(path: "Nested/deep.pdf") }
        let eligible = Set((0..<512).map { "receipt-\($0).pdf" })
        let conflicts = Set((0..<12).map { "taken-\($0).pdf" })
        let noise = Set((0..<9450).map { "notes-\($0).txt" })
        let downloads = Set((0..<12).flatMap { ["partial-\($0).pdf", "partial-\($0).pdf.part"] })

        func populate() throws -> WatchedFolder {
            try FileManager.default.createDirectory(at: filed, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: nested.deletingLastPathComponent(), withIntermediateDirectories: false)
            try Data("untouched".utf8).write(to: nested)
            for name in noise { try Data().write(to: inbox.appending(component: name)) }
            for name in conflicts { try Data("original".utf8).write(to: filed.appending(component: name)) }
            var folder = try WatchedFolder.selected(path: inbox.path)
            folder.rules = [Rule(name: "File receipts", extensions: ["pdf"], destination: "Filed")]
            folder.watching = true
            return folder
        }

        func burst() throws {
            for name in downloads.sorted(by: >) { try Data().write(to: inbox.appending(component: name)) }
            for name in eligible.union(conflicts).sorted() {
                try Data("new".utf8).write(to: inbox.appending(component: name))
            }
            let count = try FileManager.default.contentsOfDirectory(atPath: inbox.path).count
            try #require(count == 10_000)
        }

        func verify() throws {
            let source = try Set(FileManager.default.contentsOfDirectory(atPath: inbox.path))
            let destination = try Set(FileManager.default.contentsOfDirectory(atPath: filed.path))
            #expect(source == noise.union(downloads).union(conflicts).union(["Nested", "Filed"]))
            #expect(destination == eligible.union(conflicts))
            #expect(try Data(contentsOf: nested) == Data("untouched".utf8))
            for name in conflicts {
                #expect(try Data(contentsOf: filed.appending(component: name)) == Data("original".utf8))
                #expect(try Data(contentsOf: inbox.appending(component: name)) == Data("new".utf8))
            }
        }
    }

    private func withFixture(_ run: @MainActor @Sendable (Fixture) async throws -> Void) async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.resolvingSymlinksInPath()
            .appending(component: UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            do { try manager.removeItem(at: root) }
            catch { Issue.record("Failed to remove the temporary fixture: \(error)") }
            #expect(!manager.fileExists(atPath: root.path))
        }
        try await run(Fixture(root: root))
    }

    @Test func cleanupAlsoRunsWhenFixtureFails() async throws {
        enum Aborted: Error { case simulated }
        do {
            try await withFixture { fixture in
                try Data().write(to: fixture.root.appending(component: "partial.pdf.part"))
                throw Aborted.simulated
            }
            Issue.record("Expected a simulated failure")
        } catch Aborted.simulated {}
    }

    /// Report times instead of imposing a machine-specific latency limit.
    /// Run this suite alone for a process peak RSS without other concurrent tests.
    @Test func tenThousandEntryBurst() async throws {
        try await withFixture { fixture in
            let folder = try await Task.detached { try fixture.populate() }.value
            let store = try Store(directory: fixture.root.appending(component: "TestData"), testing: true)
            var config = Configuration()
            config.folders = [folder]
            try store.save(config)
            var arrivals = Set<String>()
            let watcher = ArrivalWatcher(onArrival: { id, names in
                #expect(id == folder.id)
                #expect(arrivals.isDisjoint(with: names))
                arrivals.formUnion(names)
            }, onIssue: { _, message in Issue.record("Watcher failed: \(message)") })
            defer { watcher.stop(folder.id) }

            // A tiny main-actor task must make progress while directory scans
            // and individual filesystem operations are in flight.
            var beats = 0
            var longestGap = Duration.zero
            let pulse = Task { @MainActor in
                var previous = ContinuousClock.now
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
                    let time = ContinuousClock.now
                    longestGap = max(longestGap, time - previous)
                    previous = time
                    beats += 1
                }
            }
            defer { pulse.cancel() }
            let initial = ContinuousClock.now
            try await watcher.start(folder)
            let start = ContinuousClock.now
            #expect(beats > 0)
            try await Task.detached { try fixture.burst() }.value
            let previewStart = ContinuousClock.now
            let before = beats
            let manual = try await Task.detached { try Engine.preview(folder) }.value
            let previewTime = ContinuousClock.now - previewStart
            #expect(beats > before)
            #expect(manual.count == 524)
            #expect(manual.filter { $0.blockedReason != nil }.count == 12)

            let expected = fixture.eligible.union(fixture.conflicts)
            let deadline = ContinuousClock.now + .seconds(30)
            while arrivals.count < expected.count && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            try #require(arrivals == expected)
            let automatic = try await Task.detached { [arrivals] in
                try Engine.preview(folder, only: arrivals)
            }.value
            try #require(automatic == manual)
            let batch = UUID()
            var moved = Set<String>()
            var skipped = Set<String>()
            for plan in automatic {
                try #require(watcher.isCurrent(folderID: folder.id, filename: plan.source.lastPathComponent))
                let result = try await store.move(plan, in: folder, batchID: batch, automatic: true)
                if result.error == nil { moved.insert(result.source) }
                else { skipped.insert(result.source) }
            }
            watcher.didMove(folderID: folder.id, names: moved)
            let burstTime = ContinuousClock.now - start
            #expect(moved == fixture.eligible)
            #expect(skipped == fixture.conflicts)
            let history = try store.history()
            #expect(history.count == 500)
            #expect(history.allSatisfy { $0.batchID == batch && $0.automatic == true })
            #expect(history.filter { $0.error != nil }.count == 12)
            try await Task.detached { try fixture.verify() }.value

            var usage = rusage()
            try #require(getrusage(RUSAGE_SELF, &usage) == 0)
            print("10,000 entries, \(moved.count) moved, \(skipped.count) conflicts, \(10_000 - manual.count) ignored")
            print("Baseline \(start - initial), preview \(previewTime), live burst through last move \(burstTime)")
            print("Process peak RSS \(usage.ru_maxrss) bytes, \(beats) main-actor pulses, longest gap \(longestGap)")
        }
    }
}
