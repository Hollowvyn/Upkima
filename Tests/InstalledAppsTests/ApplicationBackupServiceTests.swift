import Darwin
import Foundation
@testable import InstalledApps
import Testing

private enum BackupFixtureError: Error { case changed }

private final class BackupFixtureStore: @unchecked Sendable {
    private let lock = NSLock()
    private var payload: Data?

    func read() -> Data? { lock.withLock { payload } }

    func write(expected: Data?, replacement: Data) throws {
        try lock.withLock {
            guard expected == payload else { throw BackupFixtureError.changed }
            payload = replacement
        }
    }
}

private actor BackupFixtureAccess {
    private var roots: ApplicationBackupRootAccess
    private var protection = ApplicationCleanerProtection()
    private var running: [RunningApplicationFact] = []
    private var receipt: ComponentReceiptStatus = .unclaimed
    private(set) var quitCount = 0

    init(root: ApplicationBackupRoot) { roots = .init(current: root, approved: [root]) }
    func currentRoots() -> ApplicationBackupRootAccess { roots }
    func settings() -> ApplicationCleanerProtection { protection }
    func processes() -> [RunningApplicationFact] { running }
    func receiptStatus() -> ComponentReceiptStatus { receipt }
    func useRoots(_ access: ApplicationBackupRootAccess) { roots = access }
    func setProtection(_ value: ApplicationCleanerProtection) { protection = value }
    func setRunning(_ value: [RunningApplicationFact]) { running = value }
    func setReceipt(_ value: ComponentReceiptStatus) { receipt = value }
    func quit(_ app: InstalledApplication) -> Bool {
        quitCount += 1
        running.removeAll { $0.bundleID == app.bundleID }
        return true
    }
}

private final class BackupServiceFixture {
    let root: URL
    let applications: URL
    let library: URL
    let trash: URL
    let backupRoot: ApplicationBackupRoot
    let access: BackupFixtureAccess
    let inventory: InstalledAppsService
    let registry: ApplicationOperationRegistry
    let cleanup: ApplicationCleanupJournal
    let journal: ApplicationBackupJournal
    let service: ApplicationBackupService
    let mutation: ApplicationBackupMutation
    private let files = FileManager.default

    init() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.root = root
        let applications = root.appendingPathComponent("Applications", isDirectory: true)
        let library = root.appendingPathComponent("Library", isDirectory: true)
        let trash = root.appendingPathComponent(".Trash", isDirectory: true)
        self.applications = applications
        self.library = library
        self.trash = trash
        for directory in [applications, library, trash] { try files.createDirectory(at: directory, withIntermediateDirectories: true) }
        let trashURL = trash
        let mutation = ApplicationBackupMutation(trashDirectory: { _ in trashURL })
        self.mutation = mutation
        let backupRoot = try mutation.makeDefaultRoot(library: library)
        self.backupRoot = backupRoot
        let state = BackupFixtureAccess(root: backupRoot)
        access = state
        let registry = ApplicationOperationRegistry()
        self.registry = registry
        let inventory = InstalledAppsService(roots: [applications], supportHome: root,
                                             runningApplications: { await state.processes() },
                                             componentReceiptCheck: { _ in await state.receiptStatus() })
        self.inventory = inventory
        let store = BackupFixtureStore()
        let cleanup = ApplicationCleanupJournal(read: { store.read() }, write: { try store.write(expected: $0, replacement: $1) })
        self.cleanup = cleanup
        let journal = ApplicationBackupJournal(cleanup: cleanup)
        self.journal = journal
        service = ApplicationBackupService(inventory: inventory, registry: registry, cleanupJournal: cleanup,
            journal: journal, readProtection: { await state.settings() }, readRoots: { await state.currentRoots() }, mutation: mutation)
    }

    deinit { try? files.removeItem(at: root) }

    func install(_ name: String = "Fixture", bundleID: String = "org.fixture.backup", version: String = "1.0",
                 parent: URL? = nil, appStore: Bool = false) throws -> URL {
        let app = (parent ?? applications).appendingPathComponent(name + ".app", isDirectory: true)
        let macOS = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        try files.createDirectory(at: macOS, withIntermediateDirectories: true)
        try files.createDirectory(at: resources, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": bundleID, "CFBundleDisplayName": name, "CFBundleExecutable": "Fixture",
                    "CFBundleShortVersionString": version, "CFBundleVersion": "17"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let executable = macOS.appendingPathComponent("Fixture")
        try Data("#!/bin/sh\nexit 17\n".utf8).write(to: executable)
        guard chmod(executable.path, 0o751) == 0 else { throw BackupFixtureError.changed }
        let asset = resources.appendingPathComponent("asset.bin")
        try Data([4, 7, 1, 9]).write(to: asset)
        try files.createSymbolicLink(atPath: resources.appendingPathComponent("Asset Link").path, withDestinationPath: "asset.bin")
        if appStore {
            let receipt = app.appendingPathComponent("Contents/_MASReceipt/receipt")
            try files.createDirectory(at: receipt.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([5]).write(to: receipt)
        }
        return app
    }

    func fact(_ url: URL) async throws -> InstalledApplication {
        let snapshot = try await inventory.freshSnapshot()
        #expect(!snapshot.incomplete)
        return try #require(snapshot.applications.first(where: { $0.url.path == url.path }))
    }

    func approveDiscovery(_ directory: URL) async throws {
        let approval = try await inventory.approveDiscoveryRoot(directory)
        var settings = try await cleanup.record().preferences
        settings.additionalDiscoveryApprovals = [approval]
        try await cleanup.updatePreferences(settings)
        await inventory.applyDiscoveryApprovals([approval])
    }

    /// Seed the exact durable archive format previously created by v2.7.0.
    /// The production service now operates only on these existing archives.
    func stageLegacyArchive(_ url: URL) async throws -> ApplicationBackupVerifiedCreate {
        let app = try await fact(url)
        let identity = try #require(ApplicationDataIdentity.read(at: url))
        let source = try ApplicationBackupSource(application: app, identity: identity)
        let plan = try mutation.prepareCreate(source: source, root: backupRoot)
        try await journal.beginCreate(plan)
        let workspace = try mutation.makeCreateWorkspace(plan)
        let archive = try await ApplicationArchiveCodec().create(source: url, identity: identity,
            workspace: workspace.url, workspaceIdentity: workspace.identity)
        let verified = try mutation.verifyCreateStage(plan, workspace: workspace, archive: archive)
        try await journal.markCreateVerified(verified)
        return verified
    }

    func seedExistingArchive(_ url: URL) async throws -> ApplicationBackupEntry {
        let verified = try await stageLegacyArchive(url)
        let entry = try mutation.publishCreate(verified)
        try await journal.commitCreate(entry, operationID: verified.plan.id)
        return entry
    }

    func reopenService() -> ApplicationBackupService {
        let resumed = ApplicationBackupJournal(cleanup: cleanup)
        let state = access
        return ApplicationBackupService(inventory: inventory, registry: registry, cleanupJournal: cleanup,
            journal: resumed, readProtection: { await state.settings() }, readRoots: { await state.currentRoots() }, mutation: mutation)
    }

    func park(_ app: URL) throws -> URL {
        let parked = root.appendingPathComponent("Parked-" + UUID().uuidString + ".app", isDirectory: true)
        try files.moveItem(at: app, to: parked)
        return parked
    }

    func exists(_ url: URL) -> Bool { files.fileExists(atPath: url.path) }
}

@Suite struct ApplicationBackupServiceTests {
    @Test func verifiedArchiveAndExplicitRestorePreserveBundleAndLeavePersonalData() async throws {
        let f = try BackupServiceFixture()
        let app = try f.install()
        let original = try #require(ApplicationDataIdentity.read(at: app))
        let preferences = f.library.appendingPathComponent("Preferences/org.fixture.backup.plist")
        try FileManager.default.createDirectory(at: preferences.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([8, 2]).write(to: preferences)
        let entry = try await f.seedExistingArchive(app)
        #expect(entry.manifest.source.originalURL.path == app.path && entry.manifest.source.identity == original)
        #expect(entry.manifest.source.bundleID == "org.fixture.backup" && entry.manifest.source.build == "17")
        #expect(entry.isVerified && entry.manifest.integrity.archiveBytes > 0)
        #expect(f.exists(entry.archiveURL) && f.exists(entry.manifestURL) && f.exists(app))
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: entry.directoryURL.path)) == ["archive.zip", "manifest.json"])
        #expect(try Data(contentsOf: preferences) == Data([8, 2]))
        let verified = try await f.service.verify(entry.id)
        #expect(verified.lastVerification.status == .verified)
        let occupied = try await f.service.reviewRestore(entry.id)
        #expect(!occupied.canRestore)
        let parked = try f.park(app)
        let review = try await f.service.reviewRestore(entry.id)
        #expect(review.canRestore && review.destination.path == app.path)
        let restored = try await f.service.restore(review)
        #expect(restored.entryID == entry.id && restored.destinationURL.path == app.path)
        #expect(f.exists(app) && f.exists(parked) && f.exists(entry.archiveURL))
        let fingerprint = try await ApplicationArchiveCodec().fingerprint(bundle: app, identity: restored.restoredIdentity)
        #expect(fingerprint == entry.manifest.integrity.bundleFingerprint)
        #expect(try Data(contentsOf: app.appendingPathComponent("Contents/MacOS/Fixture")) == Data("#!/bin/sh\nexit 17\n".utf8))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: app.appendingPathComponent("Contents/Resources/Asset Link").path) == "asset.bin")
        #expect(try Data(contentsOf: preferences) == Data([8, 2]))
        let catalog = try await f.service.catalog()
        #expect(catalog.pending == nil && catalog.entries.count == 1)
        #expect(catalog.history.map(\.kind) == [.restore, .create])
    }

    @Test func restoreReviewCannotOverwriteReplacementOrNewManagedClaim() async throws {
        let f = try BackupServiceFixture()
        let app = try f.install()
        let entry = try await f.seedExistingArchive(app)
        let parked = try f.park(app)
        let review = try await f.service.reviewRestore(entry.id)
        #expect(review.canRestore)
        let replacement = try f.install(version: "2.0")
        let identity = try #require(ApplicationFileIdentity.read(at: replacement))
        await #expect(throws: ApplicationBackupError.self) { try await f.service.restore(review) }
        #expect(ApplicationFileIdentity.read(at: replacement) == identity)
        #expect(f.exists(entry.archiveURL) && f.exists(parked))
        #expect(try await f.service.catalog().pending == nil)
        _ = try f.park(replacement)
        await f.access.setReceipt(.claimed)
        let claimed = try await f.service.reviewRestore(entry.id)
        #expect(!claimed.canRestore && claimed.protectionReason != nil)
        #expect(!f.exists(app) && f.exists(entry.archiveURL))
    }

    @Test func changedNestedPrivateExtractionIsNeverPublished() async throws {
        let f = try BackupServiceFixture()
        let app = try f.install()
        let entry = try await f.seedExistingArchive(app)
        _ = try f.park(app)
        let review = try await f.service.reviewRestore(entry.id)
        #expect(review.canRestore)
        let journal = f.journal
        await #expect(throws: ApplicationBackupError.self) {
            try await f.service.restore(review, progress: { progress in
                guard progress.phase == .restoring,
                      let pending = try? await journal.catalog().pending,
                      case .restore(let verified) = pending.verified else { return }
                let nested = verified.extracted.url.appendingPathComponent("Contents/Resources/asset.bin")
                try? Data([4, 7, 2, 9]).write(to: nested)
            })
        }
        let catalog = try await f.service.catalog()
        let pending = try #require(catalog.pending)
        #expect(pending.phase == .needsReview && !f.exists(app) && f.exists(entry.archiveURL))
        let closed = try await f.service.closeUnresolved(pending.id)
        #expect(closed.pending == nil && closed.history.first?.outcome == .acknowledgedUnresolved)
    }

    @Test func existingArchivesRemainAvailableAndExplicitTrashRespectsUserProtection() async throws {
        let f = try BackupServiceFixture()
        let app = try f.install()
        let first = try await f.seedExistingArchive(app)
        let second = try await f.seedExistingArchive(app)
        // Old retention metadata still decodes and remains untouched. It
        // confers no new service effect or automatic deletion authority.
        try await f.journal.setRetention(1)
        let legacy = try await f.service.catalog()
        #expect(legacy.retentionCount == 1 && legacy.entries.count == 2)
        #expect(f.exists(first.archiveURL) && f.exists(second.archiveURL) && f.exists(app))
        let review = try await f.service.reviewRemoval(first.id)
        await f.access.setProtection(ApplicationCleanerProtection(userProtectedDirectories: [first.directoryURL.path]))
        await #expect(throws: ApplicationBackupError.self) { try await f.service.remove(review) }
        #expect(f.exists(first.archiveURL) && f.exists(second.archiveURL))
        await f.access.setProtection(ApplicationCleanerProtection())
        let receipt = try await f.service.remove(try await f.service.reviewRemoval(first.id))
        #expect(receipt.entryID == first.id && receipt.trashURL.deletingLastPathComponent().path == f.trash.path)
        #expect(!f.exists(first.directoryURL) && f.exists(receipt.trashURL) && f.exists(second.archiveURL) && f.exists(app))
        let after = try await f.service.catalog()
        #expect(after.entries.first(where: { $0.id == first.id })?.isRemoved == true)
        #expect(after.entries.first(where: { $0.id == second.id })?.isVerified == true)
        #expect(after.history.first?.kind == .removal && after.pending == nil)
    }

    @Test func existingHistoricalArchiveRemainsAvailableWithoutRelocatingItsSource() async throws {
        let f = try BackupServiceFixture()
        let history = f.root.appendingPathComponent("Documents/Maintenance Backups", isDirectory: true)
        let old = try f.install("Editor 5", bundleID: "org.fixture.editor", version: "5.0", parent: history)
        let active = try f.install("Editor 6", bundleID: "org.fixture.editor", version: "6.0")
        try await f.approveDiscovery(history)
        let original = try #require(ApplicationFileIdentity.read(at: old))
        let entry = try await f.seedExistingArchive(old)
        #expect(entry.manifest.source.isHistoricalBackup && entry.manifest.source.originalURL.path == old.path)
        let verified = try await f.service.verify(entry.id)
        #expect(verified.isVerified && ApplicationFileIdentity.read(at: old) == original)
        #expect(f.exists(active) && f.exists(entry.archiveURL))
        #expect(try await f.service.catalog().history.map(\.kind) == [.create])
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.trash.path).isEmpty)
    }

    @Test func interruptedLegacySourceMoveCanBeObservedWithoutStartingAnotherRemoval() async throws {
        let f = try BackupServiceFixture()
        let directory = f.root.appendingPathComponent("Documents/Maintenance Backups", isDirectory: true)
        let old = try f.install("Editor 5", bundleID: "org.fixture.editor", version: "5.0", parent: directory)
        try await f.approveDiscovery(directory)
        let entry = try await f.seedExistingArchive(old)
        // Simulate a v2.7.0 source move completed just before its journal
        // commit. The revised service observes the old exact receipt only.
        let plan = try f.mutation.prepareLooseRemoval(entry: entry)
        try await f.journal.beginLooseRemoval(plan)
        let moved = try f.mutation.removeLooseSource(plan)
        let resumed = f.reopenService()
        let recovered = try await resumed.recover()
        #expect(recovered.pending == nil && recovered.history.first?.kind == .sourceRemoval)
        #expect(recovered.history.first?.outcome == .committed && recovered.entries.first?.isVerified == true)
        #expect(!f.exists(old) && f.exists(moved.trashURL) && f.exists(entry.archiveURL))
    }

    @Test func existingManagedArchiveDoesNotGrantUnsafeRestore() async throws {
        let f = try BackupServiceFixture()
        let app = try f.install(appStore: true)
        let entry = try await f.seedExistingArchive(app)
        #expect(entry.manifest.source.source == .appStore && f.exists(app))
        _ = try f.park(app)
        let review = try await f.service.reviewRestore(entry.id)
        #expect(!review.canRestore && review.protectionReason != nil)
        #expect(f.exists(entry.archiveURL) && !f.exists(app))
    }

    @Test func concurrentUpdateAndRunningCopyBlockExistingArchiveRestore() async throws {
        let f = try BackupServiceFixture()
        let app = try f.install()
        let entry = try await f.seedExistingArchive(app)
        let parked = try f.park(app)
        let review = try await f.service.reviewRestore(entry.id)
        #expect(review.canRestore)
        let ticket = try #require(await f.registry.reserve(kind: .update, url: app, bundleID: entry.manifest.source.bundleID))
        await #expect(throws: ApplicationBackupError.busy) { try await f.service.restore(review) }
        await f.registry.release(ticket)
        await f.access.setRunning([.init(processID: 987, bundleID: entry.manifest.source.bundleID)])
        let running = try await f.service.reviewRestore(entry.id)
        #expect(!running.canRestore)
        let catalog = try await f.service.catalog()
        #expect(catalog.entries.count == 1 && catalog.history.map(\.kind) == [.create] && catalog.pending == nil)
        #expect(!f.exists(app) && f.exists(parked) && f.exists(entry.archiveURL))
    }

    @Test func legacyPublishedArchiveCanBeObservedAndCommittedWithoutRecreatingIt() async throws {
        let f = try BackupServiceFixture()
        let app = try f.install()
        let verified = try await f.stageLegacyArchive(app)
        let entry = try f.mutation.publishCreate(verified)
        let resumed = f.reopenService()
        let result = try await resumed.recover()
        #expect(result.pending == nil && result.entries.count == 1 && result.history.first?.outcome == .committed)
        #expect(result.entries.first?.id == entry.id && f.exists(entry.archiveURL) && f.exists(app))
        #expect(ApplicationDataIdentity.read(at: entry.archiveURL) == entry.archiveIdentity)
    }

    @Test func legacyStagingKeepsSourceAndRequiresObservationOnlyRecovery() async throws {
        let f = try BackupServiceFixture()
        let app = try f.install()
        let verified = try await f.stageLegacyArchive(app)
        let access = f.access
        let backupRoot = f.backupRoot
        await access.useRoots(.init(current: nil, approved: [backupRoot]))
        let resumed = f.reopenService()
        let pending = try #require(try await resumed.catalog().pending)
        #expect(pending.phase == .verified && pending.verified != nil)
        #expect(f.exists(app) && !f.exists(verified.plan.destinationURL))
        // Normal Quit & Review is also an application effect. It cannot
        // bypass an unresolved archive operation through another service.
        let application = try await f.fact(app)
        await access.setProtection(ApplicationCleanerProtection(protectRunningApplications: false))
        await access.setRunning([.init(processID: 998, bundleID: application.bundleID, url: app)])
        let fixtureTrash = f.trash
        let cleaner = ApplicationCleanerService(inventory: f.inventory, registry: f.registry, journal: f.cleanup,
            readProtection: { await access.settings() }, trash: ApplicationTrashMutation(trashDirectory: { _ in fixtureTrash }),
            quitApplication: { await access.quit($0) }, inspectOpenFiles: { _, _ in .init(paths: [], status: .unavailable) },
            allowManagedRemoval: false)
        let runningReview = try await cleaner.review(application)
        await #expect(throws: ApplicationCleanerError.self) { try await cleaner.quitAndReview(runningReview) }
        #expect(await access.quitCount == 0)
        // Recovery cannot publish a staged archive after the user has changed
        // its location. Explicitly closing preserves unresolved evidence.
        await #expect(throws: ApplicationBackupError.self) { try await resumed.recover() }
        let closed = try await resumed.closeUnresolved(pending.id)
        #expect(closed.pending == nil && closed.history.first?.outcome == .acknowledgedUnresolved)
        #expect(f.exists(app) && !f.exists(verified.plan.destinationURL))
    }

    @Test func changedArchiveVerificationIsPersistedAndRestoreRemainsBlocked() async throws {
        let f = try BackupServiceFixture()
        let app = try f.install()
        let entry = try await f.seedExistingArchive(app)
        try Data([6, 1, 9]).write(to: entry.archiveURL)
        let verified = try await f.service.verify(entry.id)
        #expect(verified.lastVerification.status == .changed && verified.lastVerification.reason != nil)
        let catalog = try await f.service.catalog()
        #expect(catalog.entries.first?.lastVerification.status == .changed && catalog.pending == nil)
        #expect(f.exists(app))
        let review = try await f.service.reviewRestore(entry.id)
        #expect(!review.canRestore)
    }
}
