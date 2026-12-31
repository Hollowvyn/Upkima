import Foundation
import Testing
@testable import InstalledApps

struct SmartDeleteTrackerTests {
    @Test func nestedTrashMoveRequiresTwoCompleteStableSightingsAndIgnoreConsumesOneEvent() throws {
        let fixture = try SmartDeleteFixture()
        let initial = try fixture.install("Music Production/Sample", id: "test.sample")
        var tracker = SmartDeleteTracker(settlingInterval: 5)
        let seed = tracker.observe(snapshot: fixture.snapshot([initial]), trash: [], trashComplete: true,
                                   eligibleIdentities: [], now: fixture.start)
        #expect(seed.proposals.isEmpty)
        #expect(tracker.trackedApplications.map(\.identity) == [initial.identity])

        let originalParent = initial.url.deletingLastPathComponent()
        let trashedParent = fixture.trash.appendingPathComponent("Music Production 2")
        try FileManager.default.moveItem(at: originalParent, to: trashedParent)
        let trashedURL = trashedParent.appendingPathComponent(initial.url.lastPathComponent)
        let proof = try fixture.proof(trashedURL)
        let identity = try #require(initial.identity)
        let first = fixture.observation(&tracker, target: initial, proof: proof, at: 1)
        #expect(first.proposals.isEmpty)
        #expect(first.hasTentative)
        #expect(first.needsFollowup)

        let early = fixture.observation(&tracker, target: initial, proof: proof, at: 4)
        #expect(early.proposals.isEmpty)
        let mature = fixture.observation(&tracker, target: initial, proof: proof, at: 6)
        let proposal = try #require(mature.proposals.first)
        #expect(proposal.target.identity == identity)
        #expect(proposal.trash.url.path == trashedURL.path)
        #expect(mature.newProposalIDs == [proposal.id])
        #expect(!mature.hasTentative)
        #expect(mature.needsFollowup)

        let repeated = fixture.observation(&tracker, target: initial, proof: proof, at: 7)
        #expect(repeated.proposals.first?.id == proposal.id)
        #expect(repeated.newProposalIDs.isEmpty)
        #expect(tracker.ignore(proposal.id).proposals.isEmpty)
        #expect(fixture.observation(&tracker, target: initial, proof: proof, at: 12).proposals.isEmpty)

        // Restoration ends the old event. The same exact copy can be
        // independently removed later, even in a differently named folder.
        try FileManager.default.moveItem(at: trashedParent, to: originalParent)
        let restored = try fixture.fact(at: initial.url, discoveredAt: fixture.date(13))
        _ = tracker.observe(snapshot: fixture.snapshot([restored], at: 13), trash: [], trashComplete: true,
                            eligibleIdentities: [], now: fixture.date(13))
        let later = fixture.trash.appendingPathComponent("Another Location")
        try FileManager.default.moveItem(at: originalParent, to: later)
        let laterProof = try fixture.proof(later.appendingPathComponent(initial.url.lastPathComponent))
        _ = fixture.observation(&tracker, target: restored, proof: laterProof, at: 14)
        let next = fixture.observation(&tracker, target: restored, proof: laterProof, at: 19)
        #expect(next.proposals.count == 1)
        #expect(next.proposals.first?.id != proposal.id)
    }

    @Test func historicalTrashTemporaryAbsenceAndRenameAloneDoNotCreateOffers() throws {
        let fixture = try SmartDeleteFixture()
        let first = try fixture.install("Sample", id: "test.sample")
        let identity = try #require(first.identity)
        let trashed = try fixture.move(first)
        let proof = try fixture.proof(trashed)
        var tracker = SmartDeleteTracker(settlingInterval: 1)
        let old = tracker.observe(snapshot: fixture.snapshot([]), trash: [proof], trashComplete: true,
                                  eligibleIdentities: [identity], now: fixture.start)
        #expect(old.proposals.isEmpty)
        #expect(tracker.observe(snapshot: fixture.snapshot([], at: 3), trash: [proof], trashComplete: true,
                                eligibleIdentities: [identity], now: fixture.date(3)).proposals.isEmpty)

        tracker.reset()
        try FileManager.default.moveItem(at: trashed, to: first.url)
        _ = tracker.observe(snapshot: fixture.snapshot([first], at: 4), trash: [], trashComplete: true,
                            eligibleIdentities: [], now: fixture.date(4))
        let renamedURL = fixture.apps.appendingPathComponent("Renamed.app")
        try FileManager.default.moveItem(at: first.url, to: renamedURL)
        let renamed = try fixture.fact(at: renamedURL, discoveredAt: fixture.date(5))
        let renamedState = tracker.observe(snapshot: fixture.snapshot([renamed], at: 5), trash: [], trashComplete: true,
                                           eligibleIdentities: [], now: fixture.date(5))
        #expect(renamedState.proposals.isEmpty)
        #expect(tracker.trackedApplications.first?.url.path == renamedURL.path)

        // Missing without exact Trash proof is not an uninstall. A later
        // discovery of that unrelated relocation must not create an offer.
        let outside = fixture.root.appendingPathComponent("Relocated.app")
        try FileManager.default.moveItem(at: renamedURL, to: outside)
        let missing = tracker.observe(snapshot: fixture.snapshot([], at: 6), trash: [], trashComplete: true,
                                      eligibleIdentities: [identity], now: fixture.date(6))
        #expect(missing.proposals.isEmpty)
        #expect(tracker.trackedApplications.isEmpty)
    }

    @Test func incompleteObservationWithdrawsOffersAndDoesNotAdvanceTentativeTiming() throws {
        let fixture = try SmartDeleteFixture()
        let app = try fixture.install("Sample", id: "test.sample")
        let identity = try #require(app.identity)
        var tracker = SmartDeleteTracker(settlingInterval: 5)
        _ = tracker.observe(snapshot: fixture.snapshot([app]), trash: [], trashComplete: true,
                            eligibleIdentities: [], now: fixture.start)
        let proof = try fixture.proof(fixture.move(app))
        _ = fixture.observation(&tracker, target: app, proof: proof, at: 1)
        let partial = tracker.observe(snapshot: fixture.snapshot([], at: 4, incomplete: true), trash: [proof],
                                      trashComplete: true, eligibleIdentities: [identity], now: fixture.date(4))
        #expect(partial.proposals.isEmpty)
        #expect(partial.needsFollowup)
        #expect(tracker.trackedApplications.first?.identity == identity)

        let recovered = fixture.observation(&tracker, target: app, proof: proof, at: 100)
        #expect(recovered.proposals.isEmpty)
        #expect(recovered.hasTentative)
        let confirmed = fixture.observation(&tracker, target: app, proof: proof, at: 105)
        let proposal = try #require(confirmed.proposals.first)
        let inaccessible = tracker.observe(snapshot: fixture.snapshot([], at: 106), trash: [],
                                           trashComplete: false, eligibleIdentities: [], now: fixture.date(106))
        #expect(inaccessible.proposals.isEmpty)
        #expect(tracker.proposals.isEmpty)
        let restoredAccess = fixture.observation(&tracker, target: app, proof: proof, at: 107)
        #expect(restoredAccess.proposals.first?.id == proposal.id)
        #expect(restoredAccess.newProposalIDs.isEmpty)
    }

    @Test func duplicateReplacementOrRestoreInvalidatesPendingProposalAndCannotReofferOldCopy() throws {
        let fixture = try SmartDeleteFixture()
        let old = try fixture.install("Old", id: "test.example.app", version: "5")
        var tracker = SmartDeleteTracker(settlingInterval: 1)
        _ = tracker.observe(snapshot: fixture.snapshot([old]), trash: [], trashComplete: true,
                            eligibleIdentities: [], now: fixture.start)
        let trashedURL = try fixture.move(old)
        let proof = try fixture.proof(trashedURL)
        _ = fixture.observation(&tracker, target: old, proof: proof, at: 1)
        let offered = fixture.observation(&tracker, target: old, proof: proof, at: 2)
        #expect(offered.proposals.count == 1)

        let replacement = try fixture.install("New", id: old.bundleID, version: "6")
        let changed = fixture.observation(&tracker, target: old, proof: proof, current: [replacement], at: 3)
        #expect(changed.proposals.isEmpty)
        #expect(!changed.hasTentative)
        _ = try fixture.move(replacement)
        #expect(fixture.observation(&tracker, target: old, proof: proof, at: 4).proposals.isEmpty)

        try FileManager.default.moveItem(at: trashedURL, to: old.url)
        let restored = try fixture.fact(at: old.url, discoveredAt: fixture.date(5))
        _ = tracker.observe(snapshot: fixture.snapshot([restored], at: 5), trash: [], trashComplete: true,
                            eligibleIdentities: [], now: fixture.date(5))
        #expect(!SmartDeleteEligibility.canPropose(target: restored, trash: proof,
            snapshot: fixture.snapshot([restored], at: 5), protection: .init(), now: fixture.date(5)))
    }

    @Test func managedAndUncertainSourcesNeverTreatReplacementAsAnUninstall() throws {
        let fixture = try SmartDeleteFixture()
        for source in [InstallationSource.homebrew, .appStore, .vendorUpdater, .conflicting, .unknown] {
            let old = try fixture.install("App-\(source.rawValue)", id: "test.\(source.rawValue)", source: source)
            var tracker = SmartDeleteTracker(settlingInterval: 1)
            #expect(!SmartDeleteEligibility.canTrack(old))
            _ = tracker.observe(snapshot: fixture.snapshot([old]), trash: [], trashComplete: true,
                                eligibleIdentities: [], now: fixture.start)
            let proof = try fixture.proof(fixture.move(old))
            #expect(!SmartDeleteEligibility.canPropose(target: old, trash: proof, snapshot: fixture.snapshot([], at: 1),
                                                       protection: .init(), now: fixture.date(1)))
            #expect(fixture.observation(&tracker, target: old, proof: proof, at: 10).proposals.isEmpty)
        }

        // A manual-to-Homebrew replacement may have a receipt before the
        // replacement app arrives. Its filename claim is ambiguity only.
        let manual = try fixture.install("Sample", id: "test.manual")
        let proof = try fixture.proof(fixture.move(manual))
        let claims = [manual.url.lastPathComponent: [
            CaskLink(brew: fixture.root.appendingPathComponent("brew"), token: "sample", installed: "2",
                     path: manual.url.path, hasReceipt: true, isSymbolicLink: false)
        ]]
        let replacing = InstalledAppsSnapshot(applications: [], discoveredAt: fixture.date(12), caskLinks: claims)
        #expect(!SmartDeleteEligibility.canPropose(target: manual, trash: proof, snapshot: replacing,
                                                   protection: .init(), now: fixture.date(12)))
    }

    @Test func freshRunningFactsPersonalLocksAndChangedTrashIdentityInvalidateProof() throws {
        let fixture = try SmartDeleteFixture()
        let app = try fixture.install("Sample", id: "test.sample", historicalRunning: true)
        let trashedURL = try fixture.move(app)
        let proof = try fixture.proof(trashedURL)
        let idle = fixture.snapshot([], at: 1)
        // Historical running state does not block a fresh safe observation.
        #expect(SmartDeleteEligibility.canPropose(target: app, trash: proof, snapshot: idle,
                                                  protection: .init(), now: fixture.date(1)))
        let running = InstalledAppsSnapshot(applications: [], runningApplications: [
            RunningApplicationFact(processID: 99, executableURL: trashedURL.appendingPathComponent("Contents/MacOS/Sample"))
        ], discoveredAt: fixture.date(1))
        #expect(!SmartDeleteEligibility.canPropose(target: app, trash: proof, snapshot: running,
                                                   protection: .init(), now: fixture.date(1)))
        let locked = ApplicationCleanerProtection(lockedBundleIDs: [app.bundleID])
        #expect(!SmartDeleteEligibility.canPropose(target: app, trash: proof, snapshot: idle,
                                                   protection: locked, now: fixture.date(1)))

        let old = fixture.root.appendingPathComponent("Previous.app")
        try FileManager.default.moveItem(at: trashedURL, to: old)
        try FileManager.default.copyItem(at: old, to: trashedURL)
        #expect(!proof.isCurrent())
        #expect(try fixture.proof(trashedURL).identity != proof.identity)
        #expect(!SmartDeleteEligibility.canPropose(target: app, trash: proof, snapshot: idle,
                                                   protection: .init(), now: fixture.date(1)))
    }

    @Test func ownedReservationSuppressionOutlivesDelayedEventsAndIsBounded() async throws {
        let fixture = try SmartDeleteFixture()
        let app = try fixture.install("Sample", id: "test.sample")
        let identity = try #require(app.identity)
        let registry = ApplicationOperationRegistry()
        let ticket = try #require(await registry.reserve(kind: .removal, url: app.url, bundleID: app.bundleID,
                                                          copyIdentity: identity.token, now: fixture.date(1)))
        #expect(await registry.operations(since: fixture.date(2)).first?.id == ticket)
        await registry.release(ticket, now: fixture.date(3))
        #expect(await registry.active() == nil)
        let owned = try #require(await registry.operations(since: fixture.start).first)
        #expect(owned.finishedAt == fixture.date(3))
        #expect(SmartDeleteEligibility.operationMayBeRelated(owned, target: app))
        #expect(await registry.operations(since: fixture.date(4)).isEmpty)

        var tracker = SmartDeleteTracker(settlingInterval: 1)
        _ = tracker.observe(snapshot: fixture.snapshot([app]), trash: [], trashComplete: true,
                            eligibleIdentities: [], now: fixture.start)
        let proof = try fixture.proof(fixture.move(app))
        let after = tracker.observe(snapshot: fixture.snapshot([], at: 4), trash: [proof], trashComplete: true,
                                    eligibleIdentities: [identity], suppressedIdentities: [identity], now: fixture.date(4))
        #expect(after.proposals.isEmpty)
        #expect(!after.hasTentative)
        #expect(fixture.observation(&tracker, target: app, proof: proof, at: 9).proposals.isEmpty)

        for index in 0..<140 {
            let next = try #require(await registry.reserve(kind: .update, url: app.url, bundleID: app.bundleID,
                                                            now: fixture.date(Double(index + 10))))
            await registry.release(next, now: fixture.date(Double(index + 10)))
        }
        let retained = await registry.operations(since: fixture.start)
        #expect(retained.count == 128)
        #expect(!retained.contains { $0.id == ticket })
    }
}

private final class SmartDeleteFixture {
    let root = URL.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    let start = Date(timeIntervalSince1970: 10_000)
    var apps: URL { root.appendingPathComponent("Applications") }
    var trash: URL { root.appendingPathComponent(".Trash") }
    let trashIdentity: ApplicationDataIdentity

    init() throws {
        let applications = root.appendingPathComponent("Applications")
        let trash = root.appendingPathComponent(".Trash")
        try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
        trashIdentity = try #require(ApplicationDataIdentity.read(at: trash))
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func date(_ offset: Double) -> Date { start.addingTimeInterval(offset) }

    func snapshot(_ applications: [InstalledApplication], at offset: Double = 0,
                  incomplete: Bool = false) -> InstalledAppsSnapshot {
        InstalledAppsSnapshot(applications: applications, incomplete: incomplete, discoveredAt: date(offset))
    }

    func install(_ name: String, id: String, version: String = "1", source: InstallationSource = .manual,
                 historicalRunning: Bool = false) throws -> InstalledApplication {
        let url = apps.appendingPathComponent(name + ".app")
        let executable = url.appendingPathComponent("Contents/MacOS/Sample")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        try PropertyListEncoder().encode(["CFBundleIdentifier": id, "CFBundleExecutable": "Sample",
                                          "CFBundleShortVersionString": version, "CFBundleVersion": "1"])
            .write(to: url.appendingPathComponent("Contents/Info.plist"))
        return try fact(at: url, discoveredAt: start, source: source, historicalRunning: historicalRunning)
    }

    func fact(at url: URL, discoveredAt: Date, source: InstallationSource = .manual,
              historicalRunning: Bool = false) throws -> InstalledApplication {
        let data = try #require(ApplicationBundleMetadata(at: url))
        return InstalledApplication(url: data.url, bundleID: data.bundleID, name: data.name, version: data.version,
                                    build: data.build, identity: data.identity, executableURL: data.executableURL,
                                    source: source, isUserControlledCopy: true, running: historicalRunning, discoveredAt: discoveredAt)
    }

    func move(_ app: InstalledApplication) throws -> URL {
        let url = trash.appendingPathComponent(app.url.lastPathComponent)
        try FileManager.default.moveItem(at: app.url, to: url)
        return url
    }

    func proof(_ url: URL) throws -> SmartDeleteTrashCopy {
        try #require(SmartDeleteTrashCopy.inspect(url: url, root: trash, rootIdentity: trashIdentity))
    }

    func observation(_ tracker: inout SmartDeleteTracker, target: InstalledApplication, proof: SmartDeleteTrashCopy,
                     current: [InstalledApplication] = [], at offset: Double) -> SmartDeleteState {
        let current = snapshot(current, at: offset)
        let eligible = SmartDeleteEligibility.canPropose(target: target, trash: proof, snapshot: current,
                                                         protection: .init(), now: date(offset))
        return tracker.observe(snapshot: current, trash: [proof], trashComplete: true,
                               eligibleIdentities: eligible ? [proof.identity] : [], now: date(offset))
    }
}
