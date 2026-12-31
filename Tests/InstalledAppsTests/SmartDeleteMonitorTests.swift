import CoreServices
import Foundation
import Testing
@testable import InstalledApps

private final class MonitorFixture {
    let root = URL.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    let files = FileManager.default
    var apps: URL { root.appendingPathComponent("Applications", isDirectory: true) }
    var trash: URL { root.appendingPathComponent(".Trash", isDirectory: true) }

    init() throws {
        try files.createDirectory(at: apps, withIntermediateDirectories: true)
        try files.createDirectory(at: trash, withIntermediateDirectories: false)
    }

    deinit { try? files.removeItem(at: root) }

    @discardableResult
    func install(_ relative: String, id: String = "test.example.smartdelete") throws -> URL {
        let app = apps.appendingPathComponent(relative + ".app", isDirectory: true)
        let executable = app.appendingPathComponent("Contents/MacOS/Sample")
        try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: executable)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try PropertyListEncoder().encode(["CFBundleIdentifier": id, "CFBundleExecutable": "Sample",
                                          "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1"])
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }

    func inventory(_ probe: MonitorProbe) -> InstalledAppsService {
        InstalledAppsService(roots: [apps], supportHome: root, runningApplications: {
            probe.recordScan()
            return []
        })
    }

    func monitor(_ probe: MonitorProbe, journal suppliedJournal: ApplicationCleanupJournal? = nil) async throws -> SmartDeleteMonitor {
        let journal = suppliedJournal ?? MonitorJournalStorage().journal()
        var preferences = ApplicationCleanerPreferences()
        preferences.smartDeleteEnabled = true
        preferences.approvedTrashRoots = [trash]
        try await journal.updatePreferences(preferences)
        let approved = trash
        return SmartDeleteMonitor(inventory: inventory(probe), registry: ApplicationOperationRegistry(), journal: journal,
                                  readProtection: { .init() }, trashDirectory: { _ in approved },
                                  eventSource: { probe.source($0) }, debounce: .milliseconds(40), settlingInterval: 0.04,
                                  tentativeRetry: .milliseconds(70), proposalRecheck: .seconds(20),
                                  publish: { probe.recordState($0) })
    }
}

/// Test-only shared state. Every counter, continuation, and published value
/// is synchronized by the lock; no mutable state escapes it.
private final class MonitorProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [SmartDeleteMonitorState] = []
    private var scans = 0
    private var starts = 0
    private var stops = 0
    private var active: (id: UUID, channel: AsyncStream<Void>.Continuation)?

    var scanCount: Int { lock.withLock { scans } }
    var startCount: Int { lock.withLock { starts } }
    var stopCount: Int { lock.withLock { stops } }
    var latest: SmartDeleteMonitorState? { lock.withLock { states.last } }
    var notificationIDs: [UUID] { lock.withLock { states.flatMap { Array($0.newProposalIDs) } } }

    func recordScan() { lock.withLock { scans += 1 } }
    func recordState(_ state: SmartDeleteMonitorState) { lock.withLock { states.append(state) } }

    func source(_ scopes: [SmartDeleteWatchScope]) -> SmartDeleteEvents {
        let channel = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        lock.withLock {
            starts += 1
            active = (id, channel.continuation)
        }
        return SmartDeleteEvents(changes: channel.stream, stop: {
            channel.continuation.finish()
            self.lock.withLock {
                self.stops += 1
                if self.active?.id == id { self.active = nil }
            }
        })
    }

    func burst(_ count: Int = 1) {
        let channel = lock.withLock { active?.channel }
        for _ in 0..<count { channel?.yield() }
    }
}

private final class MonitorJournalStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var failReads = false

    func journal() -> ApplicationCleanupJournal {
        ApplicationCleanupJournal(read: {
            try self.lock.withLock {
                if self.failReads { throw ApplicationCleanupJournalError.invalidRecord }
                return self.data
            }
        }, write: { expected, replacement in
            try self.lock.withLock {
                guard self.data == expected else { throw ApplicationCleanupJournalError.changed }
                self.data = replacement
            }
        })
    }

    func setFailReads(_ value: Bool) { lock.withLock { failReads = value } }
}

@Suite struct SmartDeleteMonitorTests {
    // Hosted macOS runners can delay a complete inventory scan while concurrent suites perform disk I/O.
    // Keep the behavioral scan-count and coalescing assertions exact while allowing scheduling headroom.
    private func waitFor(_ predicate: () -> Bool, timeout: Duration = .seconds(30)) async throws {
        let deadline = ContinuousClock.now + timeout
        while !predicate(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(predicate(), "Timed out waiting for SmartDelete observation")
    }

    @Test func idleMonitorHasNoPeriodicScansAndBurstOf100EventsCoalesces() async throws {
        let fixture = try MonitorFixture()
        try fixture.install("Sample")
        let probe = MonitorProbe()
        let monitor = try await fixture.monitor(probe)
        await monitor.configure(enabled: true, approvedTrashRoots: [fixture.trash])
        try await waitFor { probe.latest?.monitoring == true && probe.scanCount == 1 }
        try await Task.sleep(for: .milliseconds(250))
        #expect(probe.scanCount == 1)
        let beforeBurst = try #require(probe.latest?.revision)
        probe.burst(100)
        try await waitFor { probe.scanCount >= 2 && (probe.latest?.revision ?? 0) > beforeBurst }
        try await Task.sleep(for: .milliseconds(250))
        #expect(probe.scanCount == 2)
        #expect(probe.startCount == 1)
        print("SmartDelete scan-count probe: idle 250 ms = 0 scans; 100 queued events = \(probe.scanCount - 1) debounced scan(s)")

        await monitor.stop()
        #expect(probe.stopCount == 1 && probe.latest?.monitoring == false)
        probe.burst(100)
        try await Task.sleep(for: .milliseconds(150))
        #expect(probe.scanCount == 2 && probe.latest?.proposals.isEmpty == true)
    }

    @Test func nestedFolderMoveProducesOneProposalAndRestoreInvalidatesIt() async throws {
        let fixture = try MonitorFixture()
        let installed = try fixture.install("Music/Synths/Sample")
        let identity = try #require(ApplicationFileIdentity.read(at: installed))
        let originalParent = fixture.apps.appendingPathComponent("Music", isDirectory: true)
        let movedParent = fixture.trash.appendingPathComponent("Music 2", isDirectory: true)
        let movedApp = movedParent.appendingPathComponent("Synths/Sample.app", isDirectory: true)
        // An unrelated folder contains a malformed app. Recursively scanning
        // Trash would incorrectly make the observation incomplete.
        try fixture.files.createDirectory(at: fixture.trash.appendingPathComponent("Unrelated/Synths/Sample.app"),
                                          withIntermediateDirectories: true)
        let probe = MonitorProbe()
        let monitor = try await fixture.monitor(probe)
        await monitor.configure(enabled: true, approvedTrashRoots: [fixture.trash])
        try await waitFor { probe.latest?.monitoring == true }
        #expect(probe.scanCount == 1 && probe.latest?.proposals.isEmpty == true)

        try fixture.files.moveItem(at: originalParent, to: movedParent)
        probe.burst(20)
        try await waitFor { probe.latest?.proposals.count == 1 }
        let proposal = try #require(probe.latest?.proposals.first)
        #expect(proposal.trash.url.path == movedApp.path && proposal.trash.identity == identity)
        #expect(probe.notificationIDs == [proposal.id])
        #expect(probe.scanCount == 3)
        #expect(fixture.files.fileExists(atPath: fixture.trash.appendingPathComponent("Unrelated/Synths/Sample.app").path))

        let previous = try #require(probe.latest?.revision)
        probe.burst(100)
        try await waitFor { (probe.latest?.revision ?? 0) > previous }
        #expect(probe.latest?.proposals.first?.id == proposal.id)
        #expect(probe.notificationIDs == [proposal.id])

        try fixture.files.moveItem(at: movedParent, to: originalParent)
        probe.burst()
        try await waitFor { probe.latest?.proposals.isEmpty == true }
        #expect(ApplicationFileIdentity.read(at: installed) == identity)
        let secondParent = fixture.trash.appendingPathComponent("Renamed music", isDirectory: true)
        try fixture.files.moveItem(at: originalParent, to: secondParent)
        probe.burst()
        try await waitFor { probe.latest?.proposals.count == 1 }
        let second = try #require(probe.latest?.proposals.first)
        #expect(second.id != proposal.id)
        #expect(probe.notificationIDs == [proposal.id, second.id])
        await monitor.dismiss(second.id)
        #expect(probe.latest?.proposals.isEmpty == true)
        let dismissedRevision = try #require(probe.latest?.revision)
        probe.burst()
        try await waitFor { (probe.latest?.revision ?? 0) > dismissedRevision }
        #expect(probe.latest?.proposals.isEmpty == true)
        #expect(probe.notificationIDs == [proposal.id, second.id])
        await monitor.stop()
    }

    @Test func approvedTrashCannotBeRedirectedDuringMonitoring() async throws {
        let fixture = try MonitorFixture()
        try fixture.install("Sample")
        let unrelated = fixture.root.appendingPathComponent("Other/.Trash", isDirectory: true)
        try fixture.files.createDirectory(at: unrelated, withIntermediateDirectories: true)
        let supported = fixture.trash
        #expect(throws: SmartDeleteMonitorError.invalidTrashRoot) {
            try SmartDeleteTrashRoot.approve(unrelated, resolver: { _ in supported })
        }
        let probe = MonitorProbe()
        let monitor = try await fixture.monitor(probe)
        await monitor.configure(enabled: true, approvedTrashRoots: [fixture.trash])
        try await waitFor { probe.latest?.monitoring == true }
        let oldTrash = fixture.root.appendingPathComponent("Previous Trash", isDirectory: true)
        try fixture.files.moveItem(at: fixture.trash, to: oldTrash)
        try fixture.files.createDirectory(at: fixture.trash, withIntermediateDirectories: false)
        probe.burst()
        try await waitFor { probe.latest?.monitoring == false && probe.latest?.warning != nil }
        #expect(probe.stopCount == 1)
        #expect(probe.latest?.warning == SmartDeleteMonitorError.invalidTrashRoot.localizedDescription)
        #expect(probe.latest?.proposals.isEmpty == true)
        let before = probe.scanCount
        // Saving unrelated settings must not silently grant a new directory
        // lease at the same URL during this monitoring session.
        await monitor.configure(enabled: true, approvedTrashRoots: [fixture.trash])
        #expect(probe.latest?.monitoring == false && probe.startCount == 1)
        #expect(probe.scanCount == before)
        await monitor.configure(enabled: false, approvedTrashRoots: [fixture.trash])
        await monitor.configure(enabled: true, approvedTrashRoots: [fixture.trash])
        try await waitFor { probe.latest?.monitoring == true }
        #expect(probe.startCount == 2 && probe.scanCount == before + 1)

        // Explicitly removing and then re-adding the approval also creates a
        // fresh baseline following a subsequent directory replacement.
        let secondOld = fixture.root.appendingPathComponent("Second previous Trash", isDirectory: true)
        try fixture.files.moveItem(at: fixture.trash, to: secondOld)
        try fixture.files.createDirectory(at: fixture.trash, withIntermediateDirectories: false)
        probe.burst()
        try await waitFor { probe.latest?.monitoring == false && probe.latest?.warning != nil }
        await monitor.configure(enabled: true, approvedTrashRoots: [])
        await monitor.configure(enabled: true, approvedTrashRoots: [fixture.trash])
        try await waitFor { probe.latest?.monitoring == true }
        #expect(probe.startCount == 3)
        await monitor.stop()
    }

    @Test func targetedNestedLookupWith1000UnrelatedTrashFolders() async throws {
        let fixture = try MonitorFixture()
        let installed = try fixture.install("Music/Synths/Sample")
        let probe = MonitorProbe()
        let snapshot = try await fixture.inventory(probe).refresh()
        let app = try #require(snapshot.applications.first)
        let identity = try #require(app.identity)
        let hints = SmartDeleteNestedTrashHint.capture(app, roots: [fixture.apps])
        #expect(hints.count == 2)
        for index in 0..<1_000 {
            try fixture.files.createDirectory(at: fixture.trash.appendingPathComponent("Unrelated \(index)"), withIntermediateDirectories: false)
        }
        let moved = fixture.trash.appendingPathComponent("Renamed Music", isDirectory: true)
        try fixture.files.moveItem(at: fixture.apps.appendingPathComponent("Music"), to: moved)
        let approvedURL = fixture.trash
        let approved = try SmartDeleteTrashRoot.approve(approvedURL, resolver: { _ in approvedURL })
        let start = ContinuousClock.now
        let copies = try approved.observe(trackedIdentities: [identity], nestedHints: hints)
        let elapsed = start.duration(to: .now)
        #expect(copies.count == 1 && copies.first?.identity == identity)
        #expect(copies.first?.url.path == moved.appendingPathComponent("Synths/\(installed.lastPathComponent)").path)
        print("SmartDelete targeted nested lookup: 1,001 immediate Trash entries, 1 verified bundle, \(elapsed) elapsed")
    }

    @Test func unreadableOrRevokedApprovalPreventsAnyNewObservation() async throws {
        let fixture = try MonitorFixture()
        try fixture.install("Sample")
        let probe = MonitorProbe()
        let storage = MonitorJournalStorage()
        let journal = storage.journal()
        let monitor = try await fixture.monitor(probe, journal: journal)
        await monitor.configure(enabled: true, approvedTrashRoots: [fixture.trash])
        try await waitFor { probe.latest?.monitoring == true }
        let scans = probe.scanCount
        let prior = try #require(probe.latest?.revision)

        storage.setFailReads(true)
        probe.burst()
        try await waitFor { (probe.latest?.revision ?? 0) > prior && probe.latest?.warning != nil }
        // The failed durable authorization read must occur before any
        // inventory work or approved Trash enumeration for this observation.
        #expect(probe.scanCount == scans && probe.latest?.proposals.isEmpty == true)
        storage.setFailReads(false)
        var preferences = try await journal.record().preferences
        preferences.approvedTrashRoots = []
        try await journal.updatePreferences(preferences)
        probe.burst()
        try await waitFor { probe.latest?.monitoring == false && probe.latest?.warning?.contains("Trash approval changed") == true }
        #expect(probe.scanCount == scans && probe.stopCount == 1)
        await monitor.stop()
    }

    @Test func eventFilterIgnoresUnrelatedTrashDocumentsButWakesForNestedMoves() throws {
        let fixture = try MonitorFixture()
        let scopes = [SmartDeleteWatchScope(url: fixture.apps, kind: .applications),
                      SmartDeleteWatchScope(url: fixture.trash, kind: .trash)]
        let fileChange = FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemIsFile)
        let directoryMove = FSEventStreamEventFlags(kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemIsDir)
        #expect(!SmartDeleteEventFilter.relevant(path: fixture.trash.appendingPathComponent("Personal.pdf").path,
                                                flag: fileChange, scopes: scopes))
        #expect(!SmartDeleteEventFilter.relevant(path: fixture.trash.appendingPathComponent("Unrelated/Archive").path,
                                                flag: directoryMove, scopes: scopes))
        #expect(SmartDeleteEventFilter.relevant(path: fixture.trash.appendingPathComponent("Moved Folder").path,
                                               flag: directoryMove, scopes: scopes))
        #expect(SmartDeleteEventFilter.relevant(path: fixture.apps.appendingPathComponent("Utilities/Sample.app").path,
                                               flag: directoryMove, scopes: scopes))
        #expect(SmartDeleteEventFilter.relevant(path: fixture.trash.path,
                                               flag: FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged), scopes: scopes))
    }
}
