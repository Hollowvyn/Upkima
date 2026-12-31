import Darwin
import Foundation
import Testing
@testable import InstalledApps

private final class DuplicateInventoryFixture {
    let root: URL
    var applications: URL { root.appendingPathComponent("Applications") }

    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func install(_ filename: String, name: String = "Editor", identifier: String = "test.duplicate.editor",
                 version: String = "1.0", executable: String = "Editor", parent: URL? = nil) throws -> URL {
        let url = (parent ?? applications).appendingPathComponent(filename + ".app")
        let macOS = url.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": identifier, "CFBundleDisplayName": name,
                    "CFBundleShortVersionString": version, "CFBundleVersion": "1", "CFBundleExecutable": executable]
        try PropertyListEncoder().encode(info).write(to: url.appendingPathComponent("Contents/Info.plist"))
        let binary = macOS.appendingPathComponent(executable)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: binary)
        guard chmod(binary.path, 0o700) == 0 else { throw POSIXError(.EACCES) }
        return url
    }

    func fact(_ url: URL, location: ApplicationLocation = .applicationRoot, source: InstallationSource = .manual,
              team: String? = nil, signer: String? = nil, helperIDs: Set<String> = [], running: Bool = false) throws -> InstalledApplication {
        let metadata = try #require(ApplicationBundleMetadata(at: url))
        return InstalledApplication(url: metadata.url, bundleID: metadata.bundleID, name: metadata.name,
            version: metadata.version, build: metadata.build, identity: metadata.identity,
            executableURL: metadata.executableURL, fromStore: source == .appStore, hasUpdater: source == .vendorUpdater,
            signingTeam: team, signingIdentifier: signer, helperBundleIDs: helperIDs, source: source,
            isUserControlledCopy: true, running: running, location: location, metadataComplete: metadata.metadataComplete)
    }

    func service(running: [RunningApplicationFact] = []) -> InstalledAppsService {
        InstalledAppsService(roots: [applications], supportHome: root, runningApplications: { running },
                             duplicateVolumeProbe: { app in
            DuplicateVolumeEvidence(kind: .internalVolume, readOnly: false, device: app.identity?.device)
        })
    }
}

struct DuplicateApplicationReviewTests {
    @Test func lowerVersionRunningCopyIsRecommendedWithoutAutomaticTargetSelection() async throws {
        let fixture = try DuplicateInventoryFixture()
        let active = try fixture.install("Editor 1", version: "1.0")
        let other = try fixture.install("Editor 9", version: "9.0")
        let service = fixture.service(running: [RunningApplicationFact(processID: 42, bundleID: "test.duplicate.editor", url: active)])
        let snapshot = try await service.duplicateGroups()
        let group = try #require(snapshot.groups.first)
        #expect(group.kind == .verifiedCopies && group.complete && group.copies.count == 2)
        #expect(group.recommendedRetainedCopyID == active.path)
        #expect(group.recommendationReason.contains("running"))
        #expect(group.copies.first(where: { $0.id == other.path })?.canReviewRemoval == true)
        #expect(group.copies.first(where: { $0.id == active.path })?.canReviewRemoval == false)
        let same = try await service.reviewDuplicateRemoval(groupID: group.id, targetID: other.path, retainedID: other.path)
        #expect(same == nil)
        let reversed = try await service.reviewDuplicateRemoval(groupID: group.id, targetID: active.path, retainedID: other.path)
        #expect(reversed == nil)
        let reviewed = try await service.reviewDuplicateRemoval(groupID: group.id, targetID: other.path, retainedID: active.path)
        let proof = try #require(reviewed)
        #expect(proof.target.url.path == other.path && proof.retained.url.path == active.path)
        #expect(proof.evidence.contains(.bundleIdentifier) && proof.evidence.contains(.executableName))
        #expect(try await service.revalidateDuplicate(proof) != nil)

        // Replacing the retained binary with a same-name, same-version bundle
        // cannot inherit the explicit keep decision.
        try FileManager.default.moveItem(at: active, to: fixture.root.appendingPathComponent("Parked.app"))
        _ = try fixture.install("Editor 1", version: "1.0")
        #expect(try await service.revalidateDuplicate(proof) == nil)
    }

    @Test func changedExecutableRestoredPathAndDevelopmentRoleInvalidateReviewedPair() async throws {
        let fixture = try DuplicateInventoryFixture()
        let target = try fixture.install("Editor", parent: fixture.applications.appendingPathComponent("Other Install"))
        let retained = try fixture.install("Editor Current")
        let service = fixture.service()
        let snapshot = try await service.duplicateGroups()
        let group = try #require(snapshot.groups.first)
        let initial = try await service.reviewDuplicateRemoval(groupID: group.id, targetID: target.path, retainedID: retained.path)
        let proof = try #require(initial)
        let binary = retained.appendingPathComponent("Contents/MacOS/Editor")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: binary, options: .atomic)
        #expect(chmod(binary.path, 0o700) == 0)
        #expect(ApplicationFileIdentity.read(at: retained) == proof.retained.identity)
        #expect(try await service.revalidateDuplicate(proof) == nil)

        let updated = try await service.reviewDuplicateRemoval(groupID: group.id, targetID: target.path, retainedID: retained.path)
        let replacement = try #require(updated)
        let parked = fixture.root.appendingPathComponent("Moved Editor.app")
        try FileManager.default.moveItem(at: target, to: parked)
        try FileManager.default.moveItem(at: parked, to: target)
        #expect(ApplicationFileIdentity.read(at: target) == replacement.target.identity)
        #expect(try await service.revalidateDuplicate(replacement) == nil)

        let restored = try await service.reviewDuplicateRemoval(groupID: group.id, targetID: target.path, retainedID: retained.path)
        let reviewed = try #require(restored)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent().appendingPathComponent(".git"), withIntermediateDirectories: true)
        #expect(try await service.revalidateDuplicate(reviewed) == nil)
        let current = try await service.duplicateGroups()
        let copy = try #require(current.groups.first?.copies.first { $0.id == target.path })
        #expect(copy.role == .development && !copy.canReviewRemoval)
    }

    @Test func identicalIdentifiersNeedCorroborationAndNonconflictingSigningEvidence() throws {
        let fixture = try DuplicateInventoryFixture()
        let a = try fixture.install("Editor", name: "Editor")
        let b = try fixture.install("Other", name: "Other", executable: "Unrelated")
        let first = try fixture.fact(a)
        let second = try fixture.fact(b)
        let ambiguous = DuplicateApplicationReview(snapshot: InstalledAppsSnapshot(applications: [first, second]),
            volumeEvidence: { _ in .internalWritable }).groups()
        let group = try #require(ambiguous.groups.first)
        #expect(group.kind == .ambiguous)
        #expect(group.copies.allSatisfy { !$0.canReviewRemoval })
        #expect(group.recommendedRetainedCopyID == nil)

        let c = try fixture.install("Editor Again")
        let signed = try fixture.fact(a, team: "TEAM-ONE", signer: "test.duplicate.editor")
        let conflicting = try fixture.fact(c, team: "TEAM-TWO", signer: "test.duplicate.editor")
        let review = DuplicateApplicationReview(snapshot: InstalledAppsSnapshot(applications: [signed, conflicting]),
            volumeEvidence: { _ in .internalWritable })
        let conflict = try #require(review.groups().groups.first)
        #expect(conflict.kind == .ambiguous)
        #expect(review.proof(groupID: conflict.id, targetID: signed.id, retainedID: conflicting.id) == nil)
        let approved = try fixture.fact(c, team: "TEAM-ONE", signer: "test.duplicate.editor")
        let verified = DuplicateApplicationReview(snapshot: InstalledAppsSnapshot(applications: [signed, approved]),
            volumeEvidence: { _ in .internalWritable })
        let sameTeam = try #require(verified.groups().groups.first)
        #expect(sameTeam.kind == .verifiedCopies && sameTeam.recommendedRetainedCopyID == nil)
        #expect(sameTeam.copies.allSatisfy { $0.evidence.contains(.signingTeam) })
        #expect(verified.proof(groupID: sameTeam.id, targetID: signed.id, retainedID: approved.id) != nil)
    }

    @Test func stableAndBetaEditionsCannotBecomeUninstallPairs() throws {
        let fixture = try DuplicateInventoryFixture()
        let stableURL = try fixture.install("Editor", version: "5.0")
        let betaURL = try fixture.install("Editor Beta", name: "Editor Beta", version: "6.0-beta.1")
        let stable = try fixture.fact(stableURL)
        let beta = try fixture.fact(betaURL)
        let sameID = DuplicateApplicationReview(snapshot: InstalledAppsSnapshot(applications: [stable, beta]),
            volumeEvidence: { _ in .internalWritable })
        let group = try #require(sameID.groups().groups.first)
        #expect(group.kind == .separateEditions)
        #expect(Set(group.copies.map(\.edition)) == Set([.stable, .beta]))
        #expect(group.copies.allSatisfy { !$0.canReviewRemoval })
        #expect(sameID.proof(groupID: group.id, targetID: stable.id, retainedID: beta.id) == nil)

        let canaryURL = try fixture.install("Editor Canary", name: "Editor Canary", identifier: "test.duplicate.editor.canary")
        let canary = try fixture.fact(canaryURL)
        let distinctIDs = DuplicateApplicationReview(snapshot: InstalledAppsSnapshot(applications: [stable, canary]),
            volumeEvidence: { _ in .internalWritable })
        let related = try #require(distinctIDs.groups().groups.first)
        #expect(related.kind == .separateEditions && related.copies.count == 2)
        #expect(related.copies.allSatisfy { !$0.canReviewRemoval })
        #expect(related.recommendedRetainedCopyID == nil)
    }

    @Test func backupDevelopmentMountedExternalTrashSystemEmbeddedAndManagedCopiesRemainProtected() throws {
        let fixture = try DuplicateInventoryFixture()
        let target = try fixture.fact(fixture.install("Editor Manual"))
        let managed = try fixture.fact(fixture.install("Editor Managed"), source: .appStore)
        let backup = try fixture.fact(fixture.install("Editor", parent: fixture.root.appendingPathComponent("Documents/Maintenance Backups")), location: .additional)
        let repo = fixture.root.appendingPathComponent("Repository")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let development = try fixture.fact(fixture.install("Editor", parent: repo), location: .additional)
        let external = try fixture.fact(fixture.install("Editor", parent: fixture.root.appendingPathComponent("External")), location: .additional)
        let image = try fixture.fact(fixture.install("Editor", parent: fixture.root.appendingPathComponent("Image")), location: .runningOutsideRoots)
        let network = try fixture.fact(fixture.install("Editor", parent: fixture.root.appendingPathComponent("Network")), location: .runningOutsideRoots)
        let unknown = try fixture.fact(fixture.install("Editor", parent: fixture.root.appendingPathComponent("UnverifiedVolume")), location: .additional)
        let trash = try fixture.fact(fixture.install("Editor", parent: fixture.root.appendingPathComponent(".Trash")), location: .runningOutsideRoots)
        let system = try fixture.fact(fixture.install("Editor System"), location: .system)
        let embedded = try fixture.fact(fixture.install("Editor", parent: target.url.appendingPathComponent("Contents/Library/LoginItems")), location: .runningOutsideRoots)
        let copies = [target, managed, backup, development, external, image, network, unknown, trash, system, embedded]
        let expected: [String: DuplicateCopyRole] = [target.id: .installed, managed.id: .installed,
            backup.id: .possibleBackup, development.id: .development, external.id: .externalVolume,
            image.id: .mountedDiskImage, network.id: .networkVolume, unknown.id: .unknown,
            trash.id: .trash, system.id: .system, embedded.id: .embedded]
        let review = DuplicateApplicationReview(snapshot: InstalledAppsSnapshot(applications: copies), volumeEvidence: { app in
            switch app.id {
            case external.id: DuplicateVolumeEvidence(kind: .externalVolume, readOnly: false)
            case image.id: DuplicateVolumeEvidence(kind: .diskImage, readOnly: true)
            case network.id: DuplicateVolumeEvidence(kind: .networkVolume)
            case unknown.id: DuplicateVolumeEvidence(kind: .unknown)
            default: .internalWritable
            }
        })
        let group = try #require(review.groups().groups.first)
        #expect(group.kind == .verifiedCopies && group.copies.count == copies.count)
        #expect(group.recommendedRetainedCopyID == managed.id)
        for copy in group.copies {
            #expect(copy.role == expected[copy.id])
            #expect(copy.canReviewRemoval == (copy.id == target.id))
            #expect(copy.isViableRetainedCopy == (copy.id == target.id || copy.id == managed.id))
        }
        #expect(review.proof(groupID: group.id, targetID: target.id, retainedID: managed.id) != nil)
        #expect(review.proof(groupID: group.id, targetID: managed.id, retainedID: target.id) == nil)
        #expect(review.proof(groupID: group.id, targetID: target.id, retainedID: backup.id) == nil)
    }

    @Test func incompleteScanAndRunningHelperBlockPreviouslyCorroboratedPairs() throws {
        let fixture = try DuplicateInventoryFixture()
        let a = try fixture.fact(fixture.install("Editor"), helperIDs: ["test.duplicate.helper"])
        let b = try fixture.fact(fixture.install("Editor Copy"))
        let partial = DuplicateApplicationReview(snapshot: InstalledAppsSnapshot(applications: [a, b], incomplete: true),
            volumeEvidence: { _ in .internalWritable })
        let group = try #require(partial.groups().groups.first)
        #expect(!group.complete && group.copies.allSatisfy { !$0.canReviewRemoval })
        #expect(partial.proof(groupID: group.id, targetID: a.id, retainedID: b.id) == nil)
        let helper = RunningApplicationFact(processID: 2, bundleID: "test.duplicate.helper")
        let running = DuplicateApplicationReview(snapshot: InstalledAppsSnapshot(applications: [a, b], runningApplications: [helper]),
            volumeEvidence: { _ in .internalWritable })
        #expect(running.proof(groupID: group.id, targetID: a.id, retainedID: b.id) == nil)
    }

    @Test func typedNarrowHistoricalBackupApprovalDoesNotWatchOrCrawlUnapprovedLocations() async throws {
        let fixture = try DuplicateInventoryFixture()
        let active = try fixture.install("Editor", version: "1.0")
        let backups = fixture.root.appendingPathComponent("Library/Backups")
        let selected = backups.appendingPathComponent("Historical Editor")
        let backup = try fixture.install("Editor", version: "8.0", parent: selected.appendingPathComponent("2024.10"))
        let unrelated = try fixture.install("Editor", version: "9.0", parent: backups.appendingPathComponent("Other Folder"))
        let embedded = try fixture.install("Editor", version: "10.0", parent: backup.appendingPathComponent("Contents/Library/LoginItems"))
        let service = fixture.service()
        await #expect(throws: ApplicationDiscoveryRootError.self) { try await service.approveDiscoveryRoot(backups) }
        await #expect(throws: ApplicationDiscoveryRootError.self) { try await service.approveDiscoveryRoot(backup) }
        await #expect(throws: ApplicationDiscoveryRootError.self) { try await service.approveDiscoveryRoot(embedded.deletingLastPathComponent()) }
        let withoutApproval = try await service.duplicateGroups()
        #expect(withoutApproval.groups.isEmpty)
        let approval = try await service.approveDiscoveryRoot(selected)
        let persisted = try JSONDecoder().decode(ApplicationDiscoveryRootApproval.self, from: JSONEncoder().encode(approval))
        await service.applyDiscoveryApprovals([persisted])
        let roots = await service.observationRoots()
        #expect(roots.map(\.path) == [fixture.applications.path])
        let snapshot = try await service.duplicateGroups()
        let group = try #require(snapshot.groups.first)
        #expect(!snapshot.incomplete && group.copies.count == 2)
        #expect(group.recommendedRetainedCopyID == active.path)
        #expect(!group.copies.contains { $0.id == unrelated.path || $0.id == embedded.path })
        let historical = try #require(group.copies.first { $0.id == backup.path })
        #expect(historical.role == .possibleBackup && !historical.canReviewRemoval && !historical.isViableRetainedCopy)
        #expect(await service.mayEstimateBundleSize(historical.application))
        // Reapplying the same preferences leaves the shared scan available.
        let before = await service.cachedSnapshot()?.discoveredAt
        await service.applyDiscoveryApprovals([persisted])
        #expect(await service.cachedSnapshot()?.discoveredAt == before)
        await service.applyDiscoveryApprovals([])
        #expect(!(await service.mayEstimateBundleSize(historical.application)))
        #expect(try await service.duplicateGroups().groups.isEmpty)
    }

    @Test func narrowDerivedDataBuildConfigurationShowsProtectedDevelopmentCopy() async throws {
        let fixture = try DuplicateInventoryFixture()
        let active = try fixture.install("Editor")
        let derivedData = fixture.root.appendingPathComponent("Library/Developer/Xcode/DerivedData")
        let products = derivedData.appendingPathComponent("Editor-Project/Build/Products")
        let debug = products.appendingPathComponent("Debug")
        let development = try fixture.install("Editor", version: "4.0", parent: debug)
        let release = try fixture.install("Editor", version: "5.0", parent: products.appendingPathComponent("Release"))
        let service = fixture.service()
        await #expect(throws: ApplicationDiscoveryRootError.self) { try await service.approveDiscoveryRoot(derivedData) }
        await #expect(throws: ApplicationDiscoveryRootError.self) { try await service.approveDiscoveryRoot(products) }
        let approval = try await service.approveDiscoveryRoot(debug)
        await service.applyDiscoveryApprovals([approval])
        let snapshot = try await service.duplicateGroups()
        let group = try #require(snapshot.groups.first)
        let copy = try #require(group.copies.first { $0.id == development.path })
        #expect(!snapshot.incomplete && group.copies.count == 2 && group.recommendedRetainedCopyID == active.path)
        #expect(copy.role == .development && !copy.canReviewRemoval && !copy.isViableRetainedCopy)
        #expect(!group.copies.contains { $0.id == release.path })
        let roots = await service.observationRoots()
        #expect(roots.map(\.path) == [fixture.applications.path])
    }

    @Test func legacyHintsAndChangedApprovedRootFailClosedWithoutReadingNewContents() async throws {
        let fixture = try DuplicateInventoryFixture()
        _ = try fixture.install("Editor")
        let selected = fixture.root.appendingPathComponent("Old Installations")
        let backup = try fixture.install("Editor", parent: selected)
        let service = fixture.service()
        await service.applyDiscoveryApprovals([], unapprovedHints: [selected])
        let legacy = try await service.duplicateGroups()
        #expect(legacy.incomplete && legacy.unreadableRoots.contains { $0.path == selected.path } && legacy.groups.isEmpty)
        let approval = try await service.approveDiscoveryRoot(selected)
        await service.applyDiscoveryApprovals([approval], unapprovedHints: [selected])
        let verified = try await service.duplicateGroups()
        let group = try #require(verified.groups.first)
        let historical = try #require(group.copies.first { $0.id == backup.path })
        let mayEstimate = await service.mayEstimateBundleSize(historical.application)
        #expect(!verified.incomplete && mayEstimate)

        // Even preserving an app's inode at the previous path cannot renew a
        // replaced approved directory's discovery or size authority.
        let parked = fixture.root.appendingPathComponent("Parked Directory")
        try FileManager.default.moveItem(at: selected, to: parked)
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: parked.appendingPathComponent(backup.lastPathComponent), to: backup)
        #expect(!(await service.mayEstimateBundleSize(historical.application)))
        let replaced = try await service.duplicateGroups()
        #expect(replaced.incomplete && replaced.unreadableRoots.contains { $0.path == selected.path } && replaced.groups.isEmpty)
        try FileManager.default.moveItem(at: selected, to: fixture.root.appendingPathComponent("Replaced"))
        try FileManager.default.createSymbolicLink(at: selected, withDestinationURL: parked)
        let redirected = try await service.duplicateGroups()
        #expect(redirected.incomplete && redirected.groups.isEmpty)
        await #expect(throws: ApplicationDiscoveryRootError.self) { try await service.approveDiscoveryRoot(selected) }

        let outside = try DuplicateInventoryFixture()
        await #expect(throws: ApplicationDiscoveryRootError.self) { try await service.approveDiscoveryRoot(outside.applications) }
    }

    @Test func additionalDiscoveryDoesNotFollowSymlinkOrEnterComponentPackage() async throws {
        let fixture = try DuplicateInventoryFixture()
        _ = try fixture.install("Editor")
        let selected = fixture.root.appendingPathComponent("Copies")
        let approved = try fixture.install("Editor", parent: selected)
        let hidden = try fixture.install("Editor", parent: selected.appendingPathComponent("Plugin.prefPane/Contents"))
        let other = try fixture.install("Editor", parent: fixture.root.appendingPathComponent("Unapproved"))
        try FileManager.default.createSymbolicLink(at: selected.appendingPathComponent("Redirected"), withDestinationURL: other.deletingLastPathComponent())
        let service = fixture.service()
        let approval = try await service.approveDiscoveryRoot(selected)
        await service.applyDiscoveryApprovals([approval])
        let review = try await service.duplicateGroups()
        let group = try #require(review.groups.first)
        #expect(review.incomplete && group.copies.count == 2)
        #expect(group.copies.contains { $0.id == approved.path })
        #expect(!group.copies.contains { $0.id == other.path || $0.id == hidden.path })
        #expect(group.copies.allSatisfy { !$0.canReviewRemoval })
    }
    @Test func discoveryPolicyRejectsBroadAndDataVolumeAliasLocations() throws {
        let fixture = try DuplicateInventoryFixture()
        let policy = ApplicationDiscoveryRootPolicy(home: fixture.root, standardRoots: [fixture.applications],
                                                    fixtureScope: nil, live: true)
        #expect(!policy.allows(fixture.root))
        #expect(!policy.allows(fixture.applications))
        #expect(!policy.allows(URL(fileURLWithPath: fixture.applications.path.uppercased())))
        #expect(!policy.allows(URL(fileURLWithPath: "/System/Volumes/Data" + fixture.root.path)))
        #expect(!policy.allows(URL(fileURLWithPath: "/System/Volumes/Data/Users")))
        #expect(!policy.allows(URL(fileURLWithPath: "/Volumes")))
    }

    @Test func approvedRootScanAndGroupingPerformanceSample() async throws {
        let fixture = try DuplicateInventoryFixture()
        let extra = fixture.root.appendingPathComponent("Historical Copies")
        for index in 0..<80 {
            let label = "Editor \(index)"
            let identifier = "test.duplicate.fixture\(index)"
            _ = try fixture.install(label, name: label, identifier: identifier)
            if index < 20 { _ = try fixture.install(label, name: label, identifier: identifier, parent: extra) }
        }
        for index in 0..<500 { try Data().write(to: extra.appendingPathComponent("File-\(index).txt")) }
        let service = fixture.service()
        let started = Date()
        let baseline = try await service.freshSnapshot()
        let baseMilliseconds = Date().timeIntervalSince(started) * 1_000
        let approval = try await service.approveDiscoveryRoot(extra)
        await service.applyDiscoveryApprovals([approval])
        let expandedStart = Date()
        let expanded = try await service.freshSnapshot()
        let expandedMilliseconds = Date().timeIntervalSince(expandedStart) * 1_000
        let groupStart = Date()
        let review = DuplicateApplicationReview(snapshot: expanded, volumeEvidence: { _ in .internalWritable }).groups()
        let groupMilliseconds = Date().timeIntervalSince(groupStart) * 1_000
        #expect(!baseline.incomplete && !expanded.incomplete)
        #expect(baseline.applications.count == 80 && expanded.applications.count == 100 && review.groups.count == 20)
        print("P2a synthetic inventory: 80 apps \(String(format: "%.2f", baseMilliseconds)) ms; with 20 approved backup apps and 500 ordinary entries \(String(format: "%.2f", expandedMilliseconds)) ms; 20 duplicate groups \(String(format: "%.2f", groupMilliseconds)) ms")
    }

}
