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
    private var receiptSequence: [ComponentReceiptStatus] = []
    private(set) var quitCount = 0

    init(root: ApplicationBackupRoot) { roots = .init(current: root, approved: [root]) }
    func currentRoots() -> ApplicationBackupRootAccess { roots }
    func settings() -> ApplicationCleanerProtection { protection }
    func processes() -> [RunningApplicationFact] { running }
    func receiptStatus() -> ComponentReceiptStatus {
        if !receiptSequence.isEmpty { return receiptSequence.removeFirst() }
        return receipt
    }
    func useRoots(_ access: ApplicationBackupRootAccess) { roots = access }
    func setProtection(_ value: ApplicationCleanerProtection) { protection = value }
    func setRunning(_ value: [RunningApplicationFact]) { running = value }
    func setReceipt(_ value: ComponentReceiptStatus) { receipt = value }
    func setReceiptSequence(_ values: [ComponentReceiptStatus]) { receiptSequence = values }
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
            journal: journal, readProtection: { await state.settings() }, readRoots: { await state.currentRoots() }, mutation: mutation,
            inspectOpenFiles: { _, _ in .init(paths: [], status: .unavailable) })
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

    func createBackup(_ url: URL) async throws -> ApplicationBackupEntry {
        let app = try await fact(url)
        let review = try await service.reviewCreate(app)
        return try await service.create(review)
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
        let entry = try await f.createBackup(app)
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
        let entry = try await f.createBackup(app)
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
        let entry = try await f.createBackup(app)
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

    @Test func retentionOnlyOffersExactTrashRemovalAndRespectsUserProtection() async throws {
        let f = try BackupServiceFixture()
        let app = try f.install()
        let first = try await f.createBackup(app)
        let second = try await f.createBackup(app)
        let retention = try await f.service.setRetention(1)
        #expect(retention.retentionCandidateIDs == [first.id])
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

    @Test func approvedHistoricalCopyIsArchivedWithoutRelocatingOrRemovingIt() async throws {
        let f = try BackupServiceFixture()
        let history = f.root.appendingPathComponent("Documents/Maintenance Backups", isDirectory: true)
        let old = try f.install("Editor 5", bundleID: "org.fixture.editor", version: "5.0", parent: history)
        let active = try f.install("Editor 6", bundleID: "org.fixture.editor", version: "6.0")
        try await f.approveDiscovery(history)
        let oldFact = try await f.fact(old)
        #expect(oldFact.location == .additional)
        let original = try #require(ApplicationFileIdentity.read(at: old))
        let entry = try await f.createBackup(old)
        #expect(entry.manifest.source.isHistoricalBackup && entry.manifest.source.originalURL.path == old.path)
        #expect(ApplicationFileIdentity.read(at: old) == original && f.exists(active) && f.exists(entry.archiveURL))
        #expect(try await f.service.catalog().history.map(\.kind) == [.create])
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.trash.path).isEmpty)
        let preference = f.library.appendingPathComponent("Preferences/org.fixture.editor.plist")
        try FileManager.default.createDirectory(at: preference.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([7, 2]).write(to: preference)
        // A related active application must be closed before separately
        // approving a historical source move, even with a verified archive.
        await f.access.setRunning([.init(processID: 999, bundleID: "org.fixture.editor", url: active)])
        await #expect(throws: ApplicationBackupError.self) { try await f.service.reviewLooseSourceRemoval(entry.id) }
        await f.access.setRunning([])
        let removal = try await f.service.reviewLooseSourceRemoval(entry.id)
        #expect(f.exists(old) && removal.sourceURL.path == old.path)
        let moved = try await f.service.removeLooseSource(removal)
        #expect(!f.exists(old) && f.exists(moved.trashURL) && f.exists(active) && f.exists(entry.archiveURL))
        #expect(try Data(contentsOf: preference) == Data([7, 2]))
        let catalog = try await f.service.catalog()
        #expect(catalog.entries.first?.isVerified == true && catalog.history.map(\.kind) == [.sourceRemoval, .create])
    }

    @Test func changedNestedHistoricalResourceBlocksSeparatelyReviewedMigration() async throws {
        let f = try BackupServiceFixture()
        let history = f.root.appendingPathComponent("Documents/Maintenance Backups", isDirectory: true)
        let old = try f.install("Editor 5", bundleID: "org.fixture.editor", version: "5.0", parent: history)
        try await f.approveDiscovery(history)
        let entry = try await f.createBackup(old)
        let removal = try await f.service.reviewLooseSourceRemoval(entry.id)
        let resource = old.appendingPathComponent("Contents/Resources/asset.bin")
        try Data([4, 7, 2, 9]).write(to: resource)
        #expect(ApplicationDataIdentity.read(at: old) == entry.manifest.source.identity)
        await #expect(throws: ApplicationBackupError.self) { try await f.service.removeLooseSource(removal) }
        let catalog = try await f.service.catalog()
        #expect(catalog.pending == nil && catalog.history.first?.outcome == .failed)
        #expect(f.exists(old) && f.exists(entry.archiveURL))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.trash.path).isEmpty)
    }

    @Test func relatedProcessWithoutCompleteOpenFileEvidenceBlocksMigration() async throws {
        let f = try BackupServiceFixture()
        let directory = f.root.appendingPathComponent("Documents/Maintenance Backups", isDirectory: true)
        let old = try f.install("Editor 5", bundleID: "org.fixture.editor", version: "5.0", parent: directory)
        let sibling = try f.install("Sibling", bundleID: "org.fixture.sibling")
        try await f.approveDiscovery(directory)
        let entry = try await f.createBackup(old)
        // Same vendor, different application identity. The injected targeted
        // open-file inspector returns unavailable and no paths; that is not
        // enough evidence for this optional destructive migration.
        await f.access.setRunning([.init(processID: 997, bundleID: "org.fixture.sibling", url: sibling)])
        await #expect(throws: ApplicationBackupError.self) { try await f.service.reviewLooseSourceRemoval(entry.id) }
        #expect(f.exists(old) && f.exists(sibling) && f.exists(entry.archiveURL))
        #expect(try await f.service.catalog().pending == nil)
    }

    @Test func finalMigrationFingerprintBlocksChangeAfterOwnershipChecks() async throws {
        let f = try BackupServiceFixture()
        let directory = f.root.appendingPathComponent("Documents/Maintenance Backups", isDirectory: true)
        let old = try f.install("Editor 5", bundleID: "org.fixture.editor", version: "5.0", parent: directory)
        try await f.approveDiscovery(directory)
        let entry = try await f.createBackup(old)
        let review = try await f.service.reviewLooseSourceRemoval(entry.id)
        let resource = old.appendingPathComponent("Contents/Resources/asset.bin")
        await #expect(throws: ApplicationBackupError.self) {
            try await f.service.removeLooseSource(review, progress: { progress in
                if progress.phase == .removing { try? Data([1, 2, 3, 4]).write(to: resource) }
            })
        }
        #expect(ApplicationDataIdentity.read(at: old) == entry.manifest.source.identity)
        #expect(f.exists(old) && f.exists(entry.archiveURL))
        #expect(try await f.service.catalog().pending == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.trash.path).isEmpty)
    }

    @Test func installerClaimAppearingDuringMigrationVerificationBlocksSourceRemoval() async throws {
        let f = try BackupServiceFixture()
        let directory = f.root.appendingPathComponent("Documents/Maintenance Backups", isDirectory: true)
        let old = try f.install("Editor 5", bundleID: "org.fixture.editor", version: "5.0", parent: directory)
        try await f.approveDiscovery(directory)
        let entry = try await f.createBackup(old)
        let review = try await f.service.reviewLooseSourceRemoval(entry.id)
        // Preflight and the ownership check before fingerprinting succeed;
        // the final independently targeted receipt check reports a new claim.
        await f.access.setReceiptSequence([.unclaimed, .unclaimed, .claimed])
        await #expect(throws: ApplicationBackupError.self) { try await f.service.removeLooseSource(review) }
        let catalog = try await f.service.catalog()
        #expect(catalog.pending == nil && catalog.history.first?.outcome == .failed)
        #expect(f.exists(old) && f.exists(entry.archiveURL))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.trash.path).isEmpty)
    }

    @Test func runningOrManagedSourceDoesNotGrantUnsafeRestore() async throws {
        let f = try BackupServiceFixture()
        let app = try f.install(appStore: true)
        let fact = try await f.fact(app)
        await f.access.setRunning([.init(processID: 987, bundleID: fact.bundleID, url: app, executableURL: fact.executableURL)])
        await #expect(throws: ApplicationBackupError.self) { try await f.service.reviewCreate(fact) }
        await f.access.setRunning([])
        let entry = try await f.createBackup(app)
        #expect(entry.manifest.source.source == .appStore && f.exists(app))
        _ = try f.park(app)
        let review = try await f.service.reviewRestore(entry.id)
        #expect(!review.canRestore && review.protectionReason != nil)
        #expect(f.exists(entry.archiveURL) && !f.exists(app))
    }

    @Test func changedApplicationAndConcurrentOperationInvalidateCreateReview() async throws {
        let f = try BackupServiceFixture()
        let app = try f.install()
        let fact = try await f.fact(app)
        let review = try await f.service.reviewCreate(fact)
        let ticket = try #require(await f.registry.reserve(kind: .update, url: app, bundleID: fact.bundleID))
        await #expect(throws: ApplicationBackupError.busy) { try await f.service.create(review) }
        await f.registry.release(ticket)
        let executable = try #require(fact.executableURL)
        try Data("#!/bin/sh\nexit 99\n".utf8).write(to: executable)
        await #expect(throws: ApplicationBackupError.self) { try await f.service.create(review) }
        let catalog = try await f.service.catalog()
        #expect(catalog.entries.isEmpty && catalog.history.isEmpty && catalog.pending == nil)
        #expect(f.exists(app) && !f.exists(review.destination))
    }

    @Test func revokedLocationAfterStagingKeepsSourceAndRequiresObservationOnlyRecovery() async throws {
        let f = try BackupServiceFixture()
        let app = try f.install()
        let appFact = try await f.fact(app)
        let review = try await f.service.reviewCreate(appFact)
        let access = f.access
        let backupRoot = f.backupRoot
        await #expect(throws: ApplicationBackupError.self) {
            try await f.service.create(review, progress: { progress in
                if progress.phase == .publishing { await access.useRoots(.init(current: nil, approved: [backupRoot])) }
            })
        }
        let pending = try #require(try await f.service.catalog().pending)
        #expect(pending.phase == .needsReview && pending.verified != nil)
        #expect(f.exists(app) && !f.exists(review.destination))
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
        await #expect(throws: ApplicationBackupError.self) { try await f.service.recover() }
        let closed = try await f.service.closeUnresolved(pending.id)
        #expect(closed.pending == nil && closed.history.first?.outcome == .acknowledgedUnresolved)
        #expect(f.exists(app) && !f.exists(review.destination))
    }

    @Test func changedArchiveVerificationIsPersistedAndRestoreRemainsBlocked() async throws {
        let f = try BackupServiceFixture()
        let app = try f.install()
        let entry = try await f.createBackup(app)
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
