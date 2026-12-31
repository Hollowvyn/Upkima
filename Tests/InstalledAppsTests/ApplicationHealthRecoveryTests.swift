import Darwin
import Foundation
@testable import InstalledApps
import Testing

private enum HealthFixtureError: Error { case writeFailed }

private final class HealthJournalMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var interrupt = false

    func cleanup() -> ApplicationCleanupJournal {
        ApplicationCleanupJournal(read: { self.lock.withLock { self.data } }, write: { expected, replacement in
            try self.lock.withLock {
                guard expected == self.data else { throw HealthFixtureError.writeFailed }
                if self.interrupt {
                    self.interrupt = false
                    throw HealthFixtureError.writeFailed
                }
                self.data = replacement
            }
        })
    }

    func health() -> ApplicationHealthRecoveryJournal { ApplicationHealthRecoveryJournal(cleanup: cleanup()) }
    func failNextWrite() { lock.withLock { interrupt = true } }
}

private final class HealthRecoveryFixture {
    let root: URL
    let applications: URL
    let library: URL
    let support: URL
    let preferences: URL
    let trash: URL
    let fm = FileManager.default
    let memory = HealthJournalMemory()
    let bundleID = "org.fixture.health"

    var mutation: ApplicationHealthRecoveryMutation {
        let trash = trash
        return ApplicationHealthRecoveryMutation(trashDirectory: { _ in trash })
    }

    var cleanupMutation: ApplicationTrashMutation {
        let trash = trash
        return ApplicationTrashMutation(trashDirectory: { _ in trash })
    }

    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString, directoryHint: .isDirectory)
        applications = root.appending(component: "Applications", directoryHint: .isDirectory)
        library = root.appending(component: "Library", directoryHint: .isDirectory)
        support = library.appending(component: "Application Support", directoryHint: .isDirectory)
        preferences = library.appending(component: "Preferences", directoryHint: .isDirectory)
        trash = root.appending(component: ".Trash", directoryHint: .isDirectory)
        for directory in [applications, support, preferences, trash] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    deinit { try? fm.removeItem(at: root) }

    func app() throws -> InstalledApplication {
        let bundle = applications.appending(component: "Fixture.app", directoryHint: .isDirectory)
        let contents = bundle.appending(component: "Contents", directoryHint: .isDirectory)
        let macOS = contents.appending(component: "MacOS", directoryHint: .isDirectory)
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": bundleID, "CFBundleName": "Fixture", "CFBundleVersion": "1",
                    "CFBundleShortVersionString": "1.0", "CFBundleExecutable": "Fixture"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appending(component: "Info.plist"))
        let executable = macOS.appending(component: "Fixture")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        guard chmod(executable.path, 0o700) == 0 else { throw HealthFixtureError.writeFailed }
        let metadata = try #require(ApplicationBundleMetadata(at: bundle))
        return InstalledApplication(url: metadata.url, bundleID: bundleID, name: "Fixture", version: "1.0", build: "1",
            identity: metadata.identity, executableURL: metadata.executableURL, source: .manual, isUserControlledCopy: true)
    }

    func makeTrashedSupport() throws -> URL {
        let directory = trash.appending(component: bundleID, directoryHint: .isDirectory)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data([1, 2]).write(to: directory.appending(component: "History.sqlite"))
        try Data([3]).write(to: directory.appending(component: "History.sqlite-wal"))
        try Data([4]).write(to: directory.appending(component: "History.sqlite-shm"))
        return directory
    }

    func candidate(_ app: InstalledApplication, kind: ApplicationHealthRecoveryKind, source: URL,
                   evidence explicit: ApplicationHealthRecoveryEvidence? = nil) throws -> ApplicationHealthRecoveryCandidate {
        let sourceIdentity = try #require(ApplicationDataIdentity.read(at: source))
        let targetIdentity = try #require(ApplicationDataIdentity.read(at: app.url))
        let infoIdentity = try #require(ApplicationDataIdentity.read(at: app.url.appending(path: "Contents/Info.plist")))
        let executable = try #require(app.executableURL)
        let executableIdentity = try #require(ApplicationDataIdentity.read(at: executable))
        let trashIdentity = try #require(ApplicationDataIdentity.read(at: trash))
        let libraryIdentity = try #require(ApplicationDataIdentity.read(at: library))
        let parent = kind == .applicationSupportDirectory ? support : preferences
        let parentIdentity = try #require(ApplicationDataIdentity.read(at: parent))
        let destination = parent.appending(component: kind.leaf(bundleID: app.bundleID))
        let opened = kind == .applicationSupportDirectory ? source.appending(component: "History.sqlite") : source
        let evidence = explicit ?? .directApplicationOpenFiles(processIDs: [42], paths: [opened])
        return ApplicationHealthRecoveryCandidate(id: UUID(), scanID: UUID(), target: app, targetIdentity: targetIdentity,
            targetInfoIdentity: infoIdentity, targetExecutableIdentity: executableIdentity, kind: kind,
            sourceURL: source, sourceIdentity: sourceIdentity, trashRoot: trash, trashRootIdentity: trashIdentity,
            destinationURL: destination, destinationParentIdentity: parentIdentity, library: library, libraryIdentity: libraryIdentity,
            evidence: evidence, observedAt: Date(), openedPaths: explicit == nil ? [opened] : [])
    }
}

@Suite struct ApplicationHealthRecoveryTests {
    @Test func wholeSupportRestorationBindsFreshPostQuitMetadataAndRecoversFailedCommit() async throws {
        let fixture = try HealthRecoveryFixture()
        let app = try fixture.app()
        let source = try fixture.makeTrashedSupport()
        let candidate = try fixture.candidate(app, kind: .applicationSupportDirectory, source: source)
        // Simulate a last database write during normal app shutdown. The
        // candidate's exact directory remains, but the final group must be
        // captured after that write.
        let payload = Data([9, 8, 7, 6])
        try payload.write(to: source.appending(component: "History.sqlite"))
        let plan = try fixture.mutation.prepare(candidate)
        #expect(plan.requiresInferredDestinationConfirmation)
        #expect(plan.directoryFingerprint != nil)
        #expect(try fixture.mutation.prepare(candidate, operationID: plan.id) == plan)

        let cleanup = fixture.memory.cleanup()
        let journal = ApplicationHealthRecoveryJournal(cleanup: cleanup)
        await #expect(throws: ApplicationHealthRecoveryError.confirmationRequired) {
            try await journal.begin(plan, confirmedOriginalLocation: false)
        }
        #expect(try await journal.catalog().pending == nil)
        try await journal.begin(plan, confirmedOriginalLocation: true)
        #expect(try await cleanup.record().hasPendingOperation)
        let review = try ApplicationDataProtection.review(app, in: InstalledAppsSnapshot(applications: [app]))
        let bundle = try #require(review.candidates.first { $0.category == .applicationBundle && $0.canSelect })
        await #expect(throws: ApplicationCleanupJournalError.needsReview) {
            try await cleanup.begin(target: app, kind: .uninstall, candidates: [bundle])
        }

        fixture.memory.failNextWrite()
        let mutation = fixture.mutation
        await #expect(throws: HealthFixtureError.self) {
            try await journal.perform(plan, mutation: mutation, validateAndMove: { try mutation.perform(plan) })
        }
        #expect(try await journal.catalog().pending?.confirmedOriginalLocation == true)
        #expect(!fixture.fm.fileExists(atPath: source.path))
        #expect(try Data(contentsOf: plan.destinationURL.appending(component: "History.sqlite")) == payload)
        #expect(try Data(contentsOf: plan.destinationURL.appending(component: "History.sqlite-wal")) == Data([3]))
        #expect(try Data(contentsOf: plan.destinationURL.appending(component: "History.sqlite-shm")) == Data([4]))

        let reopened = fixture.memory.health()
        let observed = try await reopened.reconcile(mutation: mutation)
        #expect(observed?.outcome == .restored)
        #expect(observed?.receipt?.restoredIdentity.file == plan.sourceIdentity.file)
        #expect(try await reopened.catalog().pending == nil)
        #expect(try await reopened.reconcile(mutation: mutation) == nil)
        #expect(try await fixture.memory.cleanup().record().hasPendingOperation == false)
    }

    @Test func linkedCleanerReceiptMarksTheOriginalActivityRestoredAtomically() async throws {
        let fixture = try HealthRecoveryFixture()
        let app = try fixture.app()
        let original = fixture.preferences.appending(component: app.bundleID + ".plist")
        let bytes = Data([5, 4, 3])
        try bytes.write(to: original)
        let cleanup = fixture.memory.cleanup()
        // A synthetic prior authenticated move (before the Health feature)
        // is the exact original-path evidence, independent of lsof.
        let review = try ApplicationDataProtection.review(app, in: InstalledAppsSnapshot(applications: [app]),
                                                          authorizedLibrary: fixture.library)
        let pref = try #require(review.candidates.first { $0.url.path == original.path && $0.canSelect })
        let batch = try await cleanup.begin(target: app, kind: .uninstall, candidates: [pref])
        let moved = try await cleanup.move(candidate: pref, batchID: batch, mutation: fixture.cleanupMutation)
        let previous = try await cleanup.finish(batchID: batch)
        #expect(previous.items.first?.canRestore == true)

        let candidate = try fixture.candidate(app, kind: .preferencesFile, source: moved.trashURL,
            evidence: .applicationActivity(activityID: previous.id, candidateID: pref.id, receipt: moved))
        let plan = try fixture.mutation.prepare(candidate)
        #expect(!plan.requiresInferredDestinationConfirmation)
        let health = ApplicationHealthRecoveryJournal(cleanup: cleanup)
        try await health.begin(plan, confirmedOriginalLocation: true)
        let mutation = fixture.mutation
        let activity = try await health.perform(plan, mutation: mutation, validateAndMove: { try mutation.perform(plan) })
        #expect(activity.outcome == .restored)
        let record = try await fixture.memory.cleanup().record()
        #expect(record.health?.history.first?.receipt == activity.receipt)
        #expect(record.history.first?.items.first?.status == .restored)
        #expect(record.history.first?.items.first?.restoredIdentity == activity.receipt?.restoredIdentity)
        #expect(record.history.first?.items.first?.canRestore == false)
        #expect(try Data(contentsOf: original) == bytes)
        #expect(!fixture.fm.fileExists(atPath: moved.trashURL.path))
    }

    @Test func redirectedNestedDataNewerDestinationAndChangedTargetCannotBeRestored() throws {
        let fixture = try HealthRecoveryFixture()
        let app = try fixture.app()
        let source = try fixture.makeTrashedSupport()
        let candidate = try fixture.candidate(app, kind: .applicationSupportDirectory, source: source)
        let outside = fixture.root.appending(component: "Other data")
        try Data([7]).write(to: outside)
        let link = source.appending(component: "Redirect")
        try fixture.fm.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(throws: ApplicationHealthRecoveryError.self) { try fixture.mutation.prepare(candidate) }
        try fixture.fm.removeItem(at: link)
        #expect(try Data(contentsOf: outside) == Data([7]))

        let plan = try fixture.mutation.prepare(candidate)
        try fixture.fm.createDirectory(at: plan.destinationURL, withIntermediateDirectories: false)
        let newer = plan.destinationURL.appending(component: "History.sqlite")
        try Data([8]).write(to: newer)
        #expect(throws: ApplicationHealthRecoveryError.conflict) { try fixture.mutation.perform(plan) }
        #expect(try Data(contentsOf: newer) == Data([8]))
        #expect(fixture.fm.fileExists(atPath: source.path))
        try fixture.fm.removeItem(at: plan.destinationURL)

        #expect(throws: ApplicationHealthRecoveryError.self) {
            try fixture.mutation.perform(plan, userProtectedDirectories: [fixture.library.path])
        }
        let executable = try #require(app.executableURL)
        let handle = try FileHandle(forWritingTo: executable)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n# Changed in place\n".utf8))
        try handle.close()
        #expect(throws: ApplicationHealthRecoveryError.changed) { try fixture.mutation.perform(plan) }
        #expect(fixture.fm.fileExists(atPath: source.path))
        #expect(!fixture.fm.fileExists(atPath: plan.destinationURL.path))
    }

    @Test func exactHistoricalPreferenceReceiptAllowsCollisionNameAndKnownPathAliases() throws {
        let fixture = try HealthRecoveryFixture()
        let app = try fixture.app()
        let source = fixture.trash.appending(component: "Preferences (historical).plist")
        let destination = fixture.preferences.appending(component: app.bundleID + ".plist")
        try Data([6]).write(to: source)
        let file = try #require(ApplicationDataIdentity.read(at: source))
        let parent = try #require(ApplicationDataIdentity.read(at: fixture.preferences))
        let trash = try #require(ApplicationDataIdentity.read(at: fixture.trash))
        func alternate(_ url: URL) -> URL {
            if url.path.hasPrefix("/private/var/") {
                return URL(fileURLWithPath: String(url.path.dropFirst("/private".count)))
            }
            if url.path.hasPrefix("/var/") { return URL(fileURLWithPath: "/private" + url.path) }
            return url
        }
        let history = ApplicationHealthHistoricalPath(id: UUID(), date: Date(), originalURL: alternate(destination),
            trashURL: alternate(source), fileIdentity: file.file, originalParentIdentity: parent.file, trashRootIdentity: trash.file)
        let candidate = try fixture.candidate(app, kind: .preferencesFile, source: source, evidence: .folderActivity(receipt: history))
        let plan = try fixture.mutation.prepare(candidate)
        #expect(plan.destinationURL.path == destination.path)
        #expect(!plan.requiresInferredDestinationConfirmation)
        let result = try fixture.mutation.perform(plan)
        #expect(result.restoredIdentity.file == file.file)
        #expect(try Data(contentsOf: destination) == Data([6]))

        // Filename-only association cannot authorize a different Trash leaf.
        let unproven = fixture.trash.appending(component: "Other.plist")
        try Data([1]).write(to: unproven)
        let direct = try fixture.candidate(app, kind: .preferencesFile, source: unproven)
        #expect(throws: ApplicationHealthRecoveryError.changed) { try fixture.mutation.prepare(direct) }
    }

    @Test func ambiguousInterruptedRecoveryPreservesTheIntentWithoutReplayingOrDeleting() async throws {
        let fixture = try HealthRecoveryFixture()
        let app = try fixture.app()
        let source = try fixture.makeTrashedSupport()
        let candidate = try fixture.candidate(app, kind: .applicationSupportDirectory, source: source)
        let plan = try fixture.mutation.prepare(candidate)
        let journal = fixture.memory.health()
        try await journal.begin(plan, confirmedOriginalLocation: true)

        // A separate external change removes the reviewed source and
        // occupies its original name with a different directory.
        let parked = fixture.root.appending(component: "Parked data", directoryHint: .isDirectory)
        try fixture.fm.moveItem(at: source, to: parked)
        try fixture.fm.createDirectory(at: plan.destinationURL, withIntermediateDirectories: false)
        let unrelated = plan.destinationURL.appending(component: "Different")
        try Data([11]).write(to: unrelated)
        let reopened = fixture.memory.health()
        await #expect(throws: ApplicationHealthRecoveryError.needsReview) {
            try await reopened.reconcile(mutation: fixture.mutation)
        }
        #expect(try await reopened.catalog().pending?.phase == .needsReview)
        await #expect(throws: ApplicationHealthRecoveryError.changed) {
            try await reopened.archiveUnresolved(activityID: UUID())
        }
        let activity = try await reopened.archiveUnresolved(activityID: plan.id)
        #expect(activity.outcome == .acknowledgedUnresolved)
        #expect(activity.receipt == nil)
        #expect(fixture.fm.fileExists(atPath: parked.path))
        #expect(try Data(contentsOf: unrelated) == Data([11]))
    }

    @Test func failedReviewCanBeExplicitlyRenewedWithANewOperationID() async throws {
        let fixture = try HealthRecoveryFixture()
        let app = try fixture.app()
        let source = try fixture.makeTrashedSupport()
        let candidate = try fixture.candidate(app, kind: .applicationSupportDirectory, source: source)
        let mutation = fixture.mutation
        let journal = fixture.memory.health()
        let first = try mutation.prepare(candidate)
        try await journal.begin(first, confirmedOriginalLocation: true)
        await #expect(throws: ApplicationHealthRecoveryError.changed) {
            try await journal.perform(first, mutation: mutation, validateAndMove: { throw ApplicationHealthRecoveryError.changed })
        }
        #expect(try await journal.catalog().history.first?.outcome == .failed)
        #expect(fixture.fm.fileExists(atPath: source.path))

        // The same issued diagnostic remains bound to the exact candidate,
        // but the next explicitly confirmed attempt has its own Activity ID.
        let retry = try mutation.prepare(candidate)
        #expect(retry.id != first.id)
        #expect(retry.candidateID == first.candidateID)
        #expect(retry.scanID == first.scanID)
        try await journal.begin(retry, confirmedOriginalLocation: true)
        let restored = try await journal.perform(retry, mutation: mutation, validateAndMove: { try mutation.perform(retry) })
        #expect(restored.outcome == .restored)
        #expect(try await journal.catalog().history.map(\.id) == [retry.id, first.id])
    }

    @Test func wholeSupportFingerprintMeasuresBoundedMetadataOnlyWork() throws {
        let fixture = try HealthRecoveryFixture()
        let app = try fixture.app()
        let source = try fixture.makeTrashedSupport()
        for index in 0..<1_000 {
            try Data([1]).write(to: source.appending(component: "File-\(index)"))
        }
        let candidate = try fixture.candidate(app, kind: .applicationSupportDirectory, source: source)
        var previous: String?
        var milliseconds: [Double] = []
        for _ in 0..<3 {
            let start = ContinuousClock.now
            let plan = try fixture.mutation.prepare(candidate)
            let elapsed = (ContinuousClock.now - start).components
            milliseconds.append(Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1_000_000_000_000_000)
            if let previous { #expect(plan.directoryFingerprint == previous) }
            previous = plan.directoryFingerprint
        }
        #expect(previous != nil)
        print("Health whole-support metadata fingerprint: 1,003 files, median of three = \(milliseconds.sorted()[1]) ms")
    }
}
