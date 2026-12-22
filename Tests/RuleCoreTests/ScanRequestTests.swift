import CoreServices
import Foundation
import Testing
@testable import RuleCore
@testable import MacFileSystem

struct ScanRequestTests {
    private func events(_ paths: [String], flag: Int = kFSEventStreamEventFlagItemCreated) -> ScanRequest? {
        let flags = Array(repeating: FSEventStreamEventFlags(flag), count: paths.count)
        return flags.withUnsafeBufferPointer { ScanRequest.events(root: "/Inbox", paths: paths, flags: $0) }
    }

    @Test func onlyImmediateChildrenChangeTheInventory() {
        #expect(events(["/Inbox/a", "/Inbox/a", "/Inbox/archive/c", "/Inbox/b"]) == .items(["a", "b"]))
        #expect(events(["/Inbox/archive/c"]) == nil)
        #expect(events(["/Inbox-elsewhere/a"]) == .full)
        #expect(events(["/Inbox"]) == .full)
        #expect(events(["/Inbox/.."]) == .full)
        #expect(events(["/Inbox/partial.pdf.CRDOWNLOAD"]) == .full)
        for marker in SystemFileFilter.transferMarkers {
            #expect(events(["/Inbox/partial.pdf" + marker], flag: kFSEventStreamEventFlagItemRemoved) == .full)
        }
    }

    @Test func ambiguousEventsAlwaysRecoverTheWholeInventory() {
        for flag in [kFSEventStreamEventFlagMustScanSubDirs, kFSEventStreamEventFlagUserDropped,
                     kFSEventStreamEventFlagKernelDropped, kFSEventStreamEventFlagEventIdsWrapped,
                     kFSEventStreamEventFlagRootChanged, kFSEventStreamEventFlagMount,
                     kFSEventStreamEventFlagUnmount, kFSEventStreamEventFlagItemRenamed,
                     kFSEventStreamEventFlagItemIsHardlink, kFSEventStreamEventFlagItemIsLastHardlink] {
            #expect(events(["/Inbox/other", "/Inbox/a"], flag: flag) == .full)
        }
    }

    @Test func bufferedBatchesUnionPathsAndNeverDowngradeRecovery() async {
        let signals = ScanSignals()
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<100 {
                group.addTask { signals.send(.items(["file-\(i)"])) }
            }
        }
        #expect(signals.take() == .items(Set((0..<100).map { "file-\($0)" })))
        #expect(signals.take() == nil)
        signals.send(.items(["a"]))
        signals.send(.full)
        signals.send(.items(["b"]))
        #expect(signals.take() == .full)
        let limit = Set((0..<ScanRequest.limit).map(String.init))
        signals.send(.items(limit))
        signals.send(.items(["overflow"]))
        #expect(signals.take() == .full)
        signals.send(.items(limit.union(["overflow"])))
        #expect(signals.take() == .full)
        signals.finish()
    }

    @Test @MainActor func incrementalReadDistinguishesMissingBusyAndUnrelatedFiles() throws {
        let inbox = try WatchFixture()
        defer { try? inbox.cleanup() }
        for name in ["existing.pdf", "other.pdf", "busy.pdf", "busy.pdf.part"] { try inbox.write(name) }
        let root = try WatchRoot(folder: inbox.folder)
        let request = ScanRequest.items(["existing.pdf", "busy.pdf", "gone.pdf"])
        let items = try root.inventory(request)
        #expect(items.request == request)
        #expect(items.present == ["existing.pdf", "busy.pdf"])
        #expect(Set(items.ready.keys) == ["existing.pdf"])
        #expect(try root.inventory(.items(["../existing.pdf"])).request == .full)
        if try root.current("EXISTING.pdf") != nil {
            let ambiguous = try root.inventory(.items(["EXISTING.pdf"]))
            #expect(ambiguous.request == .full)
            #expect(ambiguous.ready["existing.pdf"] != nil)
        }
    }

    @Test @MainActor func separateArrivalsKeepEarlierStateAndBaselineIdentity() async throws {
        let inbox = try WatchFixture()
        defer { try? inbox.cleanup() }
        try inbox.write("protected.pdf")
        let watch = inbox.watcher
        try await watch.start(inbox.folder)
        try inbox.write("first.pdf")
        try await inbox.wait { !inbox.deliveries.isEmpty }
        try inbox.write("second.pdf")
        try await inbox.wait { inbox.deliveries.count == 2 }
        #expect(inbox.deliveries == [["first.pdf"], ["second.pdf"]])
        #expect(watch.isCurrent(folderID: inbox.folder.id, filename: "first.pdf"))
        let checkpoint = try #require(watch.checkpoint(folderID: inbox.folder.id))
        let files = try WatchRoot(folder: inbox.folder).snapshot()
        for (name, file) in files { #expect(checkpoint.contains(name, file)) }
    }

    @Test @MainActor func reconciliationSkipsOnlyUnchangedProtectedIdentities() throws {
        let inbox = try WatchFixture()
        defer { try? inbox.cleanup() }
        for name in ["old.pdf", "replace.pdf", "partial.pdf", "partial.pdf.part"] { try inbox.write(name) }
        let root = try WatchRoot(folder: inbox.folder)
        let origins = try root.initialOrigins()
        #expect(Set(origins.keys) == ["old.pdf", "replace.pdf"])

        try inbox.write("old.pdf", value: "in-place edit")
        try Data("replacement".utf8).write(to: inbox.directory.appending(component: "replace.pdf"), options: .atomic)
        try FileManager.default.removeItem(at: inbox.directory.appending(component: "partial.pdf.part"))
        let recovery = try root.inventory(skipping: origins)
        #expect(recovery.present == ["old.pdf", "replace.pdf", "partial.pdf"])
        #expect(Set(recovery.ready.keys) == ["replace.pdf", "partial.pdf"])
        #expect(try root.inventory().ready.count == 3)
    }
}
