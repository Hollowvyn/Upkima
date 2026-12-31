import Darwin
import Foundation
@testable import InstalledApps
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

private actor ComponentReceiptFixtureState {
    private var status: ComponentReceiptStatus = .unclaimed
    func current() -> ComponentReceiptStatus { status }
    func update(_ value: ComponentReceiptStatus) { status = value }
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

    init(componentReceiptCheck: @escaping InstalledAppsService.ComponentReceiptCheck = { _ in .unclaimed }) throws {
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
                                              runningApplications: { await state.processes() },
                                              componentReceiptCheck: componentReceiptCheck,
                                              duplicateVolumeProbe: { _ in DuplicateVolumeEvidence(kind: .internalVolume, readOnly: false) })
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

    func installWidget(_ name: String, id: String) throws -> URL {
        let url = library.appendingPathComponent("Widgets", isDirectory: true).appendingPathComponent(name + ".wdgt", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": id, "CFBundleDisplayName": name, "CFBundleShortVersionString": "1.0",
                    "CFBundleVersion": "1", "MainHTML": "Widget.html"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: url.appendingPathComponent("Info.plist"))
        try Data("<html>fixture</html>".utf8).write(to: url.appendingPathComponent("Widget.html"))
        return url
    }

    func installPreferencePane(_ name: String, id: String) throws -> URL {
        let url = library.appendingPathComponent("PreferencePanes", isDirectory: true).appendingPathComponent(name + ".prefPane", isDirectory: true)
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        let executable = contents.appendingPathComponent("MacOS/SamplePane")
        try fm.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": id, "CFBundleDisplayName": name, "CFBundleShortVersionString": "1.0",
                    "CFBundleVersion": "1", "CFBundleExecutable": "SamplePane", "NSPrincipalClass": "SamplePane"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        guard chmod(executable.path, 0o700) == 0 else { throw CleanerFixtureError.writeFailed }
        return url
    }

    func installEmbeddedWidget(host: URL, id: String) throws -> URL {
        let url = host.appendingPathComponent("Contents/PlugIns/Embedded Widget.appex", isDirectory: true)
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        let executable = contents.appendingPathComponent("MacOS/Widget")
        try fm.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleDisplayName": "Embedded Widget",
            "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1", "CFBundleExecutable": "Widget",
            "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"]]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        guard chmod(executable.path, 0o700) == 0 else { throw CleanerFixtureError.writeFailed }
        return url
    }

    func approveDuplicateRoots(_ urls: [URL]) async throws -> [ApplicationDiscoveryRootApproval] {
        var approvals: [ApplicationDiscoveryRootApproval] = []
        for url in urls { approvals.append(try await inventory.approveDiscoveryRoot(url)) }
        var preferences = try await journal.record().preferences
        preferences.additionalDiscoveryApprovals = approvals
        try await journal.updatePreferences(preferences)
        return approvals
    }

    func duplicateGroup(containing url: URL) async throws -> DuplicateApplicationGroup {
        let snapshot = try await service.duplicateGroups()
        return try #require(snapshot.groups.first { group in group.copies.contains(where: { $0.application.url.path == url.path }) })
    }

    func approveComponents(_ roots: [URL]) async throws {
        var preferences = try await journal.record().preferences
        preferences.approvedComponentRoots = roots
        try await journal.updatePreferences(preferences)
    }

    func componentFact(_ url: URL) async throws -> InstalledComponent {
        let snapshot = try await service.refreshComponents()
        return try #require(snapshot.components.first { $0.url.path == url.path })
    }

    func approveSmartDelete(enabled: Bool = true, roots: [URL]? = nil) async throws {
        var preferences = try await journal.record().preferences
        preferences.smartDeleteEnabled = enabled
        preferences.approvedTrashRoots = roots ?? [trash]
        try await journal.updatePreferences(preferences)
    }

    func proposal(_ target: InstalledApplication, at trashedURL: URL? = nil) throws -> SmartDeleteProposal {
        let destination = trashedURL ?? trash.appendingPathComponent(target.url.lastPathComponent, isDirectory: true)
        if trashedURL == nil { try fm.moveItem(at: target.url, to: destination) }
        let rootIdentity = try #require(ApplicationDataIdentity.read(at: trash))
        let copy = try #require(SmartDeleteTrashCopy.inspect(url: destination, root: trash, rootIdentity: rootIdentity))
        return SmartDeleteProposal(id: UUID(), target: target, trash: copy, observedAt: target.discoveredAt,
                                   confirmedAt: Date())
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

    @Test func smartDeleteOnlyOffersAReviewAndMovesExplicitlySelectedExclusiveLeftovers() async throws {
        let f = try CleanerFixture()
        let url = try f.install("Editor", id: "test.example.editor")
        let preference = try f.file("Preferences", "test.example.editor.plist")
        let cache = try f.file("Caches", "test.example.editor")
        let ambiguous = try f.file("Application Support", "Editor")
        let app = try await f.fact(url)
        let proposal = try f.proposal(app)
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.reviewSmartDelete(proposal, authorizedLibrary: f.library)
        }
        try await f.approveSmartDelete()
        let beforeAuthorization = try await f.service.reviewSmartDelete(proposal)
        #expect(beforeAuthorization.candidates.isEmpty)
        let review = try await f.service.reviewSmartDelete(proposal, authorizedLibrary: f.library)
        #expect(review.recommendedSelection == [preference.path, cache.path])
        #expect(review.candidates.allSatisfy { $0.category != .applicationBundle })
        #expect(review.candidates.first(where: { $0.id == ambiguous.path })?.canSelect == false)
        #expect(f.exists(preference) && f.exists(cache) && f.exists(proposal.trash.url))
        #expect(try await f.service.record().pending == nil)
        let activity = try await f.service.execute(review, selectedIDs: [cache.path])
        #expect(activity.kind == .leftovers && activity.status == .completed)
        #expect(activity.items.map(\.candidate.id) == [cache.path])
        #expect(!f.exists(cache) && f.exists(preference) && f.exists(ambiguous) && f.exists(proposal.trash.url))
        #expect(ApplicationFileIdentity.read(at: proposal.trash.url) == app.identity)
    }

    @Test func genericLeftoversEvidenceCannotBypassSmartDeleteApproval() async throws {
        let f = try CleanerFixture()
        let url = try f.install("Editor", id: "test.example.editor")
        let preference = try f.file("Preferences", "test.example.editor.plist")
        let app = try await f.fact(url)
        let proposal = try f.proposal(app)
        try await f.approveSmartDelete()
        let intent = ApplicationDataIntent.leftovers(.movedToTrash(proposal.trash.url))
        let snapshot = try await f.service.refresh()
        let generic = try ApplicationDataProtection.review(app, in: snapshot, authorizedLibrary: f.library, intent: intent)
        #expect(generic.recommendedSelection.isEmpty)
        #expect(generic.candidates.first(where: { $0.id == preference.path })?.canSelect == true)
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.review(app, authorizedLibrary: f.library, intent: intent)
        }
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.execute(generic, selectedIDs: [preference.path])
        }
        #expect(f.exists(preference) && f.exists(proposal.trash.url))
        #expect(try await f.service.record().pending == nil)
    }

    @Test func restoredOrReinstalledCopyInvalidatesConfirmedCleanup() async throws {
        let f = try CleanerFixture()
        let url = try f.install("Editor", id: "test.example.editor")
        let preference = try f.file("Preferences", "test.example.editor.plist")
        let app = try await f.fact(url)
        let proposal = try f.proposal(app)
        try await f.approveSmartDelete()
        let review = try await f.service.reviewSmartDelete(proposal, authorizedLibrary: f.library)
        let replacement = try f.install("Editor New", id: app.bundleID, version: "2.0")
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.execute(review, selectedIDs: review.recommendedSelection)
        }
        #expect(f.exists(replacement) && f.exists(preference))
        try FileManager.default.removeItem(at: replacement)
        try FileManager.default.moveItem(at: proposal.trash.url, to: url)
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.reviewSmartDelete(proposal, authorizedLibrary: f.library)
        }
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.execute(review, selectedIDs: review.recommendedSelection)
        }
        #expect(ApplicationFileIdentity.read(at: url) == app.identity)
        #expect(f.exists(preference))
        #expect(try await f.service.record().pending == nil)
    }

    @Test func smartDeleteRevocationAndRootReplacementInvalidateAnOpenReview() async throws {
        let f = try CleanerFixture()
        let url = try f.install("Editor", id: "test.example.editor")
        let preference = try f.file("Preferences", "test.example.editor.plist")
        let app = try await f.fact(url)
        let proposal = try f.proposal(app)
        try await f.approveSmartDelete()
        let review = try await f.service.reviewSmartDelete(proposal, authorizedLibrary: f.library)
        try await f.approveSmartDelete(enabled: false)
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.execute(review, selectedIDs: review.recommendedSelection)
        }
        try await f.approveSmartDelete(roots: [])
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.execute(review, selectedIDs: review.recommendedSelection)
        }
        try await f.approveSmartDelete()
        let oldRoot = f.root.appendingPathComponent("Old Trash", isDirectory: true)
        try FileManager.default.moveItem(at: f.trash, to: oldRoot)
        try FileManager.default.createDirectory(at: f.trash, withIntermediateDirectories: false)
        try FileManager.default.moveItem(at: oldRoot.appendingPathComponent(proposal.trash.url.lastPathComponent),
                                         to: proposal.trash.url)
        #expect(ApplicationFileIdentity.read(at: proposal.trash.url) == app.identity)
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.execute(review, selectedIDs: review.recommendedSelection)
        }
        #expect(f.exists(preference))
        #expect(try await f.service.record().pending == nil)
    }

    @Test func ownRemovalReceiptAndManagedOrPersonallyProtectedAppCannotTriggerSmartDelete() async throws {
        let f = try CleanerFixture()
        let ownURL = try f.install("Own Editor", id: "test.one.editor")
        let ownPreference = try f.file("Preferences", "test.one.editor.plist")
        let own = try await f.fact(ownURL)
        let initial = try await f.service.review(own)
        let removal = try await f.service.execute(initial, selectedIDs: [ownURL.path])
        let receipt = try #require(removal.items.first?.receipt)
        let ownProposal = try f.proposal(own, at: receipt.trashURL)
        try await f.approveSmartDelete()
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.reviewSmartDelete(ownProposal, authorizedLibrary: f.library)
        }
        let storeURL = try f.install("Store Editor", id: "test.two.editor", appStore: true)
        let store = try await f.fact(storeURL)
        let storeProposal = try f.proposal(store)
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.reviewSmartDelete(storeProposal, authorizedLibrary: f.library)
        }
        let lockedURL = try f.install("Locked Editor", id: "test.three.editor")
        let locked = try await f.fact(lockedURL)
        let lockedProposal = try f.proposal(locked)
        await f.state.updateProtection(.init(lockedBundleIDs: [locked.bundleID]))
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.reviewSmartDelete(lockedProposal, authorizedLibrary: f.library)
        }
        #expect(f.exists(ownPreference))
        #expect(f.exists(ownProposal.trash.url) && f.exists(storeProposal.trash.url) && f.exists(lockedProposal.trash.url))
        #expect(try await f.service.record().pending == nil)
    }

    @Test func smartDeleteRevalidatesBetweenItemsWhenAppIsRestored() async throws {
        let f = try CleanerFixture()
        let url = try f.install("Editor", id: "test.example.editor")
        let cache = try f.file("Caches", "test.example.editor")
        let preference = try f.file("Preferences", "test.example.editor.plist")
        let app = try await f.fact(url)
        let proposal = try f.proposal(app)
        try await f.approveSmartDelete()
        let review = try await f.service.reviewSmartDelete(proposal, authorizedLibrary: f.library)
        let result = try await f.service.execute(review, selectedIDs: review.recommendedSelection, progress: { update in
            if update.current == preference {
                try? FileManager.default.moveItem(at: proposal.trash.url, to: url)
            }
        })
        #expect(result.status == .partial)
        #expect(result.items.map(\.status) == [.moved, .failed])
        #expect(!f.exists(cache) && f.exists(preference))
        #expect(ApplicationFileIdentity.read(at: url) == app.identity)
        #expect(!f.exists(proposal.trash.url))
    }

    @Test func smartDeleteMovesMultipleSelectedItemsWithoutInvalidatingItsTrashRootLease() async throws {
        let f = try CleanerFixture()
        let url = try f.install("Editor", id: "test.example.editor")
        let cache = try f.file("Caches", "test.example.editor")
        let preference = try f.file("Preferences", "test.example.editor.plist")
        let app = try await f.fact(url)
        let proposal = try f.proposal(app)
        try await f.approveSmartDelete()
        let review = try await f.service.reviewSmartDelete(proposal, authorizedLibrary: f.library)
        let result = try await f.service.execute(review, selectedIDs: review.recommendedSelection)
        #expect(result.status == .completed)
        #expect(result.items.map(\.status) == [.moved, .moved])
        #expect(!f.exists(cache) && !f.exists(preference) && f.exists(proposal.trash.url))
    }

    @Test func verifiedNestedTrashCopyCanReviewDataWithoutMovingItsContainingFolder() async throws {
        let f = try CleanerFixture()
        let category = f.applications.appendingPathComponent("Category", isDirectory: true)
        let url = try f.install("Editor", id: "test.example.editor", parent: category)
        let preference = try f.file("Preferences", "test.example.editor.plist")
        let app = try await f.fact(url)
        let trashedCategory = f.trash.appendingPathComponent("Category", isDirectory: true)
        try FileManager.default.moveItem(at: category, to: trashedCategory)
        let trashedApp = trashedCategory.appendingPathComponent(url.lastPathComponent, isDirectory: true)
        let proposal = try f.proposal(app, at: trashedApp)
        try await f.approveSmartDelete()
        let review = try await f.service.reviewSmartDelete(proposal, authorizedLibrary: f.library)
        #expect(review.recommendedSelection == [preference.path])
        let activity = try await f.service.execute(review, selectedIDs: review.recommendedSelection)
        #expect(activity.status == .completed && activity.items.count == 1)
        #expect(!f.exists(preference))
        #expect(f.exists(trashedCategory) && ApplicationFileIdentity.read(at: trashedApp) == app.identity)
    }

    @Test func recentRelatedReservationInvalidatesSmartDeleteEvenAfterItReleases() async throws {
        let f = try CleanerFixture()
        let url = try f.install("Editor", id: "test.example.editor")
        let preference = try f.file("Preferences", "test.example.editor.plist")
        let app = try await f.fact(url)
        let proposal = try f.proposal(app)
        try await f.approveSmartDelete()
        let unrelated = try #require(await f.registry.reserve(kind: .update,
            url: f.applications.appendingPathComponent("Other.app"), bundleID: "com.unrelated.other"))
        await f.registry.release(unrelated)
        let review = try await f.service.reviewSmartDelete(proposal, authorizedLibrary: f.library)
        let related = try #require(await f.registry.reserve(kind: .update, url: app.url, bundleID: app.bundleID,
                                                            copyIdentity: app.identity?.token))
        await f.registry.release(related)
        #expect(await f.registry.active() == nil)
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.execute(review, selectedIDs: review.recommendedSelection)
        }
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.reviewSmartDelete(proposal, authorizedLibrary: f.library)
        }
        #expect(f.exists(preference) && f.exists(proposal.trash.url))
        #expect(try await f.service.record().pending == nil)
    }

    @Test func standaloneWidgetRemovalAndUndoJournalAnExactComponentWithoutAssociatedData() async throws {
        let f = try CleanerFixture()
        let url = try f.installWidget("Widget", id: "test.example.widget")
        let preference = try f.file("Preferences", "test.example.widget.plist")
        let expected = try #require(ApplicationFileIdentity.read(at: url))
        let beforeApproval = try await f.service.refreshComponents()
        #expect(!beforeApproval.components.contains(where: { $0.url.path == url.path }))
        try await f.approveComponents([url.deletingLastPathComponent()])
        let component = try await f.componentFact(url)
        #expect(component.kind == .widget && component.location == .userStandalone)
        let review = try await f.service.reviewComponent(component)
        #expect(review.canRemove && review.target.ownershipChecked && review.candidate.category == .componentBundle)
        #expect(review.candidate.evidence == [.exactComponentCopy, .standaloneOwnershipVerified])
        let result = try await f.service.executeComponent(review)
        #expect(result.kind == .componentRemoval && result.status == .completed)
        #expect(result.target.component?.format == .legacyWidget)
        #expect(result.items.count == 1 && result.items.first?.canRestore == true)
        #expect(!f.exists(url) && f.exists(preference))
        let receipt = try #require(result.items.first?.receipt)
        #expect(ApplicationFileIdentity.read(at: receipt.trashURL) == expected)
        let restored = try await f.service.undo(activityID: result.id, candidateID: url.path)
        #expect(restored.kind == .restore && restored.status == .completed)
        #expect(restored.target.component?.format == .legacyWidget)
        #expect(ApplicationFileIdentity.read(at: url) == expected)
        #expect(try Data(contentsOf: preference) == Data([4, 2]))
    }

    @Test func embeddedWidgetCannotBeRemovedFromItsHostApplication() async throws {
        let f = try CleanerFixture()
        let host = try f.install("Host", id: "test.example.host")
        let url = try f.installEmbeddedWidget(host: host, id: "test.example.host.widget")
        let component = try await f.componentFact(url)
        #expect(component.kind == .widget && component.location == .embedded)
        #expect(component.host?.url.path == host.path && !component.canReviewRemoval)
        let review = try await f.service.reviewComponent(component)
        #expect(!review.canRemove && review.candidate.availability == .protected)
        #expect(review.candidate.relatedCopyPaths == [host])
        await #expect(throws: ApplicationDataProtectionError.self) { try await f.service.executeComponent(review) }
        #expect(f.exists(host) && f.exists(url))
        #expect(try await f.service.record().pending == nil)
    }

    @Test func preferencePaneHostLaunchAfterReviewStopsRemoval() async throws {
        let f = try CleanerFixture()
        let url = try f.installPreferencePane("Pane", id: "test.example.pane")
        try await f.approveComponents([url.deletingLastPathComponent()])
        let component = try await f.componentFact(url)
        let review = try await f.service.reviewComponent(component)
        #expect(review.canRemove)
        await f.state.updateRunning([RunningApplicationFact(processID: 123, bundleID: "com.apple.systempreferences")])
        await #expect(throws: ApplicationDataProtectionError.self) { try await f.service.executeComponent(review) }
        #expect(f.exists(url))
        #expect(try await f.service.record().pending == nil)
    }

    @Test func managedReceiptAndPersonalProtectionPreventStandaloneComponentRemoval() async throws {
        let managed = try CleanerFixture(componentReceiptCheck: { _ in .claimed })
        let widget = try managed.installWidget("Managed", id: "test.example.managed")
        try await managed.approveComponents([widget.deletingLastPathComponent()])
        let listed = try await managed.componentFact(widget)
        let managedReview = try await managed.service.reviewComponent(listed)
        #expect(!managedReview.canRemove)
        await #expect(throws: ApplicationDataProtectionError.self) { try await managed.service.executeComponent(managedReview) }
        #expect(managed.exists(widget))

        let f = try CleanerFixture()
        let url = try f.installWidget("Locked", id: "test.example.locked")
        try await f.approveComponents([url.deletingLastPathComponent()])
        let component = try await f.componentFact(url)
        let review = try await f.service.reviewComponent(component)
        #expect(review.canRemove)
        await f.state.updateProtection(.init(lockedBundleIDs: [component.bundleID]))
        await #expect(throws: ApplicationDataProtectionError.self) { try await f.service.executeComponent(review) }
        #expect(f.exists(url))
        #expect(try await f.service.record().pending == nil)
    }

    @Test func revokedAndReplacedComponentRootCannotInheritRemovalApproval() async throws {
        let f = try CleanerFixture()
        let url = try f.installWidget("Widget", id: "test.example.widget")
        let root = url.deletingLastPathComponent()
        try await f.approveComponents([root])
        let component = try await f.componentFact(url)
        let review = try await f.service.reviewComponent(component)
        try await f.approveComponents([])
        await #expect(throws: ApplicationDataProtectionError.self) { try await f.service.executeComponent(review) }
        try await f.approveComponents([root])
        let oldRoot = f.root.appendingPathComponent("Old Widgets", isDirectory: true)
        try FileManager.default.moveItem(at: root, to: oldRoot)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try FileManager.default.moveItem(at: oldRoot.appendingPathComponent(url.lastPathComponent), to: url)
        #expect(ApplicationFileIdentity.read(at: url) == component.identity?.file)
        await #expect(throws: ApplicationDataProtectionError.self) { try await f.service.executeComponent(review) }
        #expect(f.exists(url))
        #expect(try await f.service.record().pending == nil)
    }

    @Test func interruptedComponentMoveRecoversItsExactReceiptAndDoesNotOverwriteReplacementOnUndo() async throws {
        let f = try CleanerFixture()
        let url = try f.installWidget("Widget", id: "test.example.widget")
        try await f.approveComponents([url.deletingLastPathComponent()])
        let component = try await f.componentFact(url)
        let review = try await f.service.reviewComponent(component)
        f.memory.failAfterNextWrites(3)
        await #expect(throws: (any Error).self) { try await f.service.executeComponent(review) }
        #expect(!f.exists(url))
        let pending = try #require(try await f.service.record().pending)
        #expect(pending.kind == .componentRemoval && pending.target.component?.format == .legacyWidget)
        #expect(pending.items.first?.status == .prepared)
        f.memory.allowWrites()
        let recovered = try #require(try await f.service.recover())
        #expect(recovered.status == .completed && recovered.id == pending.id)
        let receipt = try #require(recovered.items.first?.receipt)
        let replacement = try f.installWidget("Widget", id: component.bundleID)
        let replacementID = try #require(ApplicationFileIdentity.read(at: replacement))
        #expect(replacementID != component.identity?.file)
        await #expect(throws: (any Error).self) { try await f.service.undo(activityID: recovered.id, candidateID: url.path) }
        #expect(ApplicationFileIdentity.read(at: replacement) == replacementID)
        #expect(ApplicationFileIdentity.read(at: receipt.trashURL) == component.identity?.file)
    }

    @Test func pendingComponentEffectHonorsRevocationBeforePinnedRename() async throws {
        let f = try CleanerFixture()
        let url = try f.installWidget("Widget", id: "test.example.widget")
        try await f.approveComponents([url.deletingLastPathComponent()])
        let component = try await f.componentFact(url)
        let review = try await f.service.reviewComponent(component)
        let batch = try await f.journal.beginComponent(target: review.target, candidate: review.candidate)
        var prefs = try await f.journal.record().preferences
        prefs.approvedComponentRoots = []
        let revoked = prefs
        let trash = f.trash
        let journal = f.journal
        await #expect(throws: ApplicationCleanupJournalError.componentApprovalRevoked) {
            try await journal.move(candidate: review.candidate, batchID: batch,
                                   mutation: ApplicationTrashMutation(trashDirectory: { _ in trash }),
                                   validate: { try await journal.updatePreferences(revoked) })
        }
        let result = try await journal.finish(batchID: batch)
        #expect(result.status == .failed && f.exists(url))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.trash.path).isEmpty)
    }

    @Test func previousPreferenceAndActivityPayloadsDecodeWithoutComponentFields() async throws {
        let f = try CleanerFixture()
        let url = try f.install("Editor", id: "test.example.editor")
        let app = try await f.fact(url)
        var preferences = ApplicationCleanerPreferences()
        preferences.smartDeleteEnabled = true
        preferences.protectedBundleIDs = [app.bundleID]
        let preferenceData = try JSONEncoder().encode(preferences)
        let previousPreferenceJSON = try JSONSerialization.jsonObject(with: preferenceData)
        var previousPreferences = try #require(previousPreferenceJSON as? [String: Any])
        previousPreferences.removeValue(forKey: "approvedComponentRoots")
        let decoded = try JSONDecoder().decode(ApplicationCleanerPreferences.self,
                                                from: JSONSerialization.data(withJSONObject: previousPreferences))
        #expect(decoded.approvedComponentRoots == nil)
        #expect(decoded.smartDeleteEnabled && decoded.protectedBundleIDs == [app.bundleID])
        let target = ApplicationCleanupTarget(app)
        let targetData = try JSONEncoder().encode(target)
        let targetJSON = try JSONSerialization.jsonObject(with: targetData)
        var oldTarget = try #require(targetJSON as? [String: Any])
        oldTarget.removeValue(forKey: "component")
        let restored = try JSONDecoder().decode(ApplicationCleanupTarget.self,
                                                 from: JSONSerialization.data(withJSONObject: oldTarget))
        #expect(restored.component == nil && restored.identity == app.identity && restored.bundleID == app.bundleID)
    }

    @Test func changedTrashedComponentMetadataOrNewManagedClaimBlocksUndo() async throws {
        let receiptState = ComponentReceiptFixtureState()
        let f = try CleanerFixture(componentReceiptCheck: { _ in await receiptState.current() })
        let url = try f.installWidget("Widget", id: "test.example.widget")
        try await f.approveComponents([url.deletingLastPathComponent()])
        let component = try await f.componentFact(url)
        let review = try await f.service.reviewComponent(component)
        let removal = try await f.service.executeComponent(review)
        let receipt = try #require(removal.items.first?.receipt)
        await receiptState.update(.claimed)
        await #expect(throws: ApplicationDataProtectionError.self) {
            try await f.service.undo(activityID: removal.id, candidateID: url.path)
        }
        #expect(!f.exists(url) && f.exists(receipt.trashURL))
        await receiptState.update(.unclaimed)
        let info = receipt.trashURL.appendingPathComponent("Info.plist")
        let infoData = try Data(contentsOf: info)
        let infoPlist = try PropertyListSerialization.propertyList(from: infoData, format: nil)
        var values = try #require(infoPlist as? [String: Any])
        values["CFBundleVersion"] = "changed"
        // A changed nested metadata file can leave the enclosing component
        // directory inode intact. The portable fingerprint must block Undo.
        try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: info)
        await #expect(throws: ApplicationDataProtectionError.self) {
            try await f.service.undo(activityID: removal.id, candidateID: url.path)
        }
        #expect(!f.exists(url) && ApplicationFileIdentity.read(at: receipt.trashURL) == component.identity?.file)
    }

    @Test func conventionalApplicationRootDoesNotMakeBackupOrDevelopmentCopiesRemovable() async throws {
        let f = try CleanerFixture()
        let backups = f.applications.appendingPathComponent("Maintenance Backups", isDirectory: true)
        let builds = f.applications.appendingPathComponent("Build/Products", isDirectory: true)
        let backup = try f.install("Editor 5", id: "test.example.editor", version: "5.0", parent: backups)
        let development = try f.install("Editor Development", id: "test.example.editor.debug", parent: builds)
        let retained = try f.install("Editor 6", id: "test.example.editor", version: "6.0")
        for url in [backup, development] {
            let app = try await f.fact(url)
            let reason = ApplicationCleanerProtection().protectionReason(for: app)
            #expect(reason != nil)
            let review = try await f.service.review(app)
            #expect(review.recommendedSelection.isEmpty)
            #expect(review.candidates.first?.availability == .protected)
            await #expect(throws: ApplicationCleanerError.self) {
                try await f.service.execute(review, selectedIDs: [url.path])
            }
        }
        #expect(f.exists(backup) && f.exists(development) && f.exists(retained))
        #expect(try await f.service.record().pending == nil)
    }

    @Test func duplicateReviewRequiresExplicitRetainedCopyAndOnlyMovesSelectedBundle() async throws {
        let f = try CleanerFixture()
        let old = try f.install("Editor 5", id: "test.example.editor", version: "5.0")
        let retained = try f.install("Editor 6", id: "test.example.editor", version: "6.0")
        let preference = try f.file("Preferences", "test.example.editor.plist")
        let database = try f.file("Application Support/test.example.editor", "History.sqlite", bytes: Data([1, 7]))
        let oldIdentity = try #require(ApplicationFileIdentity.read(at: old))
        let retainedIdentity = try #require(ApplicationFileIdentity.read(at: retained))
        let group = try await f.duplicateGroup(containing: old)
        #expect(group.kind == .verifiedCopies)
        let review = try await f.service.reviewDuplicate(groupID: group.id, targetID: old.path, retainedID: retained.path)
        #expect(review.intent == .duplicate && review.authorizedLibrary == nil)
        #expect(review.recommendedSelection.isEmpty)
        #expect(review.candidates.count == 1 && review.candidates.first?.category == .applicationBundle)
        #expect(review.duplicateProof?.retained.identity == retainedIdentity)
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.execute(review, selectedIDs: [])
        }
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.execute(review, selectedIDs: [old.path, preference.path])
        }
        #expect(f.exists(old) && f.exists(retained) && f.exists(preference) && f.exists(database))
        let result = try await f.service.execute(review, selectedIDs: [old.path])
        #expect(result.status == .completed && result.kind == .duplicate)
        #expect(result.items.count == 1 && result.items.first?.candidate.id == old.path)
        #expect(result.target.duplicate?.identity == retainedIdentity && result.target.duplicate?.url.path == retained.path)
        #expect(!f.exists(old) && ApplicationFileIdentity.read(at: retained) == retainedIdentity)
        #expect(try Data(contentsOf: preference) == Data([4, 2]))
        #expect(try Data(contentsOf: database) == Data([1, 7]))
        let undo = try await f.service.undo(activityID: result.id, candidateID: old.path)
        #expect(undo.status == .completed && ApplicationFileIdentity.read(at: old) == oldIdentity)
        #expect(ApplicationFileIdentity.read(at: retained) == retainedIdentity)
    }

    @Test func duplicateReviewWithoutExplicitVerifiedKeepProofCannotExecute() async throws {
        let f = try CleanerFixture()
        let old = try f.install("Editor 5", id: "test.example.editor", version: "5.0")
        _ = try f.install("Editor 6", id: "test.example.editor", version: "6.0")
        let app = try await f.fact(old)
        let raw = try ApplicationDataProtection.review(app, in: try await f.service.refresh(), intent: .duplicate)
        #expect(raw.recommendedSelection.isEmpty && raw.duplicateProof == nil)
        let candidate = try #require(raw.candidates.first)
        await #expect(throws: ApplicationCleanupJournalError.invalidSelection) {
            try await f.journal.begin(target: app, kind: .duplicate, candidates: [candidate])
        }
        await #expect(throws: ApplicationCleanerError.self) { try await f.service.review(app, intent: .duplicate) }
        await #expect(throws: ApplicationCleanerError.self) { try await f.service.execute(raw, selectedIDs: [old.path]) }
        #expect(f.exists(old))
        #expect(try await f.service.record().pending == nil)
    }

    @Test func changedRetainedCopyOrConcurrentUpdateInvalidatesDuplicateRemoval() async throws {
        let f = try CleanerFixture()
        let old = try f.install("Editor 5", id: "test.example.editor", version: "5.0")
        let retained = try f.install("Editor 6", id: "test.example.editor", version: "6.0")
        let oldIdentity = try #require(ApplicationFileIdentity.read(at: old))
        let group = try await f.duplicateGroup(containing: old)
        let review = try await f.service.reviewDuplicate(groupID: group.id, targetID: old.path, retainedID: retained.path)
        let ticket = try #require(await f.registry.reserve(kind: .update, url: retained, bundleID: "test.example.editor"))
        await #expect(throws: ApplicationCleanerError.self) { try await f.service.execute(review, selectedIDs: [old.path]) }
        await f.registry.release(ticket)
        let parked = f.root.appendingPathComponent("Retained Original.app")
        try FileManager.default.moveItem(at: retained, to: parked)
        _ = try f.install("Editor 6", id: "test.example.editor", version: "6.0")
        await #expect(throws: ApplicationCleanerError.self) { try await f.service.execute(review, selectedIDs: [old.path]) }
        #expect(ApplicationFileIdentity.read(at: old) == oldIdentity && f.exists(retained) && f.exists(parked))
        #expect(try await f.service.record().pending == nil)
    }

    @Test func approvedBackupCopiesAreVisibleButNeitherRemovalTargetsNorViableRetainedCopies() async throws {
        let f = try CleanerFixture()
        let active = try f.install("Editor", id: "test.example.editor", version: "5.0")
        let folder = f.root.appendingPathComponent("Documents/Maintenance Backups", isDirectory: true)
        let backup = try f.install("Editor", id: "test.example.editor", version: "9.0", parent: folder)
        let unapproved = f.root.appendingPathComponent("Unapproved", isDirectory: true)
        let hiddenCopy = try f.install("Editor", id: "test.example.editor", version: "10.0", parent: unapproved)
        let before = try await f.service.duplicateGroups()
        #expect(!before.groups.contains(where: { $0.copies.contains { $0.application.url.path == backup.path } }))
        _ = try await f.approveDuplicateRoots([folder])
        let group = try await f.duplicateGroup(containing: active)
        let backupCopy = try #require(group.copies.first { $0.application.url.path == backup.path })
        #expect(!backupCopy.canReviewRemoval && !backupCopy.isViableRetainedCopy)
        #expect(!group.copies.contains(where: { $0.application.url.path == hiddenCopy.path }))
        #expect(group.recommendedRetainedCopyID != backup.path)
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.reviewDuplicate(groupID: group.id, targetID: backup.path, retainedID: active.path)
        }
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.reviewDuplicate(groupID: group.id, targetID: active.path, retainedID: backup.path)
        }
        #expect(f.exists(active) && f.exists(backup))
    }

    @Test func staleAdditionalApprovalOrLegacyHintBlocksDuplicateMutation() async throws {
        let f = try CleanerFixture()
        let old = try f.install("Editor 5", id: "test.example.editor", version: "5.0")
        let retained = try f.install("Editor 6", id: "test.example.editor", version: "6.0")
        let extra = f.root.appendingPathComponent("Documents/Approved", isDirectory: true)
        try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: true)
        var preferences = try await f.journal.record().preferences
        preferences.additionalDiscoveryRoots = [extra]
        try await f.journal.updatePreferences(preferences)
        let unverified = try await f.service.duplicateGroups()
        #expect(unverified.incomplete)
        _ = try await f.approveDuplicateRoots([extra])
        let group = try await f.duplicateGroup(containing: old)
        let review = try await f.service.reviewDuplicate(groupID: group.id, targetID: old.path, retainedID: retained.path)
        let parked = f.root.appendingPathComponent("Prior approved directory", isDirectory: true)
        try FileManager.default.moveItem(at: extra, to: parked)
        try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: false)
        await #expect(throws: ApplicationCleanerError.self) {
            try await f.service.execute(review, selectedIDs: [old.path])
        }
        #expect(try await f.service.duplicateGroups().incomplete)
        #expect(f.exists(old) && f.exists(retained))
        #expect(try await f.service.record().pending == nil)
    }

    @Test func pendingDuplicateJournalRechecksRetainedPathImmediatelyBeforeMove() async throws {
        let f = try CleanerFixture()
        let old = try f.install("Editor 5", id: "test.example.editor", version: "5.0")
        let retained = try f.install("Editor 6", id: "test.example.editor", version: "6.0")
        let group = try await f.duplicateGroup(containing: old)
        let review = try await f.service.reviewDuplicate(groupID: group.id, targetID: old.path, retainedID: retained.path)
        let proof = try #require(review.duplicateProof)
        let candidate = try #require(review.candidates.first)
        let batch = try await f.journal.beginDuplicate(proof: proof, candidate: candidate)
        let movedRetained = f.root.appendingPathComponent("Retained moved.app")
        let trash = f.trash
        await #expect(throws: ApplicationCleanupJournalError.duplicateRetainedChanged) {
            try await f.journal.move(candidate: candidate, batchID: batch, mutation: ApplicationTrashMutation(trashDirectory: { _ in trash }),
                                     duplicateDiscoveryApprovals: [], validate: {
                                         try FileManager.default.moveItem(at: retained, to: movedRetained)
                                     })
        }
        let result = try await f.journal.finish(batchID: batch)
        #expect(result.status == .failed && f.exists(old) && f.exists(movedRetained))
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
    }

    @Test func pendingDuplicateJournalRechecksRetainedMetadataBeforeMove() async throws {
        let f = try CleanerFixture()
        let old = try f.install("Editor 5", id: "test.example.editor", version: "5.0")
        let retained = try f.install("Editor 6", id: "test.example.editor", version: "6.0")
        let group = try await f.duplicateGroup(containing: old)
        let review = try await f.service.reviewDuplicate(groupID: group.id, targetID: old.path, retainedID: retained.path)
        let proof = try #require(review.duplicateProof)
        let candidate = try #require(review.candidates.first)
        let batch = try await f.journal.beginDuplicate(proof: proof, candidate: candidate)
        let info = retained.appendingPathComponent("Contents/Info.plist")
        let values = try PropertyListSerialization.propertyList(from: Data(contentsOf: info), format: nil)
        var plist = try #require(values as? [String: Any])
        plist["CFBundleVersion"] = "changed"
        let replacement = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let trash = f.trash
        await #expect(throws: ApplicationCleanupJournalError.duplicateRetainedChanged) {
            try await f.journal.move(candidate: candidate, batchID: batch, mutation: ApplicationTrashMutation(trashDirectory: { _ in trash }),
                                     duplicateDiscoveryApprovals: [], validate: { try replacement.write(to: info) })
        }
        let result = try await f.journal.finish(batchID: batch)
        #expect(result.status == .failed && f.exists(old) && f.exists(retained))
        #expect(ApplicationFileIdentity.read(at: retained) == proof.retained.identity)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
    }

    @Test func pendingDuplicateJournalRechecksTargetExecutableBeforeMove() async throws {
        let f = try CleanerFixture()
        let old = try f.install("Editor 5", id: "test.example.editor", version: "5.0")
        let retained = try f.install("Editor 6", id: "test.example.editor", version: "6.0")
        let group = try await f.duplicateGroup(containing: old)
        let review = try await f.service.reviewDuplicate(groupID: group.id, targetID: old.path, retainedID: retained.path)
        let proof = try #require(review.duplicateProof)
        let candidate = try #require(review.candidates.first)
        let batch = try await f.journal.beginDuplicate(proof: proof, candidate: candidate)
        let executable = try #require(proof.target.executableURL)
        let replacement = Data("#!/bin/sh\nexit 42\n".utf8)
        let trash = f.trash
        await #expect(throws: ApplicationCleanupJournalError.duplicateTargetChanged) {
            try await f.journal.move(candidate: candidate, batchID: batch, mutation: ApplicationTrashMutation(trashDirectory: { _ in trash }),
                                     duplicateDiscoveryApprovals: [], validate: { try replacement.write(to: executable) })
        }
        let result = try await f.journal.finish(batchID: batch)
        #expect(result.status == .failed && f.exists(old) && f.exists(retained))
        #expect(ApplicationFileIdentity.read(at: old) == proof.target.identity)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
    }

    @Test func prooflessLegacyDuplicatePendingIsRecoveredWithoutReplayingRemoval() async throws {
        let f = try CleanerFixture()
        let old = try f.install("Editor 5", id: "test.example.editor", version: "5.0")
        let app = try await f.fact(old)
        let review = try await f.service.review(app)
        let candidate = try #require(review.candidates.first)
        let batch = try await f.journal.begin(target: app, kind: .uninstall, candidates: [candidate])
        let data = try #require(f.memory.read())
        let decoded = try JSONSerialization.jsonObject(with: data)
        var record = try #require(decoded as? [String: Any])
        var pending = try #require(record["pending"] as? [String: Any])
        pending["kind"] = "duplicate"
        record["pending"] = pending
        try f.memory.write(expected: data, replacement: JSONSerialization.data(withJSONObject: record))
        let trash = f.trash
        let mutation = ApplicationTrashMutation(trashDirectory: { _ in trash })
        #expect(try await f.journal.record().pending?.kind == .duplicate)
        await #expect(throws: ApplicationCleanupJournalError.changed) {
            try await f.journal.move(candidate: candidate, batchID: batch, mutation: mutation, duplicateDiscoveryApprovals: [])
        }
        let recovered = try #require(try await f.journal.reconcile(mutation: mutation))
        #expect(recovered.kind == .duplicate && recovered.target.duplicate == nil && recovered.status == .failed)
        #expect(f.exists(old))
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
    }

    @Test func pendingDuplicateJournalCannotMoveAfterApprovedDiscoveryRootIsRevoked() async throws {
        let f = try CleanerFixture()
        let old = try f.install("Editor 5", id: "test.example.editor", version: "5.0")
        let retained = try f.install("Editor 6", id: "test.example.editor", version: "6.0")
        let extra = f.root.appendingPathComponent("Documents/Approved", isDirectory: true)
        try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: true)
        let approvals = try await f.approveDuplicateRoots([extra])
        let group = try await f.duplicateGroup(containing: old)
        let review = try await f.service.reviewDuplicate(groupID: group.id, targetID: old.path, retainedID: retained.path)
        let proof = try #require(review.duplicateProof)
        let candidate = try #require(review.candidates.first)
        let batch = try await f.journal.beginDuplicate(proof: proof, candidate: candidate)
        var preferences = try await f.journal.record().preferences
        preferences.additionalDiscoveryApprovals = []
        let revoked = preferences
        let journal = f.journal
        let trash = f.trash
        await #expect(throws: ApplicationCleanupJournalError.duplicateApprovalChanged) {
            try await journal.move(candidate: candidate, batchID: batch, mutation: ApplicationTrashMutation(trashDirectory: { _ in trash }),
                                   duplicateDiscoveryApprovals: approvals,
                                   validate: { try await journal.updatePreferences(revoked) })
        }
        let result = try await journal.finish(batchID: batch)
        #expect(result.status == .failed && f.exists(old) && f.exists(retained))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.trash.path).isEmpty)
    }

}
