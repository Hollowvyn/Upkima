import Foundation
@testable import InstalledApps
import Testing

private enum HealthFixtureError: Error { case changed, subprocess }

private final class HealthFixtureStore: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?

    func read() -> Data? { lock.withLock { data } }
    func write(expected: Data?, replacement: Data) throws {
        try lock.withLock {
            guard expected == data else { throw HealthFixtureError.changed }
            data = replacement
        }
    }
}

/// Real synthetic subprocess holds a SQLite file descriptor across the
/// directory rename. It accesses only the disposable fixture.
private final class HealthHeldDatabase: @unchecked Sendable {
    private let process: Process
    var pid: Int32 { process.processIdentifier }
    var isRunning: Bool { process.isRunning }

    init(database: URL) throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-c", """
            import sqlite3, sys, time
            connection = sqlite3.connect(sys.argv[1])
            connection.execute('CREATE TABLE fixture (value TEXT)')
            connection.execute('INSERT INTO fixture VALUES (?)', ('history',))
            connection.commit()
            connection.close()
            with open(sys.argv[1], 'rb'):
                print('ready', flush=True)
                time.sleep(120)
            """, database.path]
        let ready = Pipe()
        child.standardOutput = ready
        child.standardError = FileHandle.nullDevice
        child.standardInput = FileHandle.nullDevice
        try child.run()
        let signal = ready.fileHandleForReading.readData(ofLength: 6)
        guard signal == Data("ready\n".utf8) else {
            if child.isRunning { child.terminate() }
            throw HealthFixtureError.subprocess
        }
        process = child
    }

    deinit { if process.isRunning { process.terminate() } }

    func quit() async -> Bool {
        if process.isRunning { process.terminate() }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while process.isRunning, clock.now < deadline {
            do { try await clock.sleep(for: .milliseconds(50)) }
            catch { return false }
        }
        return !process.isRunning
    }
}

private actor HealthFixtureState {
    private var protection = ApplicationCleanerProtection()
    private var running: [RunningApplicationFact] = []
    private var holder: HealthHeldDatabase?
    private var diagnosticOverride: ApplicationOpenFileEvidence?
    private var sourceOverride: ApplicationOpenFileEvidence?
    private var sourceHook: (@Sendable () async -> Void)?
    private(set) var quitCount = 0

    func settings() -> ApplicationCleanerProtection { protection }
    func processes() -> [RunningApplicationFact] { running }
    func setProtection(_ value: ApplicationCleanerProtection) { protection = value }
    func setRunning(_ value: [RunningApplicationFact]) { running = value }
    func useDiagnosticEvidence(_ evidence: ApplicationOpenFileEvidence?) { diagnosticOverride = evidence }
    func useSourceEvidence(_ evidence: ApplicationOpenFileEvidence?) { sourceOverride = evidence }
    func useSourceHook(_ hook: (@Sendable () async -> Void)?) { sourceHook = hook }

    func bind(_ process: HealthHeldDatabase, app: InstalledApplication) {
        holder = process
        running = [.init(processID: process.pid, bundleID: app.bundleID, url: app.url, executableURL: app.executableURL)]
    }

    func quit(_ app: InstalledApplication) async -> Bool {
        quitCount += 1
        if let holder, !(await holder.quit()) { return false }
        running.removeAll { $0.bundleID == app.bundleID && $0.url == app.url }
        return true
    }

    func diagnostic(processIDs: Set<Int32>, roots: [URL]) async throws -> ApplicationOpenFileEvidence {
        if let diagnosticOverride { return diagnosticOverride }
        return try await ApplicationOpenFileInspector.inspect(processIDs: processIDs, authorizedRoots: roots)
    }

    func source(url: URL, identity: ApplicationDataIdentity, root: URL, rootIdentity: ApplicationDataIdentity) async throws -> ApplicationOpenFileEvidence {
        if let sourceHook { await sourceHook() }
        if let sourceOverride { return sourceOverride }
        return try await ApplicationHealthSourceOpenInspector.inspect(source: url, identity: identity,
                                                                      trashRoot: root, trashRootIdentity: rootIdentity)
    }
}

private final class HealthServiceFixture {
    let root: URL
    let applications: URL
    let library: URL
    let trash: URL
    let state: HealthFixtureState
    let inventory: InstalledAppsService
    let registry: ApplicationOperationRegistry
    let cleanup: ApplicationCleanupJournal
    let journal: ApplicationHealthRecoveryJournal
    let inspector: ApplicationHealthInspector
    let mutation: ApplicationHealthRecoveryMutation
    let service: ApplicationHealthService
    private let files = FileManager.default

    init() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        let applications = root.appendingPathComponent("Applications", isDirectory: true)
        let library = root.appendingPathComponent("Library", isDirectory: true)
        let trash = root.appendingPathComponent(".Trash", isDirectory: true)
        self.root = root
        self.applications = applications
        self.library = library
        self.trash = trash
        for directory in [applications, library.appendingPathComponent("Application Support"), library.appendingPathComponent("Preferences"), trash] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let state = HealthFixtureState()
        self.state = state
        let registry = ApplicationOperationRegistry()
        self.registry = registry
        let inventory = InstalledAppsService(roots: [applications], supportHome: root, runningApplications: { await state.processes() })
        self.inventory = inventory
        let store = HealthFixtureStore()
        let cleanup = ApplicationCleanupJournal(read: { store.read() }, write: { try store.write(expected: $0, replacement: $1) })
        self.cleanup = cleanup
        let journal = ApplicationHealthRecoveryJournal(cleanup: cleanup)
        self.journal = journal
        let inspector = ApplicationHealthInspector(inventory: inventory, readHistory: { try await cleanup.record().history },
            inspectOpenFiles: { try await state.diagnostic(processIDs: $0, roots: $1) }, trashResolver: { _ in trash })
        self.inspector = inspector
        let mutation = ApplicationHealthRecoveryMutation(trashDirectory: { _ in trash })
        self.mutation = mutation
        service = ApplicationHealthService(inventory: inventory, registry: registry, cleanupJournal: cleanup, journal: journal,
            inspector: inspector, readProtection: { await state.settings() }, mutation: mutation,
            quitApplication: { await state.quit($0) }, inspectSourceOpenFiles: { try await state.source(url: $0, identity: $1, root: $2, rootIdentity: $3) })
    }

    deinit { try? files.removeItem(at: root) }

    func install(_ name: String = "Health Fixture", bundleID: String = "org.fixture.health") throws -> URL {
        let url = applications.appendingPathComponent(name + ".app", isDirectory: true)
        let macOS = url.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try files.createDirectory(at: macOS, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": bundleID, "CFBundleDisplayName": name, "CFBundleExecutable": "Fixture",
                    "CFBundleShortVersionString": "1.0", "CFBundleVersion": "17"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: url.appendingPathComponent("Contents/Info.plist"))
        let executable = macOS.appendingPathComponent("Fixture")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return url
    }

    func fact(_ url: URL) async throws -> InstalledApplication {
        let snapshot = try await inventory.freshSnapshot()
        #expect(!snapshot.incomplete)
        return try #require(snapshot.applications.first(where: { $0.url.path == url.path }))
    }

    func support(for app: InstalledApplication) throws -> URL {
        let url = library.appendingPathComponent("Application Support").appendingPathComponent(app.bundleID, isDirectory: true)
        try files.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    func trashSource(_ support: URL) throws -> URL {
        let url = trash.appendingPathComponent(support.lastPathComponent, isDirectory: true)
        try files.moveItem(at: support, to: url)
        return url
    }

    func approveScope() async throws {
        _ = try await service.approveLibrary(library)
        _ = try await service.approveTrashRoot(trash)
    }

    func exists(_ url: URL) -> Bool { files.fileExists(atPath: url.path) }

    /// Deterministic directly observed evidence for state/race regressions.
    /// The primary Test B below uses actual targeted lsof instead.
    func inferredCandidate() async throws -> ApplicationHealthRecoveryCandidate {
        let url = try install()
        let app = try await fact(url)
        let original = try support(for: app)
        try Data([1, 2, 3]).write(to: original.appendingPathComponent("History.sqlite"))
        try Data([4, 5]).write(to: original.appendingPathComponent("History.sqlite-wal"))
        try Data([6, 7]).write(to: original.appendingPathComponent("History.sqlite-shm"))
        let source = try trashSource(original)
        await state.setRunning([.init(processID: 501, bundleID: app.bundleID, url: url, executableURL: app.executableURL)])
        await state.useDiagnosticEvidence(.init(paths: [source.appendingPathComponent("History.sqlite")], status: .complete))
        await state.useSourceEvidence(.init(paths: [], status: .complete))
        try await approveScope()
        let scan = try await service.scan(app)
        let candidate = try #require(scan.recoveryCandidates.first)
        #expect(candidate.requiresInferredDestinationConfirmation)
        await state.setRunning([])
        return candidate
    }
}

@Suite struct ApplicationHealthServiceTests {
    @Test func activeDatabaseInTrashNeedsNormalQuitConfirmedLocationAndWholeGroupRestore() async throws {
        let f = try HealthServiceFixture()
        let url = try f.install()
        let app = try await f.fact(url)
        let original = try f.support(for: app)
        let database = original.appendingPathComponent("History.sqlite")
        let holder = try HealthHeldDatabase(database: database)
        // The related group is independently reviewed as one directory;
        // individual WAL/SHM files are never copied or moved separately.
        try Data([9, 2, 1]).write(to: original.appendingPathComponent("History.sqlite-wal"))
        try Data([3, 1, 7]).write(to: original.appendingPathComponent("History.sqlite-shm"))
        let source = try f.trashSource(original)
        let identity = try #require(ApplicationDataIdentity.read(at: source))
        await f.state.bind(holder, app: app)
        try await f.approveScope()
        let scan = try await f.service.scan(app)
        #expect(scan.findings.contains(where: { $0.kind == .activeTrashDatabase && $0.severity == .urgent }))
        let candidate = try #require(scan.recoveryCandidates.first(where: { $0.sourceURL.path == source.path }))
        #expect(candidate.kind == .applicationSupportDirectory && candidate.destinationURL.path == original.path)
        #expect(candidate.requiresInferredDestinationConfirmation)
        #expect(candidate.openedPaths.contains(where: { $0.lastPathComponent == "History.sqlite" }))
        let handles = try await ApplicationHealthSourceOpenInspector.inspect(source: source, identity: identity,
            trashRoot: candidate.trashRoot, trashRootIdentity: candidate.trashRootIdentity)
        #expect(!handles.paths.isEmpty)
        let runningReview = try await f.service.reviewRecovery(candidate)
        #expect(runningReview.requiresQuit && runningReview.canQuit && !runningReview.canRestore)
        await #expect(throws: ApplicationHealthRecoveryError.self) {
            try await f.service.restore(runningReview, confirmedOriginalLocation: true)
        }
        let reviewed = try await f.service.quitAndReview(runningReview)
        #expect(reviewed.canRestore && !holder.isRunning && !reviewed.requiresQuit)
        #expect(await f.state.quitCount == 1)
        await #expect(throws: ApplicationHealthRecoveryError.confirmationRequired) {
            try await f.service.restore(reviewed, confirmedOriginalLocation: false)
        }
        #expect(!f.exists(original) && f.exists(source))
        let expectedDatabase = try Data(contentsOf: source.appendingPathComponent("History.sqlite"))
        let expectedWAL = try Data(contentsOf: source.appendingPathComponent("History.sqlite-wal"))
        let expectedSHM = try Data(contentsOf: source.appendingPathComponent("History.sqlite-shm"))
        // A newer destination created after review must survive unchanged.
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
        let newer = original.appendingPathComponent("Newer.sqlite")
        try Data([8, 8]).write(to: newer)
        let conflict = try await f.service.reviewRecovery(candidate)
        #expect(!conflict.canRestore && conflict.protectionReason != nil)
        await #expect(throws: ApplicationHealthRecoveryError.self) {
            try await f.service.restore(reviewed, confirmedOriginalLocation: true)
        }
        #expect(try Data(contentsOf: newer) == Data([8, 8]))
        #expect(f.exists(source) && f.exists(newer))
        let preserved = f.root.appendingPathComponent("Preserved Newer Data", isDirectory: true)
        try FileManager.default.moveItem(at: original, to: preserved)
        let fresh = try await f.service.reviewRecovery(candidate)
        #expect(fresh.canRestore)
        let restored = try await f.service.restore(fresh, confirmedOriginalLocation: true)
        #expect(restored.outcome == .restored && restored.confirmedOriginalLocation)
        #expect(restored.receipt?.restoredIdentity.file == identity.file)
        #expect(!f.exists(source) && f.exists(original) && f.exists(preserved))
        #expect(try Data(contentsOf: original.appendingPathComponent("History.sqlite")) == expectedDatabase)
        #expect(try Data(contentsOf: original.appendingPathComponent("History.sqlite-wal")) == expectedWAL)
        #expect(try Data(contentsOf: original.appendingPathComponent("History.sqlite-shm")) == expectedSHM)
        let catalog = try await f.service.catalog()
        #expect(catalog.pending == nil && catalog.history.first?.outcome == .restored)
    }

    @Test func preferenceOpenCheckSelectsOnlyTheExactTrashLeaf() async throws {
        let f = try HealthServiceFixture()
        let preference = f.trash.appendingPathComponent("org.fixture.health.plist")
        let unrelated = f.trash.appendingPathComponent("unrelated.txt")
        try Data([1, 2, 3]).write(to: preference)
        try Data([4, 5]).write(to: unrelated)
        let identity = try #require(ApplicationDataIdentity.read(at: preference))
        let rootIdentity = try #require(ApplicationDataIdentity.read(at: f.trash))
        let other = try FileHandle(forReadingFrom: unrelated)
        defer { try? other.close() }
        let held = try FileHandle(forReadingFrom: preference)
        let opened = try await ApplicationHealthSourceOpenInspector.inspect(source: preference, identity: identity,
            trashRoot: f.trash, trashRootIdentity: rootIdentity)
        try held.close()
        #expect(opened.paths.contains(where: { $0.lastPathComponent == preference.lastPathComponent }))
        let closed = try await ApplicationHealthSourceOpenInspector.inspect(source: preference, identity: identity,
            trashRoot: f.trash, trashRootIdentity: rootIdentity)
        #expect(closed.status == .complete && closed.paths.isEmpty)
    }

    @Test func exactSourceOpenCheckUnavailableAndNewOpenHandleBlockRecovery() async throws {
        let f = try HealthServiceFixture()
        let candidate = try await f.inferredCandidate()
        await f.state.useSourceEvidence(.init(paths: [], status: .unavailable))
        let unavailable = try await f.service.reviewRecovery(candidate)
        #expect(!unavailable.canRestore && unavailable.protectionReason != nil)
        await f.state.useSourceEvidence(.init(paths: [], status: .complete))
        let reviewed = try await f.service.reviewRecovery(candidate)
        #expect(reviewed.canRestore)
        let db = candidate.sourceURL.appendingPathComponent("History.sqlite-wal")
        await f.state.useSourceEvidence(.init(paths: [db], status: .partial))
        await #expect(throws: ApplicationHealthRecoveryError.self) {
            try await f.service.restore(reviewed, confirmedOriginalLocation: true)
        }
        #expect(f.exists(candidate.sourceURL) && !f.exists(candidate.destinationURL))
        let stopped = try await f.service.catalog()
        #expect(stopped.pending == nil && stopped.history.first?.outcome == .failed)
        // The saved direct observation survives the failed attempt. An
        // independent fresh preview and confirmation get a new operation ID.
        await f.state.useSourceEvidence(.init(paths: [], status: .complete))
        let retry = try await f.service.reviewRecovery(candidate)
        #expect(retry.canRestore)
        let restored = try await f.service.restore(retry, confirmedOriginalLocation: true)
        #expect(restored.outcome == .restored && restored.id != stopped.history.first?.id)
        #expect(!f.exists(candidate.sourceURL) && f.exists(candidate.destinationURL))
    }

    @Test func revocationDuringFinalSourceCheckPreventsAnyRestore() async throws {
        let f = try HealthServiceFixture()
        let candidate = try await f.inferredCandidate()
        let review = try await f.service.reviewRecovery(candidate)
        #expect(review.canRestore)
        let inspector = f.inspector
        let root = f.trash
        await f.state.useSourceHook { await inspector.revokeTrashRoot(root) }
        await #expect(throws: ApplicationHealthRecoveryError.self) {
            try await f.service.restore(review, confirmedOriginalLocation: true)
        }
        #expect(f.exists(candidate.sourceURL) && !f.exists(candidate.destinationURL))
        #expect((await f.service.approvals()).trashRoots.isEmpty)
        let catalog = try await f.service.catalog()
        #expect(catalog.pending == nil && catalog.history.first?.outcome == .failed)
    }

    @Test func changedNestedGroupAndUserProtectionInvalidateConfirmedReview() async throws {
        let f = try HealthServiceFixture()
        let candidate = try await f.inferredCandidate()
        let first = try await f.service.reviewRecovery(candidate)
        #expect(first.canRestore)
        let wal = candidate.sourceURL.appendingPathComponent("History.sqlite-wal")
        let sourceIdentity = try #require(ApplicationDataIdentity.read(at: candidate.sourceURL))
        let handle = try FileHandle(forWritingTo: wal)
        try handle.write(contentsOf: Data([4, 6]))
        try handle.close()
        #expect(ApplicationDataIdentity.read(at: candidate.sourceURL) == sourceIdentity)
        await #expect(throws: ApplicationHealthRecoveryError.self) {
            try await f.service.restore(first, confirmedOriginalLocation: true)
        }
        #expect(f.exists(candidate.sourceURL) && !f.exists(candidate.destinationURL))
        let fresh = try await f.service.reviewRecovery(candidate)
        #expect(fresh.canRestore)
        await f.state.setProtection(ApplicationCleanerProtection(userProtectedDirectories: [candidate.destinationURL.path]))
        await #expect(throws: ApplicationHealthRecoveryError.self) {
            try await f.service.restore(fresh, confirmedOriginalLocation: true)
        }
        #expect(f.exists(candidate.sourceURL) && !f.exists(candidate.destinationURL))
        #expect(try await f.service.catalog().pending == nil)
    }

    @Test func newlyInstalledRelatedCopyAndReplacedTrashSourceInvalidateEvidence() async throws {
        let f = try HealthServiceFixture()
        let candidate = try await f.inferredCandidate()
        let other = try f.install("Second Fixture", bundleID: candidate.target.bundleID)
        let shared = try await f.service.reviewRecovery(candidate)
        #expect(!shared.canRestore && shared.protectionReason != nil)
        let parkedOther = f.root.appendingPathComponent("Parked Second.app", isDirectory: true)
        try FileManager.default.moveItem(at: other, to: parkedOther)
        let parkedSource = f.root.appendingPathComponent("Parked Source", isDirectory: true)
        try FileManager.default.moveItem(at: candidate.sourceURL, to: parkedSource)
        try FileManager.default.createSymbolicLink(at: candidate.sourceURL, withDestinationURL: parkedSource)
        let changed = try await f.service.reviewRecovery(candidate)
        #expect(!changed.canRestore)
        #expect(f.exists(parkedSource) && f.exists(parkedOther) && !f.exists(candidate.destinationURL))
    }
}
