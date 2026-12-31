import Darwin
import FileSafety
import Foundation

/// The same on-disk application observed under a specifically approved Trash
/// root. The original copy's filesystem identity must survive the move.
package struct SmartDeleteTrashCopy: Equatable, Sendable {
    package let url: URL
    package let identity: ApplicationFileIdentity
    package let stamp: ApplicationDataIdentity
    package let root: URL
    package let rootIdentity: ApplicationDataIdentity
    package let bundleID: String
    package let version: String
    package let build: String

    /// Inspect only the matched application bundle's metadata. An approved
    /// root is pinned separately, and arbitrary symlinks are never followed.
    package static func inspect(url: URL, root: URL, rootIdentity: ApplicationDataIdentity) -> Self? {
        guard rootIdentity.isDirectory, rootIdentity.owner == geteuid(),
              let root = canonicalMetadataURL(root),
              root.pathComponents.contains(where: { [".trash", ".trashes"].contains($0.lowercased()) }),
              let url = canonicalMetadataURL(url), url.pathExtension.lowercased() == "app",
              url.path.hasPrefix(root.path + "/"),
              !url.path.dropFirst(root.path.count + 1).split(separator: "/").dropLast().contains(where: {
                  $0.lowercased().hasSuffix(".app")
              }),
              let currentRoot = ApplicationDataIdentity.read(at: root),
              rootIdentity.matchesDirectoryLocation(currentRoot),
              let stamp = ApplicationDataIdentity.read(at: url), stamp.isDirectory,
              let metadata = ApplicationBundleMetadata(at: url), metadata.identity == stamp.file,
              metadata.metadataComplete, metadata.hasExecutable,
              ApplicationDataIdentity.read(at: url) == stamp,
              let finalRoot = ApplicationDataIdentity.read(at: root),
              rootIdentity.matchesDirectoryLocation(finalRoot) else { return nil }
        return Self(url: url, identity: stamp.file, stamp: stamp, root: root, rootIdentity: rootIdentity,
                    bundleID: metadata.bundleID, version: metadata.version, build: metadata.build)
    }

    package func matches(_ target: InstalledApplication) -> Bool {
        identity == target.identity && bundleID == target.bundleID &&
            version == target.version && build == target.build
    }

    package func sameEvidence(as other: Self) -> Bool {
        url.path == other.url.path && identity == other.identity && stamp == other.stamp &&
            root.path == other.root.path && rootIdentity.matchesDirectoryLocation(other.rootIdentity) &&
            bundleID == other.bundleID && version == other.version && build == other.build
    }

    package func isCurrent() -> Bool {
        Self.inspect(url: url, root: root, rootIdentity: rootIdentity)?.sameEvidence(as: self) == true
    }
}

package struct SmartDeleteProposal: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let target: InstalledApplication
    package let trash: SmartDeleteTrashCopy
    package let observedAt: Date
    package let confirmedAt: Date

    init(id: UUID = UUID(), target: InstalledApplication, trash: SmartDeleteTrashCopy, observedAt: Date, confirmedAt: Date) {
        self.id = id
        self.target = target
        self.trash = trash
        self.observedAt = observedAt
        self.confirmedAt = confirmedAt
    }
}

package struct SmartDeleteState: Equatable, Sendable {
    package let proposals: [SmartDeleteProposal]
    package let newProposalIDs: Set<UUID>
    package let needsFollowup: Bool
    package let hasTentative: Bool

    package init(proposals: [SmartDeleteProposal] = [], newProposalIDs: Set<UUID> = [], needsFollowup: Bool = false,
                 hasTentative: Bool = false) {
        self.proposals = proposals
        self.newProposalIDs = newProposalIDs
        self.needsFollowup = needsFollowup
        self.hasTentative = hasTentative
    }
}

/// An observation-driven state machine. It does not watch files, schedule
/// work, read preferences, or move anything. Unknown/partial observations
/// never advance an absence decision and withdraw visible offers.
package struct SmartDeleteTracker: Sendable {
    private struct Episode: Sendable {
        let target: InstalledApplication
        let trash: SmartDeleteTrashCopy
        let observedAt: Date
    }

    private let settlingInterval: TimeInterval
    private var initialized = false
    private var observationComplete = false
    private var awaitingCompleteEvidence = false
    private var installed: [ApplicationFileIdentity: InstalledApplication] = [:]
    private var pending: [ApplicationFileIdentity: Episode] = [:]
    private var offered: [ApplicationFileIdentity: SmartDeleteProposal] = [:]

    package init(settlingInterval: TimeInterval = 5) {
        self.settlingInterval = max(0, settlingInterval)
    }

    /// The monitor needs only these previously observed exact identities when
    /// examining application metadata in authorized Trash directories.
    package var trackedApplications: [InstalledApplication] {
        var tracked = installed
        for (identity, episode) in pending { tracked[identity] = episode.target }
        for (identity, proposal) in offered { tracked[identity] = proposal.target }
        return tracked.values.sorted { $0.url.path < $1.url.path }
    }

    package var proposals: [SmartDeleteProposal] {
        guard observationComplete else { return [] }
        return offered.values.sorted {
            if $0.confirmedAt != $1.confirmedAt { return $0.confirmedAt > $1.confirmedAt }
            return $0.target.url.path < $1.target.url.path
        }
    }

    package mutating func observe(
        snapshot: InstalledAppsSnapshot, trash: [SmartDeleteTrashCopy], trashComplete: Bool,
        eligibleIdentities: Set<ApplicationFileIdentity>, suppressedIdentities: Set<ApplicationFileIdentity> = [],
        now: Date = Date()
    ) -> SmartDeleteState {
        let present = Set(snapshot.applications.compactMap(\.identity))
        guard !snapshot.incomplete, snapshot.applications.allSatisfy(\.metadataComplete), trashComplete else {
            observationComplete = false
            let trashIDs = Set(trash.map(\.identity))
            awaitingCompleteEvidence = trackedApplications.contains { app in
                guard let identity = app.identity else { return false }
                return trashIDs.contains(identity) && !present.contains(identity)
            }
            // Keep the last complete installed facts, but a partial scan
            // cannot confirm an uninstall or expose an existing proposal.
            return state()
        }
        let interrupted = !observationComplete && initialized
        observationComplete = true
        awaitingCompleteEvidence = false

        // Even an ambiguous duplicate identity means the old copy may have
        // been relocated, so it must not be considered absent.
        let copies = Dictionary(grouping: snapshot.applications.compactMap { app
            -> (ApplicationFileIdentity, InstalledApplication)? in
            guard let identity = app.identity else { return nil }
            return (identity, app)
        }, by: { $0.0 })
        let current = copies.compactMapValues { group -> InstalledApplication? in
            guard group.count == 1, let app = group.first?.1, SmartDeleteEligibility.canTrack(app) else { return nil }
            return app
        }

        // Opting in starts a new baseline. Existing Trash contents cannot
        // create historical events.
        guard initialized else {
            initialized = true
            installed = current
            return state()
        }
        let tracked = trackedApplications
        for identity in present {
            // A restored or relocated exact identity ends its previous event.
            discard(identity)
        }

        let trashByIdentity = Dictionary(grouping: trash, by: \.identity)
        var newIDs = Set<UUID>()
        for target in tracked {
            guard let identity = target.identity, !present.contains(identity) else { continue }
            guard !suppressedIdentities.contains(identity), eligibleIdentities.contains(identity),
                  let matches = trashByIdentity[identity], matches.count == 1,
                  let proof = matches.first, proof.matches(target) else {
                // A disappearance without proof, replacement, related app,
                // managed operation or uncertain eligibility is consumed.
                discard(identity)
                continue
            }
            if let proposal = offered[identity] {
                // A renamed, moved or modified Trash bundle invalidates the
                // proposal instead of producing a second notification.
                if !proposal.trash.sameEvidence(as: proof) { discard(identity) }
                continue
            }
            if let episode = pending[identity] {
                guard episode.trash.sameEvidence(as: proof) else {
                    discard(identity)
                    continue
                }
                if interrupted {
                    // Time across incomplete evidence does not count toward
                    // the two independent complete observations.
                    pending[identity] = Episode(target: target, trash: proof, observedAt: now)
                    continue
                }
                guard now.timeIntervalSince(episode.observedAt) >= settlingInterval else { continue }
                let proposal = SmartDeleteProposal(target: episode.target, trash: proof,
                                                   observedAt: episode.observedAt, confirmedAt: now)
                offered[identity] = proposal
                pending.removeValue(forKey: identity)
                newIDs.insert(proposal.id)
            } else {
                pending[identity] = Episode(target: target, trash: proof, observedAt: now)
            }
        }
        installed = current
        return state(newIDs)
    }

    /// Ignoring an offer consumes this removal event. A later exact restore
    /// and independent removal can be observed as a new event.
    package mutating func ignore(_ id: UUID) -> SmartDeleteState {
        if let identity = offered.first(where: { $0.value.id == id })?.key {
            discard(identity)
            installed.removeValue(forKey: identity)
        }
        return state()
    }

    package mutating func reset() {
        initialized = false
        observationComplete = false
        awaitingCompleteEvidence = false
        installed.removeAll()
        pending.removeAll()
        offered.removeAll()
    }

    private mutating func discard(_ identity: ApplicationFileIdentity) {
        pending.removeValue(forKey: identity)
        offered.removeValue(forKey: identity)
    }

    private func state(_ newIDs: Set<UUID> = []) -> SmartDeleteState {
        let tentative = !pending.isEmpty || awaitingCompleteEvidence
        return SmartDeleteState(proposals: proposals, newProposalIDs: newIDs,
                                needsFollowup: tentative || !offered.isEmpty, hasTentative: tentative)
    }
}

/// Read-only eligibility reused by the background detector and the user's
/// explicit review. Automatic observation does not inspect associated data.
package enum SmartDeleteEligibility {
    package static func canTrack(_ app: InstalledApplication) -> Bool {
        // Managed or self-updating apps may be temporarily moved to Trash by
        // an external updater. Without an independently verified uninstall,
        // that evidence cannot establish a final manual removal.
        let parent = app.url.deletingLastPathComponent()
        let backupDirectories = Set(["backup", "backups", "archive", "archives"])
        return app.source == .manual && app.isUserControlledCopy && app.homebrewLinks.isEmpty &&
            !app.fromStore && !app.hasUpdater && app.hasExecutable && app.metadataComplete &&
            app.identity != nil && !app.bundleID.isEmpty && !app.version.isEmpty && !app.build.isEmpty &&
            (app.location == .applicationRoot || app.location == .approvedDrop) &&
            ApplicationPathProtection.kind(of: parent.path) == nil &&
            !parent.pathComponents.contains { backupDirectories.contains($0.lowercased()) }
    }

    package static func canPropose(
        target: InstalledApplication, trash: SmartDeleteTrashCopy, snapshot: InstalledAppsSnapshot,
        protection: ApplicationCleanerProtection, activeOperation: ApplicationOperationRegistry.Operation? = nil,
        now: Date = Date()
    ) -> Bool {
        guard !snapshot.incomplete, canTrack(target), trash.matches(target), trash.isCurrent(),
              ApplicationPathProtection.repositoryReason(in: target.url.deletingLastPathComponent().path) == nil,
              ApplicationPathProtection.repositoryReason(in: trash.url.deletingLastPathComponent().path) == nil,
              protection.persistentReason(for: target) == nil,
              !ApplicationPathProtection.overlapsUserProtectedDirectory(trash.url.path,
                  protectedDirectories: protection.userProtectedDirectories),
              activeOperation.map({ !operationMayBeRelated($0, target: target) }) ?? true,
              // A receipt/link with this filename is ambiguous replacement
              // evidence, never ownership or permission to remove.
              !snapshot.caskLinks.contains(where: { name, claims in
                  !claims.isEmpty && name.caseInsensitiveCompare(target.url.lastPathComponent) == .orderedSame
              }),
              ApplicationDataProtection.relatedProcessIDs(for: target, in: snapshot).isEmpty,
              !snapshot.runningApplications.contains(where: { fact in
                  [fact.url, fact.executableURL].compactMap { $0 }.contains {
                      ApplicationPathProtection.userProtectionReason(for: $0.path,
                                                                    userProtectedDirectories: [trash.url.path]) != nil
                  }
              }) else { return false }

        // Share the exact-copy, stale/incomplete inventory, removal proof,
        // related app and active operation policy with explicit cleanup.
        guard let assessment = try? ApplicationDataProtection.review(
            target, in: snapshot, intent: .leftovers(.movedToTrash(trash.url)),
            activeApplicationPaths: Set(activeOperation.map { [$0.url] } ?? []),
            activeBundleIDs: Set(activeOperation.map { [$0.bundleID] } ?? []),
            userProtectedDirectories: protection.userProtectedDirectories,
            personalProtectionReason: protection.persistentReason(for: target), now: now
        ) else { return false }
        return assessment.complete && assessment.relatedCopies.isEmpty
    }

    /// Conservative operation-origin evidence must never authorize cleanup.
    package static func operationMayBeRelated(_ operation: ApplicationOperationRegistry.Operation,
                                              target: InstalledApplication) -> Bool {
        if let identity = operation.copyIdentity, identity == target.identity?.token { return true }
        if ApplicationPathProtection.userProtectionReason(for: target.url.path,
                                                           userProtectedDirectories: [operation.url.path]) != nil ||
            ApplicationPathProtection.userProtectionReason(for: operation.url.path,
                                                           userProtectedDirectories: [target.url.path]) != nil { return true }
        guard !operation.bundleID.isEmpty else { return false }
        if operation.bundleID.caseInsensitiveCompare(target.bundleID) == .orderedSame ||
            target.helperBundleIDs.contains(where: { $0.caseInsensitiveCompare(operation.bundleID) == .orderedSame }) {
            return true
        }
        guard let namespace = ApplicationDataDiscovery.vendorNamespace(target.bundleID) else { return false }
        return namespace == ApplicationDataDiscovery.vendorNamespace(operation.bundleID)
    }

    /// Upkima's own exact bundle receipts suppress duplicate SmartDelete
    /// proposals even after the mutation reservation has been released.
    package static func originatedInUpkima(
        target: InstalledApplication, trash: SmartDeleteTrashCopy, record: ApplicationManagementRecord
    ) -> Bool {
        guard let identity = target.identity, identity == trash.identity else { return false }
        let activities = record.history + (record.pending.map { [$0] } ?? [])
        return activities.contains { activity in
            // A later observed installation of this same copy (for example
            // after restore) starts a new episode, not the old receipt's event.
            guard activity.target.identity == identity,
                  activity.finishedAt.map({ $0 >= target.discoveredAt }) ?? true else { return false }
            return activity.items.contains { item in
                guard item.candidate.category == .applicationBundle,
                      [.prepared, .moved, .needsReview].contains(item.status),
                      let receipt = item.receipt, receipt.originalIdentity.file == identity else { return false }
                return receipt.resultingIdentity?.file == identity || receipt.resultingIdentity == nil
            }
        }
    }
}
