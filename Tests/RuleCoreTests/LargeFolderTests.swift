import Darwin
import Foundation
import Testing
@testable import RuleCore
@testable import MacFileSystem

@Suite @MainActor
struct LargeFolderTests {
    private func withInbox(_ work: (WatchFixture) async throws -> Void) async throws {
        let inbox = try WatchFixture()
        do {
            try await work(inbox)
        } catch {
            try inbox.cleanup()
            throw error
        }
        try inbox.cleanup()
    }

    @Test func removesTemporaryTreeOnInterruption() async throws {
        var location: URL?
        do {
            try await withInbox { inbox in
                location = inbox.directory
                try inbox.write("interrupted.pdf")
                try await inbox.watcher.start(inbox.folder)
                throw CancellationError()
            }
            Issue.record("Expected a cancelled run")
        } catch is CancellationError {}
        let path = try #require(location?.path)
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func tenThousandEntryBurst() async throws {
        let started = ContinuousClock.now
        try await withInbox { inbox in
            let root = inbox.directory
            let folder = inbox.folder
            let arrivals = (0..<524).map { "order-\($0).pdf" }
            let occupied = Set(arrivals.prefix(12))
            let archive = root.appending(component: "Receipts", directoryHint: .isDirectory)
            try await Task.detached {
                try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: false)
                for name in occupied {
                    try Data("reserved".utf8).write(to: archive.appending(component: "paid-" + name))
                }
                // The archive directory and 524 arrivals complete the 10,000 entries.
                for index in 0..<9_475 {
                    try Data().write(to: root.appending(component: "baseline-\(index).pdf"))
                }
            }.value

            let prepared = ContinuousClock.now
            try await inbox.watcher.start(folder)
            let activated = ContinuousClock.now
            try await Task.detached {
                for name in arrivals {
                    try Data(name.utf8).write(to: root.appending(component: name))
                }
            }.value

            let timeout = activated + .seconds(45)
            while inbox.deliveries.reduce(0, { $0 + $1.count }) < arrivals.count &&
                    inbox.issues.isEmpty && ContinuousClock.now < timeout {
                try await Task.sleep(for: .milliseconds(100))
            }
            let settled = ContinuousClock.now
            let delivered = inbox.deliveries.flatMap(Array.init)
            try #require(inbox.issues.isEmpty)
            try #require(delivered.count == arrivals.count)
            try #require(Set(delivered) == Set(arrivals))
            let plans = try await Task.detached {
                let entries = try FileManager.default.contentsOfDirectory(atPath: root.path)
                try #require(entries.count == 10_000)
                return try Engine.preview(folder, only: Set(delivered))
            }.value
            let blocked = plans.filter { $0.blockedReason != nil }
            let moves = plans.filter { $0.blockedReason == nil }
            try #require(Set(blocked.map(\.source.lastPathComponent)) == occupied)
            try #require(moves.count == 512)
            try #require(moves.allSatisfy { inbox.watcher.isCurrent($0) })
            try await Task.detached {
                for plan in moves { try Engine.apply(plan) }
                let remaining = try FileManager.default.contentsOfDirectory(atPath: root.path)
                #expect(remaining.count == 9_475 + 1 + 12)
                for name in arrivals {
                    let output = archive.appending(component: "paid-" + name)
                    let source = root.appending(component: name)
                    let reserved = occupied.contains(name)
                    #expect(try Data(contentsOf: output) == Data((reserved ? "reserved" : name).utf8))
                    #expect(FileManager.default.fileExists(atPath: source.path) == reserved)
                    if reserved { #expect(try Data(contentsOf: source) == Data(name.utf8)) }
                }
            }.value
            inbox.watcher.didMove(folderID: folder.id, names: Set(arrivals).subtracting(occupied))
            inbox.watcher.didFail(folderID: folder.id, names: occupied)
            var usage = rusage()
            try #require(getrusage(RUSAGE_SELF, &usage) == 0)
            print("10,000 entries | setup \(started.duration(to: prepared)) | start \(prepared.duration(to: activated))" +
                  " | deliver \(activated.duration(to: settled)) | 512 moves, 12 blocked \(settled.duration(to: .now))" +
                  " | peak RSS \(usage.ru_maxrss / 1_048_576) MiB")
        }
    }
}
