import Foundation
import Testing
@testable import InstalledApps

private final class TrashFixture {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let files = FileManager.default
    var library: URL { root.appendingPathComponent("Library", isDirectory: true) }
    var applications: URL { root.appendingPathComponent("Applications", isDirectory: true) }
    var trash: URL { root.appendingPathComponent(".Trash", isDirectory: true) }
    var mutation: ApplicationTrashMutation {
        let directory = trash
        return ApplicationTrashMutation(trashDirectory: { _ in directory })
    }

    init() throws {
        for directory in [library, applications, trash] { try files.createDirectory(at: directory, withIntermediateDirectories: true) }
    }

    deinit { try? files.removeItem(at: root) }

    func app(source: InstallationSource = .manual) throws -> InstalledApplication {
        let bundle = applications.appendingPathComponent("Synthetic.app", isDirectory: true)
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        try files.createDirectory(at: contents, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: contents.appendingPathComponent("Info.plist"))
        try files.createSymbolicLink(atPath: contents.appendingPathComponent("Link").path, withDestinationPath: "Info.plist")
        let identity = try #require(ApplicationFileIdentity.read(at: bundle))
        let links = source == .homebrew ? [CaskLink(brew: root.appendingPathComponent("bin/brew"), token: "synthetic",
                                                   installed: "1.0", path: bundle.path, hasReceipt: true, verified: true)] : []
        return InstalledApplication(url: bundle, bundleID: "org.fixture.synthetic", name: "Synthetic", version: "1.0", build: "1",
                                    identity: identity, homebrewLinks: links, source: source,
                                    isUserControlledCopy: true)
    }

    func support(for app: InstalledApplication) throws -> URL {
        let support = library.appendingPathComponent("Application Support/\(app.bundleID)", isDirectory: true)
        try files.createDirectory(at: support, withIntermediateDirectories: true)
        try Data([4, 2]).write(to: support.appendingPathComponent("Settings.sqlite"))
        return support
    }

    func review(_ app: InstalledApplication, intent: ApplicationDataIntent = .uninstall,
                current: [InstalledApplication]? = nil) throws -> ApplicationDataReview {
        try ApplicationDataProtection.review(app, in: InstalledAppsSnapshot(applications: current ?? [app]),
                                              authorizedLibrary: library, intent: intent)
    }
}

private extension ApplicationDataReview {
    func selected(_ url: URL) throws -> ApplicationDataCandidate {
        try #require(candidates.first { $0.url.path == url.path })
    }
}

@Suite struct ApplicationTrashMutationTests {
    @Test func exactBundleMovesWithoutFollowingEmbeddedLinksOrOverwritingTrashAndRestores() throws {
        let f = try TrashFixture()
        let app = try f.app()
        let candidate = try f.review(app).selected(app.url)
        try #require(candidate.canSelect)
        let occupied = f.trash.appendingPathComponent(app.url.lastPathComponent, isDirectory: true)
        try f.files.createDirectory(at: occupied, withIntermediateDirectories: false)
        try Data([7]).write(to: occupied.appendingPathComponent("existing"))
        let plan = try f.mutation.prepare(candidate)
        #expect(plan.trashURL.path != occupied.path)
        #expect(plan.trashURL.pathExtension == "app")
        #expect(try f.mutation.reconcile(plan) == nil)

        let receipt = try f.mutation.perform(plan)
        #expect(receipt.canRestore)
        #expect(receipt.resultingIdentity?.file == app.identity)
        #expect(!f.files.fileExists(atPath: app.url.path))
        #expect(try Data(contentsOf: occupied.appendingPathComponent("existing")) == Data([7]))
        #expect(try f.files.destinationOfSymbolicLink(atPath: receipt.trashURL.appendingPathComponent("Contents/Link").path) == "Info.plist")
        #expect(try f.mutation.reconcile(plan) == receipt)

        try f.files.createDirectory(at: app.url, withIntermediateDirectories: false)
        try Data([8]).write(to: app.url.appendingPathComponent("replacement"))
        #expect(throws: ApplicationTrashError.conflict) { try f.mutation.restore(receipt) }
        #expect(try Data(contentsOf: app.url.appendingPathComponent("replacement")) == Data([8]))
        #expect(try f.mutation.reconcileRestore(receipt) == nil)
        try f.files.removeItem(at: app.url)

        let restored = try f.mutation.restore(receipt)
        #expect(restored.file == app.identity)
        #expect(!f.files.fileExists(atPath: receipt.trashURL.path))
        #expect(try Data(contentsOf: app.url.appendingPathComponent("Contents/Info.plist")) == Data([1, 2, 3]))
        #expect(try f.mutation.reconcileRestore(receipt) == restored)
    }

    @Test func changedDescendantsAndSymlinkReplacementCannotInheritReviewedData() throws {
        let f = try TrashFixture()
        let app = try f.app()
        let support = try f.support(for: app)
        let appReceipt = try f.mutation.perform(f.mutation.prepare(f.review(app).selected(app.url)))
        let intent = ApplicationDataIntent.leftovers(.movedToTrash(appReceipt.trashURL))
        let candidate = try f.review(app, intent: intent, current: []).selected(support)
        try #require(candidate.canSelect && candidate.directoryFingerprint != nil)
        let prepared = try f.mutation.prepare(candidate)
        let database = support.appendingPathComponent("Settings.sqlite")
        try Data([9, 9]).write(to: database)
        #expect(throws: ApplicationTrashError.self) { try f.mutation.perform(prepared) }
        #expect(try Data(contentsOf: database) == Data([9, 9]))
        #expect(!f.files.fileExists(atPath: prepared.trashURL.path))

        let fresh = try f.mutation.prepare(f.review(app, intent: intent, current: []).selected(support))
        let untouched = f.root.appendingPathComponent("Original data", isDirectory: true)
        try f.files.moveItem(at: support, to: untouched)
        try f.files.createSymbolicLink(at: support, withDestinationURL: untouched)
        #expect(throws: ApplicationTrashError.self) { try f.mutation.perform(fresh) }
        #expect(try Data(contentsOf: untouched.appendingPathComponent("Settings.sqlite")) == Data([9, 9]))
        #expect(!f.files.fileExists(atPath: fresh.trashURL.path))
    }

    @Test func userProtectionAndReplacedTrashDirectoryAreRecheckedAtMutation() throws {
        let f = try TrashFixture()
        let app = try f.app()
        let candidate = try f.review(app).selected(app.url)
        #expect(throws: ApplicationTrashError.self) {
            try f.mutation.prepare(candidate, userProtectedDirectories: [app.url.appendingPathComponent("Contents").path])
        }
        let prepared = try f.mutation.prepare(candidate)
        #expect(throws: ApplicationTrashError.self) {
            try f.mutation.perform(prepared, userProtectedDirectories: [f.applications.path])
        }
        let prior = f.root.appendingPathComponent("Old Trash", isDirectory: true)
        try f.files.moveItem(at: f.trash, to: prior)
        try f.files.createDirectory(at: f.trash, withIntermediateDirectories: false)
        #expect(throws: ApplicationTrashError.self) { try f.mutation.perform(prepared) }
        #expect(ApplicationFileIdentity.read(at: app.url) == app.identity)
        #expect(!f.files.fileExists(atPath: prepared.trashURL.path))
    }

    @Test func movedDataDirectoryFingerprintRemainsValidOnlyWhileContentsAreUnchanged() throws {
        let f = try TrashFixture()
        let app = try f.app()
        let support = try f.support(for: app)
        let appReceipt = try f.mutation.perform(f.mutation.prepare(f.review(app).selected(app.url)))
        let candidate = try f.review(app, intent: .leftovers(.movedToTrash(appReceipt.trashURL)), current: []).selected(support)
        let receipt = try f.mutation.perform(f.mutation.prepare(candidate))
        #expect(!f.files.fileExists(atPath: support.path))
        #expect(try Data(contentsOf: receipt.trashURL.appendingPathComponent("Settings.sqlite")) == Data([4, 2]))
        let restored = try f.mutation.restore(receipt)
        #expect(restored.file == candidate.identity?.file)
        #expect(try Data(contentsOf: support.appendingPathComponent("Settings.sqlite")) == Data([4, 2]))
    }
}

private enum SimulatedJournalError: Error { case interruptedWrite, interruptedRead, changed, denied }

/// Test-only storage. All state is accessed under the lock, allowing the
/// test to simulate a failed durable write after the actual fixture rename.
private final class TestJournalStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var failStatus: ApplicationCleanupItemStatus?
    private var interruptRead = false

    func journal() -> ApplicationCleanupJournal {
        ApplicationCleanupJournal(read: {
            try self.lock.withLock {
                if self.interruptRead {
                    self.interruptRead = false
                    throw SimulatedJournalError.interruptedRead
                }
                return self.data
            }
        }, write: { expected, replacement in
            try self.lock.withLock {
                guard self.data == expected else { throw SimulatedJournalError.changed }
                let record = try JSONDecoder().decode(ApplicationManagementRecord.self, from: replacement)
                if let status = self.failStatus, record.pending?.items.contains(where: { $0.status == status }) == true {
                    self.failStatus = nil
                    throw SimulatedJournalError.interruptedWrite
                }
                self.data = replacement
            }
        })
    }

    func failNextSave(of status: ApplicationCleanupItemStatus) { lock.withLock { failStatus = status } }
    func failNextRead() { lock.withLock { interruptRead = true } }
}

@Suite struct ApplicationCleanupJournalTests {
    @Test func interruptedCompletionRecoversMovedCopyAndSkipsUnstartedData() async throws {
        let f = try TrashFixture()
        let app = try f.app()
        let support = try f.support(for: app)
        let review = try f.review(app)
        let bundle = try review.selected(app.url)
        let data = try review.selected(support)
        let storage = TestJournalStorage()
        let journal = storage.journal()
        let batch = try await journal.begin(target: app, kind: .uninstall, candidates: [bundle, data])
        storage.failNextSave(of: .moved)
        do {
            _ = try await journal.move(candidate: bundle, batchID: batch, mutation: f.mutation)
            Issue.record("The completion write should fail after the rename")
        } catch is SimulatedJournalError { }
        let pending = try #require(try await journal.record().pending)
        #expect(pending.items[0].status == .prepared)
        let prepared = try #require(pending.items[0].receipt)
        #expect(!prepared.canRestore)
        #expect(!f.files.fileExists(atPath: app.url.path))
        #expect(f.files.fileExists(atPath: prepared.trashURL.path))
        #expect(f.files.fileExists(atPath: support.path))

        let reopened = storage.journal()
        let recovered = try #require(try await reopened.reconcile(mutation: f.mutation))
        #expect(recovered.status == .partial)
        #expect(recovered.items.map(\.status) == [.moved, .skipped])
        #expect(recovered.items[0].canRestore)
        #expect(try await reopened.record().pending == nil)
        #expect(try await reopened.reconcile(mutation: f.mutation) == nil)
        #expect(try Data(contentsOf: support.appendingPathComponent("Settings.sqlite")) == Data([4, 2]))
    }

    @Test func failedFreshValidationIsRecordedWithoutMovingAnyItem() async throws {
        let f = try TrashFixture()
        let app = try f.app()
        let candidate = try f.review(app).selected(app.url)
        let journal = TestJournalStorage().journal()
        let batch = try await journal.begin(target: app, kind: .uninstall, candidates: [candidate])
        do {
            _ = try await journal.move(candidate: candidate, batchID: batch, mutation: f.mutation,
                                       validate: { throw SimulatedJournalError.denied })
            Issue.record("A failed authorization must stop the rename")
        } catch is SimulatedJournalError { }
        let result = try await journal.finish(batchID: batch)
        #expect(result.status == .failed)
        #expect(result.items.first?.status == .failed)
        #expect(f.files.fileExists(atPath: app.url.path))
        #expect(try f.files.contentsOfDirectory(atPath: f.trash.path).isEmpty)
    }

    @Test func interruptedRestoreIsObservedWithoutReplayingTheRename() async throws {
        let f = try TrashFixture()
        let app = try f.app()
        let candidate = try f.review(app).selected(app.url)
        let storage = TestJournalStorage()
        let journal = storage.journal()
        let batch = try await journal.begin(target: app, kind: .uninstall, candidates: [candidate])
        _ = try await journal.move(candidate: candidate, batchID: batch, mutation: f.mutation)
        let removal = try await journal.finish(batchID: batch)
        #expect(removal.status == .completed && removal.items[0].canRestore)
        storage.failNextSave(of: .restored)
        do {
            _ = try await journal.restore(activityID: batch, candidateID: candidate.id, mutation: f.mutation)
            Issue.record("The restore completion write should fail")
        } catch is SimulatedJournalError { }
        #expect(ApplicationFileIdentity.read(at: app.url) == app.identity)
        #expect(try await journal.record().pending?.kind == .restore)

        let reopened = storage.journal()
        let recovered = try #require(try await reopened.reconcile(mutation: f.mutation))
        #expect(recovered.kind == .restore && recovered.status == .completed)
        let history = try await reopened.record().history
        #expect(history.map(\.kind) == [.restore, .uninstall])
        #expect(history[1].items[0].status == .restored)
        #expect(!history[1].items[0].canRestore)
        #expect(try await reopened.reconcile(mutation: f.mutation) == nil)
    }

    @Test func ambiguousManagedRemovalStaysPendingAndPreferencesCannotOverwriteIt() async throws {
        let f = try TrashFixture()
        let app = try f.app(source: .homebrew)
        let candidate = try f.review(app).selected(app.url)
        try #require(candidate.availability == .managedRemoval)
        let storage = TestJournalStorage()
        let journal = storage.journal()
        let batch = try await journal.begin(target: app, kind: .uninstall, candidates: [candidate])
        try await journal.beginManaged(candidate: candidate, batchID: batch)

        let reopened = storage.journal()
        let interrupted = try #require(try await reopened.reconcile(mutation: f.mutation))
        #expect(interrupted.status == .needsReview)
        #expect(try await reopened.record().pending?.id == batch)
        await #expect(throws: ApplicationCleanupJournalError.needsReview) { try await reopened.finish(batchID: batch) }
        var preferences = try await reopened.record().preferences
        preferences.showProtectedApps = false
        try await reopened.updatePreferences(preferences)
        #expect(try await reopened.record().pending?.id == batch)
        preferences.protectedPaths.insert(f.applications.path)
        let changedPreferences = preferences
        await #expect(throws: ApplicationCleanupJournalError.busy) { try await reopened.updatePreferences(changedPreferences) }
        #expect(try await reopened.record().pending?.items[0].status == .needsReview)

        // Simulate a caller that explicitly verified the unchanged managed
        // receipt and exact application after manual inspection.
        try await reopened.completeManagedFailure(candidateID: candidate.id, batchID: batch, reason: "Verified unchanged")
        let result = try await reopened.finish(batchID: batch)
        #expect(result.status == .failed)
        #expect(ApplicationFileIdentity.read(at: app.url) == app.identity)
        #expect(!(try await reopened.record()).preferences.showProtectedApps)
    }

    @Test func transientManagedCompletionReadFailureReleasesOnlyMatchingFlightForRecovery() async throws {
        let f = try TrashFixture()
        let app = try f.app(source: .homebrew)
        let candidate = try f.review(app).selected(app.url)
        let storage = TestJournalStorage()
        let journal = storage.journal()
        let batch = try await journal.begin(target: app, kind: .uninstall, candidates: [candidate])
        try await journal.beginManaged(candidate: candidate, batchID: batch)
        await #expect(throws: ApplicationCleanupJournalError.changed) {
            try await journal.markManagedNeedsReview(candidateID: candidate.id, batchID: UUID(), reason: "Different ticket")
        }
        await #expect(throws: ApplicationCleanupJournalError.busy) { try await journal.reconcile(mutation: f.mutation) }

        storage.failNextRead()
        await #expect(throws: SimulatedJournalError.self) {
            try await journal.markManagedNeedsReview(candidateID: candidate.id, batchID: batch, reason: "Command returned an uncertain result")
        }
        #expect(try await journal.record().pending?.items[0].status == .prepared)
        let recovered = try #require(try await journal.reconcile(mutation: f.mutation))
        #expect(recovered.status == .needsReview && recovered.id == batch)
        let archived = try await journal.archiveUnresolved(activityID: batch)
        #expect(archived.status == .needsReview && archived.acknowledgedUnresolved == true)
        #expect(ApplicationFileIdentity.read(at: app.url) == app.identity)
        #expect(try await journal.record().pending == nil)
        #expect(try f.files.contentsOfDirectory(atPath: f.trash.path).isEmpty)
    }

    @Test func smartDeleteCanBeRevokedDuringPendingItemButCannotExpandApproval() async throws {
        let f = try TrashFixture()
        let app = try f.app()
        let support = try f.support(for: app)
        let bundle = try f.review(app).selected(app.url)
        let trashed = try f.mutation.perform(f.mutation.prepare(bundle))
        let candidate = try f.review(app, intent: .leftovers(.movedToTrash(trashed.trashURL)), current: []).selected(support)
        let journal = TestJournalStorage().journal()
        var preferences = try await journal.record().preferences
        preferences.smartDeleteEnabled = true
        preferences.approvedTrashRoots = [f.trash]
        try await journal.updatePreferences(preferences)
        let batch = try await journal.begin(target: app, kind: .leftovers, candidates: [candidate])
        var narrowed = preferences
        narrowed.smartDeleteEnabled = false
        narrowed.approvedTrashRoots = []
        let revoked = narrowed
        await #expect(throws: ApplicationCleanupJournalError.smartDeleteRevoked) {
            try await journal.move(candidate: candidate, batchID: batch, mutation: f.mutation,
                                   smartDeleteTrashRoot: f.trash, validate: { try await journal.updatePreferences(revoked) })
        }
        #expect(try await journal.record().preferences == revoked)
        #expect(try await journal.record().pending?.items.first?.status == .failed)
        let expanded = preferences
        await #expect(throws: ApplicationCleanupJournalError.busy) { try await journal.updatePreferences(expanded) }
        let result = try await journal.finish(batchID: batch)
        #expect(result.status == .failed)
        #expect(f.files.fileExists(atPath: support.path))
        #expect(f.files.fileExists(atPath: trashed.trashURL.path))
    }

    @Test func unresolvedManagedReviewCanBeArchivedOnlyAfterObservationAndLeavesOtherBatchesAvailable() async throws {
        let f = try TrashFixture()
        let app = try f.app(source: .homebrew)
        let candidate = try f.review(app).selected(app.url)
        let storage = TestJournalStorage()
        let journal = storage.journal()
        let batch = try await journal.begin(target: app, kind: .uninstall, candidates: [candidate])
        try await journal.beginManaged(candidate: candidate, batchID: batch)
        await #expect(throws: ApplicationCleanupJournalError.busy) { try await journal.archiveUnresolved(activityID: batch) }

        let reopened = storage.journal()
        await #expect(throws: ApplicationCleanupJournalError.changed) { try await reopened.archiveUnresolved(activityID: batch) }
        let pending = try #require(try await reopened.reconcile(mutation: f.mutation))
        #expect(pending.status == .needsReview)
        await #expect(throws: ApplicationCleanupJournalError.changed) { try await reopened.archiveUnresolved(activityID: UUID()) }
        #expect(try await reopened.record().pending == pending)

        let archived = try await reopened.archiveUnresolved(activityID: batch)
        #expect(archived.status == .needsReview && archived.acknowledgedUnresolved == true)
        #expect(archived.finishedAt != nil)
        #expect(archived.items == pending.items)
        #expect(!archived.items[0].canRestore)
        #expect(ApplicationFileIdentity.read(at: app.url) == app.identity)
        #expect(try await reopened.record().pending == nil)
        #expect(try await reopened.record().history == [archived])

        let other = try TrashFixture()
        let next = try other.app()
        let nextBatch = try await reopened.begin(target: next, kind: .uninstall, candidates: [other.review(next).selected(next.url)])
        #expect(nextBatch != batch)
        _ = try await reopened.finish(batchID: nextBatch, reason: "Test closed without effects")
        #expect(try await reopened.record().history.last == archived)
    }

    @Test func acknowledgedUncertainTrashReceiptIsRetainedWithoutMovingAnItemAgain() async throws {
        let f = try TrashFixture()
        let app = try f.app()
        let candidate = try f.review(app).selected(app.url)
        let storage = TestJournalStorage()
        let journal = storage.journal()
        let batch = try await journal.begin(target: app, kind: .uninstall, candidates: [candidate])
        storage.failNextSave(of: .moved)
        do {
            _ = try await journal.move(candidate: candidate, batchID: batch, mutation: f.mutation)
            Issue.record("The completion write should fail after the rename")
        } catch is SimulatedJournalError { }
        let receipt = try #require(try await journal.record().pending?.items.first?.receipt)
        let relocated = f.root.appendingPathComponent("Relocated.app", isDirectory: true)
        try f.files.moveItem(at: receipt.trashURL, to: relocated)

        let reopened = storage.journal()
        let uncertain = try #require(try await reopened.reconcile(mutation: f.mutation))
        #expect(uncertain.status == .needsReview)
        let archived = try await reopened.archiveUnresolved(activityID: batch)
        #expect(archived.items == uncertain.items)
        #expect(archived.items[0].receipt == receipt && !archived.items[0].canRestore)
        #expect(try await reopened.record().history == [archived])
        #expect(try await reopened.reconcile(mutation: f.mutation) == nil)
        #expect(ApplicationFileIdentity.read(at: relocated) == app.identity)
        #expect(!f.files.fileExists(atPath: app.url.path))
    }
}
