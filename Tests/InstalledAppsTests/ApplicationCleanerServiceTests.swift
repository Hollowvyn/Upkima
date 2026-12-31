import Darwin
import Foundation
import InstalledApps
import Testing

private enum CleanerFixtureError: Error { case writeFailed }

/// The simulated encrypted payload owner serializes every access and verifies
/// the journal's compare-and-swap contract. No user store or Trash is touched.
private final class CleanerJournalMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var writes = 0
    private var failAt: Int?

    func read() -> Data? { lock.withLock { data } }

    func write(expected: Data?, replacement: Data) throws {
        try lock.withLock {
            guard expected == data else { throw CleanerFixtureError.writeFailed }
            writes += 1
            if writes == failAt { throw CleanerFixtureError.writeFailed }
            data = replacement
        }
    }

    func failAfterNextWrites(_ count: Int) { lock.withLock { failAt = writes + count } }
    func allowWrites() { lock.withLock { failAt = nil } }
}

private actor CleanerFixtureState {
    private var protection = ApplicationCleanerProtection()
    private var running: [RunningApplicationFact] = []
    private(set) var quitCount = 0

    func settings() -> ApplicationCleanerProtection { protection }
    func processes() -> [RunningApplicationFact] { running }
    func updateProtection(_ value: ApplicationCleanerProtection) { protection = value }
    func updateRunning(_ value: [RunningApplicationFact]) { running = value }
    func quit(_ app: InstalledApplication) -> Bool {
        quitCount += 1
        running.removeAll { $0.bundleID == app.bundleID && $0.url == app.url }
        return true
    }
}

private final class CleanerFixture {
    let root: URL
    var applications: URL { root.appendingPathComponent("Applications", isDirectory: true) }
    var library: URL { root.appendingPathComponent("Library", isDirectory: true) }
    var trash: URL { root.appendingPathComponent(".Trash", isDirectory: true) }
    private let fm = FileManager.default
    let memory: CleanerJournalMemory
    let state: CleanerFixtureState
    let registry: ApplicationOperationRegistry
    let inventory: InstalledAppsService
    let journal: ApplicationCleanupJournal
    let service: ApplicationCleanerService

    init() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        self.root = root
        for url in [root.appendingPathComponent("Applications"), root.appendingPathComponent("Library"), root.appendingPathComponent(".Trash")] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        let state = CleanerFixtureState()
        let memory = CleanerJournalMemory()
        let registry = ApplicationOperationRegistry()
        self.state = state
        self.memory = memory
        self.registry = registry
        let inventory = InstalledAppsService(roots: [root.appendingPathComponent("Applications")], supportHome: root,
                                              runningApplications: { await state.processes() })
        self.inventory = inventory
        let journal = ApplicationCleanupJournal(read: { memory.read() }, write: { try memory.write(expected: $0, replacement: $1) })
        self.journal = journal
        let trash = root.appendingPathComponent(".Trash", isDirectory: true)
        service = ApplicationCleanerService(inventory: inventory, registry: registry, journal: journal,
                                            readProtection: { await state.settings() },
                                            trash: ApplicationTrashMutation(trashDirectory: { _ in trash }),
                                            quitApplication: { await state.quit($0) },
                                            inspectOpenFiles: { _, _ in .init(paths: [], status: .unavailable) },
                                            allowManagedRemoval: false)
    }

    deinit { try? fm.removeItem(at: root) }

    func install(_ name: String, id: String, version: String = "1.0", appStore: Bool = false,
                 vendorUpdater: Bool = false, parent: URL? = nil) throws -> URL {
        let url = (parent ?? applications).appendingPathComponent(name + ".app", isDirectory: true)
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        var info: [String: String] = ["CFBundleIdentifier": id, "CFBundleDisplayName": name,
                                      "CFBundleShortVersionString": version, "CFBundleVersion": "1", "CFBundleExecutable": "Fixture"]
        if vendorUpdater { info["SUFeedURL"] = "https://example.invalid/fixture" }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let executable = macOS.appendingPathComponent("Fixture")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        guard chmod(executable.path, 0o700) == 0 else { throw CleanerFixtureError.writeFailed }
        if appStore {
            let receipt = contents.appendingPathComponent("_MASReceipt/receipt")
            try fm.createDirectory(at: receipt.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: receipt)
        }
        return url
    }

    func fact(_ url: URL) async throws -> InstalledApplication {
        let snapshot = try await service.refresh()
        #expect(!snapshot.incomplete)
        return try #require(snapshot.applications.first { $0.url.path == url.path })
    }

    func file(_ directory: String, _ name: String, bytes: Data = Data([4, 2])) throws -> URL {
        let url = library.appendingPathComponent(directory, isDirectory: true).appendingPathComponent(name)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
        return url
    }

    func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
}

@Suite struct ApplicationCleanerServiceTests {
    @Test func exactBundleFirstAndOnlySelectedDataMoveThenUndoWithoutOverwriting() async throws {
        let f = try CleanerFixture()
        let url = try f.install("Editor", id: "test.example.editor")
        let settings = try f.file("Preferences", "test.example.editor.plist")
        let cache = try f.file("Caches", "test.example.editor")
        let app = try await f.fact(url)
        #expect(app.source == .manual)
        let review = try await f.service.review(app, authorizedLibrary: f.library)
        #expect(review.recommendedSelection == [url.path, settings.path, cache.path])
        let selected: Set<String> = [url.path, cache.path]
        let result = try await f.service.execute(review, selectedIDs: selected)
        #expect(result.status == .completed)
        #expect(result.items.map(\.candidate.id) == [url.path, cache.path])
        #expect(result.items.allSatisfy { $0.status == .moved && $0.canRestore })
        #expect(!f.exists(url))
        #expect(!f.exists(cache))
        #expect(try Data(contentsOf: settings) == Data([4, 2]))
        let history = try await f.service.history()
        #expect(history.first?.id == result.id)
        let cacheRestore = try await f.service.undo(activityID: result.id, candidateID: cache.path)
        #expect(cacheRestore.status == .completed)
        #expect(try Data(contentsOf: cache) == Data([4, 2]))
        let bundleRestore = try await f.service.undo(activityID: result.id, candidateID: url.path)
        #expect(bundleRestore.status == .completed)
        #expect(ApplicationFileIdentity.read(at: url) == app.identity)
    }

    @Test func oldAppUninstallKeepsActiveReplacementAndSharedSupportData() async throws {
        let f = try CleanerFixture()
        let oldURL = try f.install("Launcher 5", id: "test.vendor.launcher5", version: "5")
        let newURL = try f.install("Launcher 6", id: "test.vendor.launcher6", version: "6")
        let shared = try f.file("Application Support/Launcher", "launchers.sqlite", bytes: Data([1, 7]))
        let settings = try f.file("Preferences", "test.vendor.launcher5.plist")
        let old = try await f.fact(oldURL)
        let replacement = try await f.fact(newURL)
        await f.state.updateRunning([RunningApplicationFact(processID: 42, bundleID: replacement.bundleID, url: replacement.url)])
        let review = try await f.service.review(old, authorizedLibrary: f.library)
        #expect(review.relatedCopies.map(\.identity) == [replacement.identity])
        #expect(review.recommendedSelection == [oldURL.path])
        let candidate = try #require(review.candidates.first { $0.id == settings.path })
        #expect(!candidate.canSelect)
        let result = try await f.service.execute(review, selectedIDs: review.recommendedSelection)
        #expect(result.status == .completed)
        #expect(!f.exists(oldURL))
        #expect(f.exists(newURL))
        #expect(try Data(contentsOf: shared) == Data([1, 7]))
        #expect(try Data(contentsOf: settings) == Data([4, 2]))
    }

    @Test func changedCandidateBeforeCommitLeavesBundleAndEveryFileUntouched() async throws {
        let f = try CleanerFixture()
        let url = try f.install("Editor", id: "test.example.editor")
        let preference = try f.file("Preferences", "test.example.editor.plist")
        let app = try await f.fact(url)
        let review = try await f.service.review(app, authorizedLibrary: f.library)
        try Data([9, 9, 9]).write(to: preference, options: .atomic)
        await #expect(throws: ApplicationDataProtectionError.self) {
            try await f.service.execute(review, selectedIDs: review.recommendedSelection)
        }
        #expect(f.exists(url))
        #expect(try Data(contentsOf: preference) == Data([9, 9, 9]))
        #expect(try await f.service.record().pending == nil)
        #expect(try await f.service.history().isEmpty)
    }

    @Test func laterCandidateChangeProducesVerifiedPartialActivityAndPreservesRemainingData() async throws {
        let f = try CleanerFixture()
        let url = try f.install("Editor", id: "test.example.editor")
        let cache = try f.file("Caches", "test.example.editor")
        let preference = try f.file("Preferences", "test.example.editor.plist")
        let app = try await f.fact(url)
        let review = try await f.service.review(app, authorizedLibrary: f.library)
        let result = try await f.service.execute(review, selectedIDs: review.recommendedSelection, progress: { update in
            if update.current == cache { try? Data([9, 1]).write(to: cache, options: .atomic) }
        })
        #expect(result.status == .partial)
        #expect(result.items.map(\.status) == [.moved, .failed, .skipped])
        #expect(!f.exists(url))
        #expect(try Data(contentsOf: cache) == Data([9, 1]))
        #expect(try Data(contentsOf: preference) == Data([4, 2]))
    }

    @Test func interruptedJournalCommitReconcilesTheCompletedMoveWithoutRepeatingIt() async throws {
        let f = try CleanerFixture()
        let url = try f.install("Editor", id: "test.example.editor")
        let settings = try f.file("Preferences", "test.example.editor.plist")
        let app = try await f.fact(url)
        let review = try await f.service.review(app, authorizedLibrary: f.library)
        // Batch begin and durable receipt prepare succeed; the save immediately
        // after the bundle rename fails. The exact receipt remains pending.
        f.memory.failAfterNextWrites(3)
        await #expect(throws: (any Error).self) {
            try await f.service.execute(review, selectedIDs: review.recommendedSelection)
        }
        #expect(!f.exists(url))
        #expect(f.exists(settings))
        let interrupted = try #require(try await f.service.record().pending)
        #expect(interrupted.items.first?.status == .prepared)
        #expect(await f.registry.active() == nil)
        f.memory.allowWrites()
        let recovered = try #require(try await f.service.recover())
        #expect(recovered.id == interrupted.id)
        #expect(recovered.status == .partial)
        #expect(recovered.items.map(\.status) == [.moved, .skipped])
        #expect(try await f.service.record().pending == nil)
        #expect(f.exists(settings))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.trash.path).count == 1)
    }

    @Test func cancelledBetweenItemsAndOverlappingUpdateCannotStartAnotherRemoval() async throws {
        let f = try CleanerFixture()
        let url = try f.install("Editor", id: "test.example.editor")
        let settings = try f.file("Preferences", "test.example.editor.plist")
        let app = try await f.fact(url)
        let review = try await f.service.review(app, authorizedLibrary: f.library)
        let ticket = try #require(await f.registry.reserve(kind: .update, url: app.url, bundleID: app.bundleID))
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.execute(review, selectedIDs: review.recommendedSelection)
        }
        #expect(f.exists(url))
        await f.registry.release(ticket)
        let service = f.service
        let task = Task {
            try await service.execute(review, selectedIDs: review.recommendedSelection, progress: { update in
                if update.current == settings { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        let result = try await task.value
        #expect(result.status == .partial)
        #expect(result.reason?.contains("Cancelled") == true)
        #expect(!f.exists(url))
        #expect(f.exists(settings))
        #expect(await f.registry.active() == nil)
    }

    @Test func personalLockAndRunningDefaultRequireExplicitNormalQuitAndFreshReview() async throws {
        let f = try CleanerFixture()
        let url = try f.install("Editor", id: "test.example.editor")
        let settings = try f.file("Preferences", "test.example.editor.plist")
        let app = try await f.fact(url)
        let original = try await f.service.review(app, authorizedLibrary: f.library)
        await f.state.updateProtection(.init(lockedBundleIDs: [app.bundleID]))
        await #expect(throws: ApplicationDataProtectionError.self) {
            try await f.service.execute(original, selectedIDs: original.recommendedSelection)
        }
        #expect(f.exists(url))
        await f.state.updateProtection(.init())
        await f.state.updateRunning([RunningApplicationFact(processID: 31, bundleID: app.bundleID, url: app.url)])
        let running = try await f.fact(url)
        let protected = try await f.service.review(running, authorizedLibrary: f.library)
        #expect(protected.recommendedSelection.isEmpty)
        await #expect(throws: ApplicationCleanerError.self) { try await f.service.quitAndReview(protected) }
        #expect(await f.state.quitCount == 0)
        await f.state.updateProtection(.init(protectRunningApplications: false))
        let fresh = try await f.service.quitAndReview(protected)
        #expect(await f.state.quitCount == 1)
        #expect(fresh.recommendedSelection == [url.path, settings.path])
        #expect(f.exists(url))
        #expect(f.exists(settings))
    }

    @Test func appStoreOwnedCopyIsEligibleAndVendorUpdaterAndUpkimaAlwaysProtected() async throws {
        let f = try CleanerFixture()
        let storeURL = try f.install("Store Editor", id: "test.store.editor", appStore: true)
        let vendorURL = try f.install("Vendor Editor", id: "test.other.vendor", vendorUpdater: true)
        let selfURL = try f.install("Upkima", id: "local.FolderRules.app")
        let store = try await f.fact(storeURL)
        #expect(store.source == .appStore && store.isUserControlledCopy)
        let storeReview = try await f.service.review(store, authorizedLibrary: f.library)
        #expect(storeReview.recommendedSelection == [storeURL.path])
        let result = try await f.service.execute(storeReview, selectedIDs: storeReview.recommendedSelection)
        #expect(result.status == .completed)
        #expect(!f.exists(storeURL))
        let vendor = try await f.fact(vendorURL)
        let vendorReview = try await f.service.review(vendor, authorizedLibrary: f.library)
        #expect(vendorReview.candidates.first?.availability == .reviewOnly)
        let upkima = try await f.fact(selfURL)
        let selfReview = try await f.service.review(upkima, authorizedLibrary: f.library)
        #expect(selfReview.candidates.first?.availability == .protected)
        #expect(ApplicationCleanerProtection().protectionReason(for: upkima)?.contains("always protected") == true)
        #expect(f.exists(selfURL))
    }

    @Test func dropBatchApprovesOnlyDistinctExactCopiesAndDoesNotCrawlSiblings() async throws {
        let f = try CleanerFixture()
        let first = try f.install("Editor", id: "test.one.editor")
        let desktop = f.root.appendingPathComponent("Desktop", isDirectory: true)
        let dropped = try f.install("Outside", id: "test.two.outside", parent: desktop)
        let other = try f.install("Not Dropped", id: "test.three.other", parent: desktop)
        let alias = f.root.appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: first)
        let result = try await f.service.resolveDroppedApplications([first, first, dropped, alias])
        #expect(result.accepted.map(\.identity).count == 2)
        #expect(result.rejected.map(\.url.path) == [alias.path])
        #expect(result.accepted.contains(where: { $0.url.path == dropped.path }))
        #expect(try await f.service.refresh().applications.allSatisfy { $0.url.path != other.path })
    }
    @Test func anotherHomesLibraryAndRedirectedLibraryCannotInheritAppOwnership() async throws {
        let f = try CleanerFixture()
        let url = try f.install("Editor", id: "test.example.editor")
        let current = try f.file("Preferences", "test.example.editor.plist")
        let backup = f.root.appendingPathComponent("Backup Home/Library", isDirectory: true)
        let backupPreference = backup.appendingPathComponent("Preferences/test.example.editor.plist")
        try FileManager.default.createDirectory(at: backupPreference.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([8, 9]).write(to: backupPreference)
        let app = try await f.fact(url)
        await #expect(throws: ApplicationDataProtectionError.self) {
            try await f.service.review(app, authorizedLibrary: backup)
        }
        // Even a package caller's manually assembled review cannot bypass
        // the configured-home check at a destructive service boundary.
        let snapshot = try await f.service.refresh()
        let foreignReview = try ApplicationDataProtection.review(app, in: snapshot, authorizedLibrary: backup)
        await #expect(throws: ApplicationDataProtectionError.self) {
            try await f.service.execute(foreignReview, selectedIDs: foreignReview.recommendedSelection)
        }
        let redirected = f.root.appendingPathComponent("Redirected Home/Library", isDirectory: true)
        try FileManager.default.createDirectory(at: redirected.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: redirected, withDestinationURL: f.library)
        await #expect(throws: ApplicationDataProtectionError.self) {
            try await f.service.review(app, authorizedLibrary: redirected)
        }
        let accepted = try await f.service.review(app, authorizedLibrary: f.library)
        #expect(accepted.recommendedSelection.contains(current.path))
        #expect(try Data(contentsOf: backupPreference) == Data([8, 9]))
        #expect(try Data(contentsOf: current) == Data([4, 2]))
        #expect(f.exists(url))
        #expect(try await f.service.record().pending == nil)
    }

}
