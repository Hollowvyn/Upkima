import Foundation
import RuleCore
import Testing
@testable import MacFileSystem

struct TransferWaitTests {
    @Test func repeatedChunksExtendTheQuietPeriodFromTheLastChange() {
        let start = SuspendingClock.now
        let first = TransferWait(at: start, empty: false, previous: nil)
        let second = TransferWait(at: start + .seconds(4), empty: false, previous: first)
        let third = TransferWait(at: start + .seconds(11), empty: false, previous: second)
        #expect(first.deadline == start + .seconds(5))
        #expect(second.deadline == start + .seconds(12))
        #expect(third.deadline == start + .seconds(41))
        #expect(TransferWait(at: start, empty: true, previous: nil).seconds == 8)
    }

    @Test @MainActor func wakeRechecksPendingArrivalsAndTransfersWithoutReplaying() async throws {
        let f = try WatchFixture()
        defer { try? f.cleanup() }
        try await f.watcher.start(f.folder)
        let id = f.folder.id
        try f.write("ready.pdf")
        try f.write("loading.pdf", value: "first")
        try await f.wait { f.watcher.pendingTransfers(in: id).count == 2 }
        let before = f.watcher.health(id)?.scans ?? 0
        f.watcher.reconcileAfterWake()
        try await f.wait { (f.watcher.health(id)?.scans ?? 0) > before }
        #expect(f.deliveries.isEmpty)
        try f.write("loading.pdf", value: "complete")
        f.watcher.reconcileAfterWake()
        try await f.wait { f.watcher.pendingTransfers(in: id)["loading.pdf"] == 8 }
        try await f.wait { f.deliveries.flatMap { $0 }.count == 2 }
        f.watcher.reconcileAfterWake()
        try await Task.sleep(for: .milliseconds(400))
        #expect(f.deliveries.flatMap { $0 }.sorted() == ["loading.pdf", "ready.pdf"])
        #expect(f.issues.isEmpty)
    }

    @Test @MainActor func unmarkedChunksWithALongGapDeliverOnlyTheFinalFile() async throws {
        let f = try WatchFixture()
        defer { try? f.cleanup() }
        try await f.watcher.start(f.folder)
        let name = "slow.pdf"
        try f.write(name, value: "first")
        try await f.wait { f.watcher.pendingTransfers(in: f.folder.id)[name] == 5 }
        try await Task.sleep(for: .seconds(3))
        #expect(f.deliveries.isEmpty)
        let writer = try FileHandle(forWritingTo: f.directory.appending(component: name))
        try writer.seekToEnd()
        try writer.write(contentsOf: Data("-second".utf8))
        try writer.close()
        try await f.wait { f.watcher.pendingTransfers(in: f.folder.id)[name] == 8 }
        let waiting = f.watcher.pendingTransfers(in: f.folder.id)
        let held = try Engine.review(f.folder).holdingTransfers(waiting)
        #expect(held.plans.first?.blockedReason?.contains("8 seconds") == true)
        try await Task.sleep(for: .seconds(4))
        #expect(f.deliveries.isEmpty)
        try await f.wait { !f.deliveries.isEmpty }
        #expect(f.watcher.pendingTransfers(in: f.folder.id).isEmpty)
        #expect(f.deliveries == [[name]])
        let plan = try #require(try Engine.preview(f.folder).first)
        #expect(f.watcher.isCurrent(plan))
        _ = try Engine.perform(Engine.prepare(plan, in: f.folder))
        #expect(try Data(contentsOf: plan.destination) == Data("first-second".utf8))
    }

    @Test @MainActor func placeholderWithSidecarAndBrowserFinalRename() async throws {
        let f = try WatchFixture()
        defer { try? f.cleanup() }
        try await f.watcher.start(f.folder)
        try f.write("reserved.pdf.part")
        try f.write("reserved.pdf", value: "")
        try f.write("browser.pdf.crdownload")
        let preview = try Engine.review(f.folder)
        #expect(preview.plans.isEmpty)
        #expect(preview.unmatched.contains { $0.name == "reserved.pdf" && $0.reason.contains("busy") })
        let browser = f.directory.appending(component: "browser.pdf")
        try FileManager.default.moveItem(at: browser.appendingPathExtension("crdownload"), to: browser)
        try await f.wait { !f.deliveries.isEmpty }
        #expect(f.deliveries == [["browser.pdf"]])
        #expect(!f.watcher.isCurrent(folderID: f.folder.id, filename: "reserved.pdf"))
    }
}
