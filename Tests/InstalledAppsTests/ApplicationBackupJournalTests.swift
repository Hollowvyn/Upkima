import Darwin
import Foundation
@testable import InstalledApps
import Testing

private enum BackupFixtureError: Error { case writeFailed }

private final class BackupJournalMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var interrupt = false

    func cleanup() -> ApplicationCleanupJournal {
        ApplicationCleanupJournal(read: { self.lock.withLock { self.data } }, write: { expected, replacement in
            try self.lock.withLock {
                guard expected == self.data else { throw BackupFixtureError.writeFailed }
                if self.interrupt {
                    self.interrupt = false
                    throw BackupFixtureError.writeFailed
                }
                self.data = replacement
            }
        })
    }

    func backup() -> ApplicationBackupJournal { ApplicationBackupJournal(cleanup: cleanup()) }
    func failNextWrite() { lock.withLock { interrupt = true } }
}

private final class BackupJournalFixture {
    let root: URL
    let applications: URL
    let library: URL
    let parent: URL
    let trash: URL
    let fm = FileManager.default
    let codec = ApplicationArchiveCodec()
    let memory = BackupJournalMemory()

    var mutation: ApplicationBackupMutation {
        let trash = self.trash
        return ApplicationBackupMutation(trashDirectory: { _ in trash })
    }

    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString, directoryHint: .isDirectory)
        applications = root.appending(component: "Applications", directoryHint: .isDirectory)
        library = root.appending(component: "Library", directoryHint: .isDirectory)
        parent = root.appending(component: "Archive Destination", directoryHint: .isDirectory)
        trash = root.appending(component: ".Trash", directoryHint: .isDirectory)
        for directory in [applications, library, parent, trash] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    deinit { try? fm.removeItem(at: root) }

    func app(historical: Bool = false) throws -> (InstalledApplication, ApplicationBackupSource) {
        let folder = historical ? root.appending(component: "Historical Backups", directoryHint: .isDirectory) : applications
        let bundle = folder.appending(component: "Synthetic.app", directoryHint: .isDirectory)
        let contents = bundle.appending(component: "Contents", directoryHint: .isDirectory)
        let macOS = contents.appending(component: "MacOS", directoryHint: .isDirectory)
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "org.fixture.backup", "CFBundleName": "Synthetic",
                    "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1", "CFBundleExecutable": "Fixture"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appending(component: "Info.plist"))
        let executable = macOS.appending(component: "Fixture")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        guard chmod(executable.path, 0o700) == 0 else { throw BackupFixtureError.writeFailed }
        let stamp = try #require(ApplicationDataIdentity.read(at: bundle))
        let app = InstalledApplication(url: bundle, bundleID: "org.fixture.backup", name: "Synthetic",
            version: "1.0", build: "1", identity: stamp.file, executableURL: executable,
            source: historical ? .unknown : .manual, isUserControlledCopy: !historical,
            location: historical ? .additional : .applicationRoot)
        return (app, try ApplicationBackupSource(application: app, identity: stamp))
    }

    func stage(_ plan: ApplicationBackupCreatePlan) async throws -> ApplicationBackupVerifiedCreate {
        let workspace = try mutation.makeCreateWorkspace(plan)
        let archive = try await codec.create(source: plan.source.originalURL, identity: plan.source.identity,
                                             workspace: workspace.url, workspaceIdentity: workspace.identity)
        return try mutation.verifyCreateStage(plan, workspace: workspace, archive: archive)
    }

    func create(_ source: ApplicationBackupSource, root: ApplicationBackupRoot,
                journal: ApplicationBackupJournal) async throws -> ApplicationBackupEntry {
        let plan = try mutation.prepareCreate(source: source, root: root)
        try await journal.beginCreate(plan)
        let verified = try await stage(plan)
        try await journal.markCreateVerified(verified)
        let entry = try mutation.publishCreate(verified)
        try await journal.commitCreate(entry, operationID: plan.id)
        return entry
    }
}

@Suite struct ApplicationBackupJournalTests {
    @Test func verifiedPublicationRecoversAfterCommitWriteFailureAndPreservesSource() async throws {
        let fixture = try BackupJournalFixture()
        let (app, source) = try fixture.app()
        let root = try fixture.mutation.makeCustomRoot(parent: fixture.parent)
        let cleanup = fixture.memory.cleanup()
        let journal = ApplicationBackupJournal(cleanup: cleanup)
        let plan = try fixture.mutation.prepareCreate(source: source, root: root)
        try await journal.beginCreate(plan)
        #expect(try await cleanup.record().hasPendingOperation)
        let review = try ApplicationDataProtection.review(app, in: InstalledAppsSnapshot(applications: [app]))
        let candidate = try #require(review.candidates.first { $0.category == .applicationBundle && $0.canSelect })
        await #expect(throws: ApplicationCleanupJournalError.needsReview) {
            try await cleanup.begin(target: app, kind: .uninstall, candidates: [candidate])
        }

        let verified = try await fixture.stage(plan)
        try await journal.markCreateVerified(verified)
        let entry = try fixture.mutation.publishCreate(verified)
        fixture.memory.failNextWrite()
        await #expect(throws: BackupFixtureError.self) { try await journal.commitCreate(entry, operationID: plan.id) }
        #expect(try await journal.catalog().pending?.phase == .verified)
        #expect(source.isCurrent())
        #expect(fixture.fm.fileExists(atPath: entry.archiveURL.path))
        #expect(try fixture.mutation.approveRoot(root.url).locationToken == root.locationToken)

        let reopened = fixture.memory.backup()
        let observed = try await reopened.reconcile(mutation: fixture.mutation)
        #expect(observed?.outcome == .committed)
        let catalog = try await reopened.catalog()
        #expect(catalog.pending == nil)
        #expect(catalog.entries.map(\.id) == [entry.id])
        #expect(catalog.totalArchiveBytes == entry.manifest.integrity.archiveBytes)
        #expect(try await fixture.memory.cleanup().record().hasPendingOperation == false)
        #expect(try await reopened.reconcile(mutation: fixture.mutation) == nil)
    }

    @Test func stagedArchiveRecoveryNeverPublishesOrDeletesAndRequiresExactAcknowledgement() async throws {
        let fixture = try BackupJournalFixture()
        let (_, source) = try fixture.app()
        let root = try fixture.mutation.makeDefaultRoot(library: fixture.library)
        let journal = fixture.memory.backup()
        let plan = try fixture.mutation.prepareCreate(source: source, root: root)
        try await journal.beginCreate(plan)
        let verified = try await fixture.stage(plan)
        try await journal.markCreateVerified(verified)
        #expect(fixture.fm.fileExists(atPath: verified.archive.url.path))

        let reopened = fixture.memory.backup()
        await #expect(throws: ApplicationBackupError.needsReview) {
            try await reopened.reconcile(mutation: fixture.mutation)
        }
        #expect(try await reopened.catalog().pending?.phase == .needsReview)
        await #expect(throws: ApplicationBackupError.changed) {
            try await reopened.archiveUnresolved(UUID())
        }
        let archived = try await reopened.archiveUnresolved(plan.id)
        #expect(archived.outcome == .acknowledgedUnresolved)
        #expect(archived.operation.verified == .create(verified))
        #expect(try await reopened.catalog().pending == nil)
        #expect(try await reopened.catalog().entries.isEmpty)
        #expect(fixture.fm.fileExists(atPath: verified.archive.url.path))
        #expect(!fixture.fm.fileExists(atPath: plan.destinationURL.path))
        #expect(source.isCurrent())
    }

    @Test func archiveRestoreAndRemovalAreExclusiveAndRecoverable() async throws {
        let fixture = try BackupJournalFixture()
        let (_, source) = try fixture.app()
        let root = try fixture.mutation.makeCustomRoot(parent: fixture.parent)
        let journal = fixture.memory.backup()
        let entry = try await fixture.create(source, root: root, journal: journal)

        let parked = fixture.root.appending(component: "Parked.app", directoryHint: .isDirectory)
        try fixture.fm.moveItem(at: source.originalURL, to: parked)
        let plan = try fixture.mutation.prepareRestore(entry: entry, destination: source.originalURL)
        try await journal.beginRestore(plan)
        let workspace = try fixture.mutation.makeRestoreWorkspace(plan)
        let extracted = try await fixture.codec.extract(archive: entry.archiveURL, identity: entry.archiveIdentity,
            integrity: entry.manifest.integrity, workspace: workspace.url, workspaceIdentity: workspace.identity)
        let verified = try fixture.mutation.verifyRestoreStage(plan, workspace: workspace, extracted: extracted)
        try await journal.markRestoreVerified(verified)
        let restored = try fixture.mutation.publishRestore(verified)
        fixture.memory.failNextWrite()
        await #expect(throws: BackupFixtureError.self) { try await journal.commitRestore(restored, operationID: plan.id) }

        let reopened = fixture.memory.backup()
        let observed = try await reopened.reconcile(mutation: fixture.mutation)
        #expect(observed?.receipt == .restored(restored))
        let restoredFingerprint = try await fixture.codec.fingerprint(bundle: restored.destinationURL, identity: restored.restoredIdentity)
        #expect(restoredFingerprint == entry.manifest.integrity.bundleFingerprint)
        #expect(fixture.fm.fileExists(atPath: entry.archiveURL.path))

        let removal = try fixture.mutation.prepareRemoval(entry: entry)
        try await reopened.beginRemoval(removal)
        let removed = try fixture.mutation.removeArchive(removal)
        fixture.memory.failNextWrite()
        await #expect(throws: BackupFixtureError.self) { try await reopened.commitRemoval(removed, operationID: removal.id) }
        let again = fixture.memory.backup()
        #expect(try await again.reconcile(mutation: fixture.mutation)?.receipt == .removed(removed))
        let catalog = try await again.catalog()
        #expect(catalog.entries.first?.isRemoved == true)
        #expect(catalog.totalArchiveBytes == 0)
        #expect(fixture.fm.fileExists(atPath: removed.trashURL.appending(component: entry.archiveURL.lastPathComponent).path))
        #expect(!fixture.fm.fileExists(atPath: entry.directoryURL.path))
        #expect(fixture.fm.fileExists(atPath: source.originalURL.path))
    }

    @Test func publicationCollisionPreservesBothExactItemsAndDoesNotCommit() async throws {
        let fixture = try BackupJournalFixture()
        let (_, source) = try fixture.app()
        let root = try fixture.mutation.makeCustomRoot(parent: fixture.parent)
        let journal = fixture.memory.backup()
        let plan = try fixture.mutation.prepareCreate(source: source, root: root)
        try await journal.beginCreate(plan)
        let verified = try await fixture.stage(plan)
        try await journal.markCreateVerified(verified)
        try fixture.fm.createDirectory(at: plan.destinationURL, withIntermediateDirectories: false)
        let unrelated = plan.destinationURL.appending(component: "Do not overwrite")
        try Data([7]).write(to: unrelated)
        #expect(throws: ApplicationTrashError.conflict) { try fixture.mutation.publishCreate(verified) }
        #expect(try Data(contentsOf: unrelated) == Data([7]))
        #expect(fixture.fm.fileExists(atPath: verified.archive.url.path))
        #expect(source.isCurrent())
        #expect(try await journal.catalog().entries.isEmpty)
    }

    @Test func rootReplacementCannotInheritApprovalAndRetentionNeverRemovesArchives() async throws {
        let fixture = try BackupJournalFixture()
        let (_, source) = try fixture.app()
        let root = try fixture.mutation.makeCustomRoot(parent: fixture.parent)
        let journal = fixture.memory.backup()
        try await journal.setRetention(1)
        let first = try await fixture.create(source, root: root, journal: journal)
        let second = try await fixture.create(source, root: root, journal: journal)
        #expect(try await journal.catalog().retentionCandidateIDs == [first.id])
        #expect(fixture.fm.fileExists(atPath: first.archiveURL.path))
        #expect(fixture.fm.fileExists(atPath: second.archiveURL.path))
        try await journal.setRetention(nil)
        #expect(try await journal.catalog().retentionCandidateIDs.isEmpty)

        let repository = fixture.parent.appending(component: ".git", directoryHint: .isDirectory)
        try fixture.fm.createDirectory(at: repository, withIntermediateDirectories: false)
        #expect(throws: ApplicationBackupError.self) { try fixture.mutation.validateRoot(root) }
        #expect(throws: ApplicationBackupError.self) { try fixture.mutation.prepareRemoval(entry: first) }
        #expect(fixture.fm.fileExists(atPath: first.archiveURL.path))
        try fixture.fm.removeItem(at: repository)

        let parked = fixture.parent.appending(component: "Parked archive root", directoryHint: .isDirectory)
        try fixture.fm.moveItem(at: root.url, to: parked)
        try fixture.fm.createDirectory(at: root.url, withIntermediateDirectories: false)
        #expect(throws: ApplicationBackupError.changed) { try fixture.mutation.validateRoot(root) }
        #expect(throws: ApplicationBackupError.changed) { try fixture.mutation.prepareCreate(source: source, root: root) }
        #expect(try fixture.mutation.approveRoot(root.url).locationToken != root.locationToken)
    }
    @Test func historicalSourceMigrationLeavesVerifiedArchiveAndRecordsExactTrashReceipt() async throws {
        let fixture = try BackupJournalFixture()
        let (_, source) = try fixture.app(historical: true)
        #expect(source.isHistoricalBackup)
        let root = try fixture.mutation.makeCustomRoot(parent: fixture.parent)
        let journal = fixture.memory.backup()
        let entry = try await fixture.create(source, root: root, journal: journal)
        #expect(source.isCurrent())
        #expect(throws: ApplicationBackupError.self) {
            try fixture.mutation.prepareLooseRemoval(entry: entry, userProtectedDirectories: [source.originalURL.path])
        }
        let plan = try fixture.mutation.prepareLooseRemoval(entry: entry)
        try await journal.beginLooseRemoval(plan)
        let receipt = try fixture.mutation.removeLooseSource(plan)
        fixture.memory.failNextWrite()
        await #expect(throws: BackupFixtureError.self) {
            try await journal.commitLooseRemoval(receipt, operationID: plan.id)
        }
        let reopened = fixture.memory.backup()
        let activity = try await reopened.reconcile(mutation: fixture.mutation)
        #expect(activity?.receipt == .sourceRemoved(receipt))
        #expect(try await reopened.catalog().entries.first?.isVerified == true)
        #expect(fixture.fm.fileExists(atPath: receipt.trashURL.path))
        #expect(!fixture.fm.fileExists(atPath: source.originalURL.path))
        #expect(fixture.fm.fileExists(atPath: entry.archiveURL.path))
        try await fixture.codec.verifyArchiveFile(archive: entry.archiveURL, identity: entry.archiveIdentity,
                                                   integrity: entry.manifest.integrity)
    }

}
