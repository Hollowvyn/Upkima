import Foundation
import Testing
@testable import RuleCore
@testable import MacFileSystem

@Suite @MainActor
struct WatchBaselineTests {
    @Test func immediateQuitAfterUndoDoesNotDependOnAnEvent() async throws {
        let inbox = try WatchFixture()
        defer { try? inbox.cleanup() }
        let watch = inbox.watcher
        let folder = inbox.folder
        try await watch.start(folder)
        let name = "just-restored.pdf"
        try inbox.write(name)
        watch.didRestore(folderID: folder.id, names: [name])
        let checkpoint = try #require(watch.checkpoint(folderID: folder.id))
        let file = try #require(try WatchRoot(folder: folder).current(name))
        #expect(checkpoint.contains(name, file))
    }

    @Test func cleanQuitReconcilesVersionsWithoutForgettingUndo() async throws {
        let inbox = try WatchFixture()
        defer { try? inbox.cleanup() }
        let id = inbox.folder.id
        let watch = inbox.watcher
        let previous = ["edited.pdf", "replaced.pdf"]
        for name in previous { try inbox.write(name) }
        try await watch.start(inbox.folder)

        let handled = ["processed.pdf", "undo.pdf", "queued.pdf"]
        for name in handled { try inbox.write(name) }
        try await inbox.wait { Set(inbox.deliveries.joined()) == Set(handled) }
        watch.didRestore(folderID: id, names: ["undo.pdf"])
        try inbox.write("unsettled.pdf")
        watch.rescan(folderID: id)
        try await Task.sleep(for: .milliseconds(300))
        let saved = try #require(watch.checkpoint(folderID: id, excluding: ["queued.pdf"]))
        let bytes = try JSONEncoder().encode(saved)
        #expect(!String(decoding: bytes, as: UTF8.self).contains("edited.pdf"))
        watch.stop(id)

        try inbox.write("edited.pdf", value: "existing identity, refreshed contents")
        try Data("new identity".utf8).write(to: inbox.directory.appending(component: "replaced.pdf"), options: .atomic)
        try inbox.write("offline.pdf")
        try inbox.write("undo.pdf", value: "an edit after undo")
        inbox.deliveries.removeAll()
        let checkpoint = try JSONDecoder().decode(WatchBaseline.self, from: bytes)
        try await watch.start(inbox.folder, restoring: checkpoint)
        let catchUp = watch.catchUp(folderID: id)
        let expected: Set<String> = ["replaced.pdf", "offline.pdf", "unsettled.pdf", "queued.pdf"]
        #expect(Set(catchUp.keys) == expected)
        try await inbox.wait { !inbox.deliveries.isEmpty }
        #expect(inbox.deliveries == [expected])
        #expect(watch.delivery(folderID: id, names: expected) == catchUp)
    }

    @Test func aRestartWithoutCheckpointResumesOnlyExactUnexcludedArrivals() async throws {
        let inbox = try WatchFixture()
        defer { try? inbox.cleanup() }
        let folder = inbox.folder
        let watcher = inbox.watcher
        let root = try WatchRoot(folder: folder)
        for name in ["resume.pdf", "replace.pdf", "edited.pdf", "missing.pdf", "busy.pdf",
                     "restore.pdf", "failure.pdf", "unknown.pdf"] {
            try inbox.write(name)
        }
        let resumed = try root.snapshot().filter { $0.key != "unknown.pdf" }
        let restored = try #require(try WatchExclusion.capture(folder, filename: "restore.pdf"))
        let failed = try #require(try WatchExclusion.capture(folder, filename: "failure.pdf", restored: false))
        try Data("Replacement".utf8).write(to: inbox.directory.appending(component: "replace.pdf"), options: .atomic)
        let edited = inbox.directory.appending(component: "edited.pdf")
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: edited.path)
        let current = try #require(try root.current("edited.pdf"))
        let original = try #require(resumed["edited.pdf"])
        #expect(current.sameFile(as: original))
        #expect(current.modified == original.modified)
        #expect(current.changed != original.changed)
        try FileManager.default.removeItem(at: inbox.directory.appending(component: "missing.pdf"))
        try inbox.write("busy.pdf.part")

        try await watcher.start(folder, excluding: [restored, failed], resuming: resumed)
        #expect(watcher.staleResumptions(folderID: folder.id) == ["replace.pdf", "edited.pdf", "missing.pdf"])
        let expected = ["resume.pdf": try #require(resumed["resume.pdf"])]
        #expect(watcher.catchUp(folderID: folder.id) == expected)
        #expect(watcher.delivery(folderID: folder.id, names: ["resume.pdf"]).isEmpty)
        try await inbox.wait { !inbox.deliveries.isEmpty }
        #expect(inbox.deliveries == [["resume.pdf"]])
        #expect(watcher.delivery(folderID: folder.id, names: Set(resumed.keys)) == expected)
        // The transfer marker hid a replacement at launch. Losing that marker
        // must never turn the old saved job into approval for this copy.
        try Data("unreviewed".utf8).write(to: inbox.directory.appending(component: "busy.pdf"), options: .atomic)
        try FileManager.default.removeItem(at: inbox.directory.appending(component: "busy.pdf.part"))
        try inbox.write("control.pdf")
        try await inbox.wait { inbox.deliveries.count > 1 }
        #expect(inbox.deliveries.last == ["control.pdf"])
        #expect(!watcher.isCurrent(folderID: folder.id, filename: "busy.pdf"))
    }

    @Test func identityUsesCanonicalNameAndFolderAndSurvivesEdits() throws {
        let inbox = try WatchFixture()
        defer { try? inbox.cleanup() }
        let id = inbox.folder.id
        let root = try WatchRoot(folder: inbox.folder)
        try inbox.write("caf\u{e9}.pdf")
        let file = try #require(try root.current("caf\u{e9}.pdf"))
        let saved = WatchBaseline(folderID: id, stamp: root.stamp, observed: ["cafe\u{301}.pdf": file])
        try inbox.write("caf\u{e9}.pdf", value: "new contents")
        let updated = try #require(try root.current("caf\u{e9}.pdf"))
        #expect(saved.contains("caf\u{e9}.pdf", updated))
        #expect(!saved.contains("new.pdf", updated))
        #expect(saved.applies(to: id, stamp: root.stamp))
        #expect(!saved.applies(to: UUID(), stamp: root.stamp))
        let replaced = FolderStamp(inode: root.stamp.inode, seconds: root.stamp.seconds + 1, nanos: root.stamp.nanos)
        #expect(!saved.applies(to: id, stamp: replaced))
    }

    @Test func capacityIsInclusiveAndOverflowCannotAuthorizeCatchUp() async throws {
        let inbox = try WatchFixture()
        defer { try? inbox.cleanup() }
        try inbox.write("sample.pdf")
        let id = inbox.folder.id
        let root = try WatchRoot(folder: inbox.folder)
        let sample = try #require(try root.current("sample.pdf"))
        var listing = Dictionary(uniqueKeysWithValues: (0..<10_000).map { ("item-\($0)", sample) })
        let full = WatchBaseline(folderID: id, stamp: root.stamp, observed: listing)
        #expect(full.applies(to: id, stamp: root.stamp))
        #expect(full.contains("item-9999", sample))
        listing["one-more"] = sample
        let invalid = WatchBaseline(folderID: id, stamp: root.stamp, observed: listing)
        #expect(invalid.overflow)
        #expect(!invalid.contains("item-9999", sample))
        #expect(!invalid.applies(to: id, stamp: root.stamp))
        try await inbox.watcher.start(inbox.folder, restoring: invalid)
        try inbox.write("after.pdf")
        try await inbox.wait { !inbox.deliveries.isEmpty }
        #expect(inbox.deliveries == [["after.pdf"]])
    }

    @Test func explicitBacklogUsesCurrentExclusionsInsteadOfOldCheckpoint() async throws {
        let inbox = try WatchFixture()
        defer { try? inbox.cleanup() }
        try inbox.write("file-me.pdf")
        try inbox.write("keep-me.pdf")
        let undo = try #require(try WatchExclusion.capture(inbox.folder, filename: "keep-me.pdf"))
        let watch = inbox.watcher
        try await watch.start(inbox.folder)
        let checkpoint = try #require(watch.checkpoint(folderID: inbox.folder.id))
        try await watch.start(inbox.folder, includingExisting: true, excluding: [undo], restoring: checkpoint)
        try await inbox.wait { !inbox.deliveries.isEmpty }
        #expect(inbox.deliveries == [["file-me.pdf"]])
        watch.stop(inbox.folder.id)
        #expect(watch.checkpoint(folderID: inbox.folder.id) == nil)
    }
}
