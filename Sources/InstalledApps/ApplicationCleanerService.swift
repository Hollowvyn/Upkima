import AppKit
import FileSafety
import Foundation
import HomebrewUpdate

package struct ApplicationCleanerProgress: Sendable {
    package let batchID: UUID
    package let completed: Int
    package let total: Int
    package let current: URL?
}

package struct ApplicationDropRejection: Sendable {
    package let url: URL
    package let reason: String
}

package struct ApplicationDropResolution: Sendable {
    package let accepted: [InstalledApplication]
    package let rejected: [ApplicationDropRejection]
    package let snapshot: InstalledAppsSnapshot?
}

/// The review deliberately covers one exact component package only. Its
/// host, preferences, support data and other components are never selected.
package struct ComponentCleanupReview: Equatable, Sendable {
    package let target: InstalledComponent
    package let candidate: ApplicationDataCandidate
    package let approvedRoots: [URL]
    package let userProtectedDirectories: [String]

    package var canRemove: Bool { candidate.canSelect }
    package var warnings: [String] { [candidate.protectionReason, candidate.warning].compactMap { $0 } }
}

/// A Homebrew plan is retained from its own review. Viewing a Cleaner row is
/// not approval of this irreversible package-manager action.
package struct ApplicationCleanerManagedReview: Sendable {
    fileprivate let application: InstalledApplication
    fileprivate let target: CaskRemovalTarget
    fileprivate let reviewed: CaskRemovalReview
    package var summary: String { reviewed.summary }
}

package enum ApplicationCleanerError: LocalizedError {
    case busy
    case invalidSelection
    case bundleRequired
    case managedConfirmationRequired
    case manualRemovalRequired
    case operationFailed(String)
    case smartDeleteUnavailable(String)
    case duplicateReviewRequired
    case duplicateChanged
    case quitProtected(String)
    case didNotQuit
    case recoveryRequired(String)

    package var errorDescription: String? {
        switch self {
        case .busy: "Another application operation is in progress. Try again when it finishes."
        case .invalidSelection: "Choose only the permitted items from this review."
        case .bundleRequired: "Confirm removal of the exact application bundle before removing its data."
        case .managedConfirmationRequired: "Review and separately confirm the verified Homebrew removal."
        case .manualRemovalRequired: "Use the application's verified removal instructions before reviewing leftover data."
        case .operationFailed(let reason): reason
        case .smartDeleteUnavailable(let reason): reason
        case .duplicateReviewRequired: "Choose the exact duplicate to remove and a verified installation to retain in Duplicates."
        case .duplicateChanged: "The duplicate group, retained application or discovery approval changed. Review both copies again."
        case .quitProtected(let reason): reason
        case .didNotQuit: "The application or its helper stayed open. Save your work and close it before reviewing again."
        case .recoveryRequired(let reason): "The operation needs review before another removal. \(reason)"
        }
    }
}

/// Session-owned, explicit app cleanup coordinator. The inventory and
/// reservation are shared with Updates, while the journal owns crash-safe
/// effects and the protection policy owns the permission for each exact item.
package actor ApplicationCleanerService {
    package typealias ReadProtection = @Sendable () async throws -> ApplicationCleanerProtection
    package typealias QuitApplication = @Sendable (InstalledApplication) async -> Bool
    package typealias InspectOpenFiles = @Sendable (Set<Int32>, [URL]) async throws -> ApplicationOpenFileEvidence
    package typealias Progress = @Sendable (ApplicationCleanerProgress) async -> Void

    private let inventory: InstalledAppsService
    private let registry: ApplicationOperationRegistry
    private let journal: ApplicationCleanupJournal
    private let trash: ApplicationTrashMutation
    private let readProtection: ReadProtection
    private let quitApplication: QuitApplication
    private let inspectOpenFiles: InspectOpenFiles
    private let allowManagedRemoval: Bool

    package init(inventory: InstalledAppsService, registry: ApplicationOperationRegistry,
                 journal: ApplicationCleanupJournal, readProtection: @escaping ReadProtection,
                 trash: ApplicationTrashMutation = ApplicationTrashMutation(),
                 quitApplication: QuitApplication? = nil,
                 inspectOpenFiles: InspectOpenFiles? = nil,
                 allowManagedRemoval: Bool = true) {
        self.inventory = inventory
        self.registry = registry
        self.journal = journal
        self.trash = trash
        self.readProtection = readProtection
        self.quitApplication = quitApplication ?? { await ApplicationCleanerService.normalQuit($0) }
        self.inspectOpenFiles = inspectOpenFiles ?? {
            try await ApplicationOpenFileInspector.inspect(processIDs: $0, authorizedRoots: $1)
        }
        self.allowManagedRemoval = allowManagedRemoval
    }

    package func refresh() async throws -> InstalledAppsSnapshot { try await inventory.refresh() }

    package func cachedInventory() async -> InstalledAppsSnapshot? { await inventory.cachedSnapshot() }

    /// Cancellation stops only the unstarted mutations. Refresh the shared
    /// inventory after releasing the reservation, even when the UI task opted
    /// to stop between items.
    private func refreshAfterMutation() async {
        let inventory = self.inventory
        _ = try? await Task { try await inventory.freshSnapshot() }.value
    }

    package func record() async throws -> ApplicationManagementRecord { try await journal.record() }

    package func history() async throws -> [ApplicationCleanupActivity] {
        let record = try await journal.record()
        return (record.pending.map { [$0] } ?? []) + record.history
    }

    /// Approve only the explicitly dropped exact bundles, never their
    /// containing directories. All distinct accepted drops share one scan.
    package func resolveDroppedApplications(_ urls: [URL]) async throws -> ApplicationDropResolution {
        var requested: [(URL, ApplicationFileIdentity)] = []
        var seen = Set<ApplicationFileIdentity>()
        var rejected: [ApplicationDropRejection] = []
        for url in urls {
            guard url.pathExtension.lowercased() == "app", let stamp = ApplicationDataIdentity.read(at: url),
                  stamp.isDirectory else {
                rejected.append(.init(url: url, reason: "Drop an exact application bundle without symbolic links."))
                continue
            }
            if seen.insert(stamp.file).inserted { requested.append((url, stamp.file)) }
        }
        guard !requested.isEmpty else { return ApplicationDropResolution(accepted: [], rejected: rejected, snapshot: nil) }
        let approval = await inventory.approveDroppedApplications(requested.map(\.0))
        let snapshot = try await inventory.refresh()
        var accepted: [InstalledApplication] = []
        for (url, identity) in requested {
            guard approval.accepted.contains(where: { Self.samePath($0, url) }),
                  let copy = snapshot.applications.first(where: { Self.samePath($0.url, url) && $0.identity == identity }) else {
                rejected.append(.init(url: url, reason: "The exact copy could not be verified in this inventory. It may be redirected, embedded, or changed."))
                continue
            }
            accepted.append(copy)
        }
        return ApplicationDropResolution(accepted: accepted, rejected: rejected, snapshot: snapshot)
    }

    package func resolveDroppedApplication(_ url: URL) async throws -> InstalledApplication {
        let result = try await resolveDroppedApplications([url])
        guard let app = result.accepted.first else {
            throw ApplicationDataProtectionError.protected(result.rejected.first?.reason ?? "The application could not be verified.")
        }
        return app
    }

    package func refreshComponents() async throws -> InstalledComponentsSnapshot {
        let roots = try await journal.record().preferences.approvedComponentRoots ?? []
        return try await inventory.refreshComponents(approvedRoots: roots)
    }

    package func reviewComponent(_ component: InstalledComponent) async throws -> ComponentCleanupReview {
        try await makeComponentReview(component, ticket: nil)
    }

    @discardableResult
    package func executeComponent(_ review: ComponentCleanupReview,
                                  progress: @escaping Progress = { _ in }) async throws -> ApplicationCleanupActivity {
        guard review.canRemove, review.target.ownershipChecked, review.candidate.category == .componentBundle else {
            throw ApplicationDataProtectionError.protected(review.candidate.protectionReason ?? "This component cannot be removed.")
        }
        guard let ticket = await registry.reserve(kind: .removal, url: review.target.url, bundleID: review.target.bundleID,
                                                  copyIdentity: review.target.identity?.file.token) else {
            throw ApplicationCleanerError.busy
        }
        do {
            guard try await journal.record().hasPendingOperation == false else {
                throw ApplicationCleanerError.recoveryRequired("Inspect the interrupted operation in Activity first.")
            }
            let directories = try await validateComponent(review, ticket: ticket)
            try Task.checkCancellation()
            let batch = try await journal.beginComponent(target: review.target, candidate: review.candidate)
            await progress(ApplicationCleanerProgress(batchID: batch, completed: 0, total: 1, current: review.candidate.url))
            var stopped: String?
            do {
                _ = try await journal.move(candidate: review.candidate, batchID: batch, mutation: trash,
                                           userProtectedDirectories: directories, validate: {
                    _ = try await self.validateComponent(review, ticket: ticket)
                })
            } catch {
                let reason = error is CancellationError ? "Cancelled before moving the component." : error.localizedDescription
                try await recordSafeFailure(review.candidate, batchID: batch, reason: reason)
                stopped = reason
            }
            let result = try await journal.finish(batchID: batch, reason: stopped)
            await progress(ApplicationCleanerProgress(batchID: batch, completed: 1, total: 1, current: nil))
            await registry.release(ticket)
            await refreshAfterMutation()
            return result
        } catch {
            await registry.release(ticket)
            await refreshAfterMutation()
            throw error
        }
    }

    private func makeComponentReview(_ listed: InstalledComponent, ticket: UUID?) async throws -> ComponentCleanupReview {
        let approved = try await journal.record().preferences.approvedComponentRoots ?? []
        let current: InstalledComponent
        var openPaths = Set<URL>()
        if listed.canReviewRemoval {
            // Only this explicit review inspects running processes for open
            // paths within this selected component. A missing match grants
            // no ownership by itself. The exact bundle/receipt is re-read
            // after the potentially slow inspection.
            let running = await inventory.currentRunningApplications()
            let opened = try await inspectOpenFiles(Set(running.map(\.processID)), [listed.url])
            openPaths = opened.paths
            guard let exact = try await inventory.revalidateComponent(listed, approvedRoots: approved),
                  listed.matchesExactCopy(exact) else { throw ApplicationDataProtectionError.reviewChanged }
            current = exact
        } else {
            // Embedded, managed and unsupported formats can be inspected for
            // guidance, but have no independently executable Trash action.
            let snapshot = try await inventory.refreshComponents(approvedRoots: approved)
            guard let exact = snapshot.components.first(where: { listed.matchesExactCopy($0) }) else {
                throw ApplicationDataProtectionError.reviewChanged
            }
            current = exact
        }
        let settings = try await readProtection()
        let latestApprovals = try await journal.record().preferences.approvedComponentRoots ?? []
        guard Set(latestApprovals) == Set(approved) else { throw ApplicationDataProtectionError.reviewChanged }
        let running = await inventory.currentRunningApplications()
        let runningFacts = InstalledAppsSnapshot(applications: [], runningApplications: running)
        let active = await registry.active()
        let reason: String?
        if let protection = settings.personalReason(bundleID: current.bundleID, url: current.url) {
            reason = protection
        } else if let unavailable = current.protectionReason {
            reason = unavailable
        } else if current.location != .userStandalone || current.host != nil ||
                    !Self.supportedStandaloneComponent(current.format) || !current.canReviewRemoval ||
                    !current.ownershipChecked || current.managedClaim || current.identity?.isDirectory != true ||
                    current.metadataFingerprint == nil {
            reason = "This component is embedded, managed, or its standalone ownership cannot be verified. Review it in its host or installer."
        } else if let active, active.id != ticket {
            reason = "Another application operation is in progress. Review this component again when it finishes."
        } else if !current.relatedProcessIDs(in: runningFacts).isEmpty || !openPaths.isEmpty {
            reason = "A host or process may be using this component. Close it safely and review again."
        } else if ApplicationDataIdentity.read(at: current.url) != current.identity {
            reason = "The reviewed component identity changed. Scan again."
        } else {
            reason = nil
        }
        var evidence: Set<ApplicationDataEvidence> = [.exactComponentCopy]
        if current.ownershipChecked && !current.managedClaim && current.location == .userStandalone {
            evidence.insert(.standaloneOwnershipVerified)
        }
        let candidate = ApplicationDataCandidate(url: current.url, category: .componentBundle, size: nil,
            evidence: evidence, relatedCopyPaths: current.host.map { [$0.url] } ?? [],
            availability: reason == nil ? .trash : .protected, protectionReason: reason,
            recommendedSelection: reason == nil, reversible: reason == nil,
            warning: reason == nil ? "Only this exact standalone component package will move to Trash." : nil,
            identity: current.identity, directoryFingerprint: nil)
        return ComponentCleanupReview(target: current, candidate: candidate, approvedRoots: approved,
                                      userProtectedDirectories: settings.userProtectedDirectories)
    }

    private func validateComponent(_ review: ComponentCleanupReview, ticket: UUID) async throws -> [String] {
        let current = try await makeComponentReview(review.target, ticket: ticket)
        guard current.canRemove else {
            throw ApplicationDataProtectionError.protected(current.candidate.protectionReason ?? "This component is no longer eligible for removal.")
        }
        guard review.target.matchesReviewedCopy(current.target), current.candidate.identity == review.candidate.identity,
              current.candidate.evidence == review.candidate.evidence,
              Set(current.approvedRoots) == Set(review.approvedRoots),
              Set(current.userProtectedDirectories) == Set(review.userProtectedDirectories) else {
            throw ApplicationDataProtectionError.reviewChanged
        }
        try Task.checkCancellation()
        return current.userProtectedDirectories
    }

    private nonisolated static func supportedStandaloneComponent(_ format: InstalledComponentFormat) -> Bool {
        format == .legacyWidget || format == .preferencePane
    }

    package func duplicateGroups() async throws -> DuplicateReviewSnapshot {
        _ = try await applyCurrentDuplicateApprovals()
        return try await inventory.duplicateGroups()
    }

    /// Bind a duplicate review to both the explicit removal target and the
    /// chosen viable retained installation. No application-data discovery or
    /// default selection belongs to this bundle-only action.
    package func reviewDuplicate(groupID: String, targetID: String, retainedID: String) async throws -> ApplicationDataReview {
        let approvals = try await applyCurrentDuplicateApprovals()
        guard let proof = try await inventory.reviewDuplicateRemoval(groupID: groupID, targetID: targetID, retainedID: retainedID) else {
            throw ApplicationCleanerError.duplicateReviewRequired
        }
        let evidence = try await evidence(for: proof.target, library: nil)
        guard await inventory.revalidateDuplicate(proof, in: evidence.snapshot) != nil,
              try await currentDuplicateApprovals() == approvals else { throw ApplicationCleanerError.duplicateChanged }
        return try makeReview(proof.target, intent: .duplicate, library: nil, evidence: evidence,
                              duplicateProof: proof, duplicateDiscoveryApprovals: approvals)
    }

    private func currentDuplicateApprovals() async throws -> [ApplicationDiscoveryRootApproval] {
        try await journal.record().preferences.additionalDiscoveryApprovals ?? []
    }

    @discardableResult
    private func applyCurrentDuplicateApprovals() async throws -> [ApplicationDiscoveryRootApproval] {
        let preferences = try await journal.record().preferences
        let approvals = preferences.additionalDiscoveryApprovals ?? []
        let legacy = preferences.additionalDiscoveryRoots.filter { url in
            !approvals.contains(where: { Self.samePath($0.url, url) })
        }
        await inventory.applyDiscoveryApprovals(approvals, unapprovedHints: legacy)
        return approvals
    }

    private func prepareDuplicateIfNeeded(_ review: ApplicationDataReview) async throws {
        guard review.intent == .duplicate else { return }
        guard let approvals = review.duplicateDiscoveryApprovals, review.duplicateProof != nil,
              try await applyCurrentDuplicateApprovals() == approvals else { throw ApplicationCleanerError.duplicateChanged }
    }

    private func validateDuplicateIfNeeded(_ review: ApplicationDataReview, evidence: Evidence) async throws {
        guard review.intent == .duplicate else { return }
        guard let proof = review.duplicateProof, let approvals = review.duplicateDiscoveryApprovals,
              review.authorizedLibrary == nil, review.target.matchesReviewedCopy(proof.target),
              try await currentDuplicateApprovals() == approvals,
              await inventory.revalidateDuplicate(proof, in: evidence.snapshot) != nil else {
            throw ApplicationCleanerError.duplicateChanged
        }
        try Task.checkCancellation()
    }

    package func review(_ app: InstalledApplication, authorizedLibrary: URL? = nil,
                        intent: ApplicationDataIntent = .uninstall) async throws -> ApplicationDataReview {
        if case .leftovers = intent {
            throw ApplicationCleanerError.smartDeleteUnavailable("Review leftovers from a verified SmartDelete proposal.")
        }
        if intent == .duplicate { throw ApplicationCleanerError.duplicateReviewRequired }
        let library = try await verifiedLibrary(authorizedLibrary)
        let evidence = try await evidence(for: app, library: library)
        return try makeReview(app, intent: intent, library: library, evidence: evidence)
    }

    /// A notification or detected event is only an offer to review. Start
    /// with fresh exact-copy evidence, current Trash authorization and a
    /// separately approved Library before selecting any related data.
    package func reviewSmartDelete(_ proposal: SmartDeleteProposal,
                                   authorizedLibrary: URL? = nil) async throws -> ApplicationDataReview {
        let library = try await verifiedLibrary(authorizedLibrary)
        let evidence = try await evidence(for: proposal.target, library: library)
        try await validateSmartDelete(proposal, evidence: evidence)
        return try makeReview(proposal.target, intent: .leftovers(.smartDelete(proposal)), library: library, evidence: evidence)
    }

    /// Invoked only by an explicit Quit & Review action, when the user has
    /// disabled the running-app protection setting. Never force terminate.
    /// Quitting does not confirm removal or retain a prior data selection.
    package func quitAndReview(_ review: ApplicationDataReview) async throws -> ApplicationDataReview {
        guard review.intent == .uninstall || review.intent == .duplicate else { throw ApplicationCleanerError.invalidSelection }
        guard let ticket = await registry.reserve(kind: .removal, url: review.target.url, bundleID: review.target.bundleID,
                                                  copyIdentity: review.target.identity?.token) else {
            throw ApplicationCleanerError.busy
        }
        do {
            guard try await journal.record().hasPendingOperation == false else {
                throw ApplicationCleanerError.recoveryRequired("Inspect the interrupted operation in Activity first.")
            }
            try await prepareDuplicateIfNeeded(review)
            let before = try await evidence(for: review.target, library: review.authorizedLibrary, ticket: ticket)
            try await validateDuplicateIfNeeded(review, evidence: before)
            guard !before.protection.protectRunningApplications else {
                throw ApplicationCleanerError.quitProtected("Running applications are protected by your settings.")
            }
            if let reason = before.protection.persistentReason(for: review.target) {
                throw ApplicationCleanerError.quitProtected(reason)
            }
            guard !before.snapshot.incomplete,
                  let copy = before.snapshot.applications.first(where: { review.target.matchesReviewedCopy($0) }),
                  ApplicationDataIdentity.read(at: copy.url)?.file == copy.identity else {
                throw ApplicationDataProtectionError.reviewChanged
            }
            let latestProtection = try await readProtection()
            guard !latestProtection.protectRunningApplications, latestProtection.persistentReason(for: copy) == nil else {
                throw ApplicationCleanerError.quitProtected("The current application protection prevents quitting this copy.")
            }
            try Task.checkCancellation()
            let running = before.snapshot.runningApplications.contains { Self.process($0, belongsTo: copy) } || copy.running
            if running, !(await quitApplication(copy)) { throw ApplicationCleanerError.didNotQuit }
            try await prepareDuplicateIfNeeded(review)
            let after = try await evidence(for: copy, library: review.authorizedLibrary, ticket: ticket)
            try await validateDuplicateIfNeeded(review, evidence: after)
            guard !after.snapshot.incomplete, let fresh = after.snapshot.applications.first(where: {
                $0.url.path == copy.url.path && $0.identity == copy.identity && $0.bundleID == copy.bundleID &&
                    $0.version == copy.version && $0.build == copy.build && $0.source == copy.source
            }) else { throw ApplicationDataProtectionError.reviewChanged }
            guard !fresh.running, !after.snapshot.runningApplications.contains(where: { Self.process($0, belongsTo: fresh) }) else {
                throw ApplicationCleanerError.didNotQuit
            }
            let result = try makeReview(fresh, intent: review.intent, library: review.authorizedLibrary, evidence: after,
                                        duplicateProof: review.duplicateProof, duplicateDiscoveryApprovals: review.duplicateDiscoveryApprovals)
            await registry.release(ticket)
            return result
        } catch {
            await registry.release(ticket)
            throw error
        }
    }

    package func reviewManagedRemoval(_ review: ApplicationDataReview) async throws -> ApplicationCleanerManagedReview {
        guard allowManagedRemoval else { throw ApplicationCleanerError.manualRemovalRequired }
        let evidence = try await evidence(for: review.target, library: review.authorizedLibrary)
        _ = try validateManaged(review, evidence: evidence)
        let app = review.target
        guard app.source == .homebrew, app.homebrewLinks.count == 1, let link = app.homebrewLinks.first,
              link.verified, link.hasReceipt, link.path == app.url.path else {
            throw ApplicationCleanerError.manualRemovalRequired
        }
        let target = CaskRemovalTarget(brew: link.brew, token: link.token, app: app.url, installed: link.installed,
                                       bundleID: app.bundleID, current: app.version, build: app.build)
        let managed = try await target.review()
        return ApplicationCleanerManagedReview(application: app, target: target, reviewed: managed)
    }

    /// Commit only this review's explicit selection and, for Homebrew, the
    /// separately presented removal plan. Effects occur one at a time.
    @discardableResult
    package func execute(_ review: ApplicationDataReview, selectedIDs: Set<String>,
                         managedRemoval: ApplicationCleanerManagedReview? = nil,
                         progress: @escaping Progress = { _ in }) async throws -> ApplicationCleanupActivity {
        let (kind, ordered) = try executionPlan(review, selection: selectedIDs, managed: managedRemoval)
        guard let ticket = await registry.reserve(kind: .removal, url: review.target.url, bundleID: review.target.bundleID,
                                                  copyIdentity: review.target.identity?.token) else {
            throw ApplicationCleanerError.busy
        }
        do {
            let result = try await executeReserved(review, selectedIDs: selectedIDs, kind: kind, ordered: ordered,
                                                   managed: managedRemoval, ticket: ticket, progress: progress)
            await registry.release(ticket)
            await refreshAfterMutation()
            return result
        } catch {
            await registry.release(ticket)
            await refreshAfterMutation()
            throw error
        }
    }

    package func recover() async throws -> ApplicationCleanupActivity? {
        guard let pending = try await journal.record().pending else { return nil }
        guard let ticket = await registry.reserve(kind: .recovery, url: pending.target.url, bundleID: pending.target.bundleID,
                                                  copyIdentity: pending.target.identity?.token) else {
            throw ApplicationCleanerError.busy
        }
        do {
            let recovered = try await journal.reconcile(mutation: trash)
            await registry.release(ticket)
            await refreshAfterMutation()
            return recovered
        } catch {
            await registry.release(ticket)
            throw error
        }
    }

    /// Close an exact interrupted operation only after the user explicitly
    /// acknowledges uncertainty. This changes Activity records, never files.
    @discardableResult
    package func archiveUnresolved(activityID: UUID) async throws -> ApplicationCleanupActivity {
        guard let pending = try await journal.record().pending, pending.id == activityID,
              pending.status == .needsReview else {
            throw ApplicationCleanerError.invalidSelection
        }
        guard let ticket = await registry.reserve(kind: .recovery, url: pending.target.url, bundleID: pending.target.bundleID,
                                                  copyIdentity: pending.target.identity?.token) else {
            throw ApplicationCleanerError.busy
        }
        do {
            let archived = try await journal.archiveUnresolved(activityID: activityID)
            await registry.release(ticket)
            return archived
        } catch {
            await registry.release(ticket)
            throw error
        }
    }

    @discardableResult
    package func undo(activityID: UUID, candidateID: String) async throws -> ApplicationCleanupActivity {
        let record = try await journal.record()
        guard !record.hasPendingOperation,
              let activity = record.history.first(where: { $0.id == activityID }),
              let item = activity.items.first(where: { $0.candidate.id == candidateID }), item.canRestore else {
            throw ApplicationCleanerError.invalidSelection
        }
        guard let ticket = await registry.reserve(kind: .recovery, url: activity.target.url, bundleID: activity.target.bundleID,
                                                  copyIdentity: activity.target.identity?.token) else {
            throw ApplicationCleanerError.busy
        }
        do {
            let directories = try await validateRestore(activity.target, item: item)
            let result = try await journal.restore(activityID: activityID, candidateID: candidateID, mutation: trash,
                                                   userProtectedDirectories: directories, validate: {
                _ = try await self.validateRestore(activity.target, item: item)
            })
            await registry.release(ticket)
            await refreshAfterMutation()
            return result
        } catch {
            await registry.release(ticket)
            await refreshAfterMutation()
            throw error
        }
    }

    private func executionPlan(_ review: ApplicationDataReview, selection: Set<String>,
                               managed: ApplicationCleanerManagedReview?) throws -> (ApplicationCleanupKind, [ApplicationDataCandidate]) {
        let selected = review.candidates.filter { selection.contains($0.id) }
        guard selected.count == selection.count, selected.allSatisfy(\.canSelect) else {
            throw ApplicationCleanerError.invalidSelection
        }
        switch review.intent {
        case .leftovers(let proof):
            guard case .smartDelete(let proposal) = proof, review.target.matchesReviewedCopy(proposal.target),
                  managed == nil, !selected.isEmpty, selected.allSatisfy({ $0.category != .applicationBundle }) else {
                throw ApplicationCleanerError.invalidSelection
            }
            return (.leftovers, selected)
        case .uninstall, .duplicate:
            guard let bundle = review.candidates.first(where: { $0.category == .applicationBundle }) else {
                throw ApplicationCleanerError.bundleRequired
            }
            if review.intent == .duplicate {
                guard let proof = review.duplicateProof, review.duplicateDiscoveryApprovals != nil,
                      review.authorizedLibrary == nil, review.target.matchesReviewedCopy(proof.target),
                      managed == nil, bundle.availability == .trash, selected.count == 1,
                      selected.first?.category == .applicationBundle else { throw ApplicationCleanerError.duplicateReviewRequired }
            }
            switch bundle.availability {
            case .trash:
                guard managed == nil, selection.contains(bundle.id) else { throw ApplicationCleanerError.bundleRequired }
            case .managedRemoval:
                guard allowManagedRemoval, review.intent == .uninstall, let managed,
                      managed.application.matchesReviewedCopy(review.target) else {
                    throw ApplicationCleanerError.managedConfirmationRequired
                }
            case .reviewOnly, .protected:
                throw ApplicationDataProtectionError.protected(bundle.protectionReason ?? "This application is protected from removal.")
            }
            return (review.intent == .duplicate ? .duplicate : .uninstall,
                    [bundle] + selected.filter { $0.category != .applicationBundle })
        }
    }

    private func executeReserved(_ review: ApplicationDataReview, selectedIDs: Set<String>, kind: ApplicationCleanupKind,
                                 ordered: [ApplicationDataCandidate], managed: ApplicationCleanerManagedReview?,
                                 ticket: UUID, progress: @escaping Progress) async throws -> ApplicationCleanupActivity {
        try Task.checkCancellation()
        guard try await journal.record().hasPendingOperation == false else {
            throw ApplicationCleanerError.recoveryRequired("Inspect the interrupted operation in Activity first.")
        }
        try await prepareDuplicateIfNeeded(review)
        let before = try await evidence(for: review.target, library: review.authorizedLibrary, ticket: ticket)
        try await validateDuplicateIfNeeded(review, evidence: before)
        try await validateSmartDeleteIfNeeded(review, evidence: before)
        try ApplicationDataProtection.validateSelection(selectedIDs, from: review, in: before.snapshot,
            activeApplicationPaths: before.activePaths, activeBundleIDs: before.activeIDs, openPaths: before.openPaths,
            userProtectedDirectories: before.protection.userProtectedDirectories, personalProtectionReason: before.reason)
        if managed != nil { _ = try validateManaged(review, evidence: before) }
        try Task.checkCancellation()
        let batchID: UUID
        if let proof = review.duplicateProof, kind == .duplicate {
            guard ordered.count == 1, let bundle = ordered.first else { throw ApplicationCleanerError.invalidSelection }
            batchID = try await journal.beginDuplicate(proof: proof, candidate: bundle)
        } else {
            batchID = try await journal.begin(target: review.target, kind: kind, candidates: ordered)
        }
        let smartDeleteRoot: URL?
        if case .leftovers(.smartDelete(let proposal)) = review.intent { smartDeleteRoot = proposal.trash.root }
        else { smartDeleteRoot = nil }
        var removalProof: ApplicationRemovalEvidence?
        var stopped: String?
        var completed = 0
        for candidate in ordered {
            if Task.isCancelled {
                stopped = "Cancelled before the next item. Completed moves remain in Activity."
                break
            }
            await progress(ApplicationCleanerProgress(batchID: batchID, completed: completed, total: ordered.count, current: candidate.url))
            do {
                if candidate.availability == .managedRemoval {
                    guard let managed else { throw ApplicationCleanerError.managedConfirmationRequired }
                    removalProof = try await removeManaged(managed, candidate: candidate, review: review, batchID: batchID, ticket: ticket)
                } else {
                    if review.intent == .uninstall, candidate.category != .applicationBundle, removalProof == nil {
                        throw ApplicationCleanerError.bundleRequired
                    }
                    let proof = removalProof
                    let directories = try await validate(candidate, review: review, removal: proof, ticket: ticket)
                    let receipt = try await journal.move(candidate: candidate, batchID: batchID, mutation: trash,
                                                         userProtectedDirectories: directories,
                                                         smartDeleteTrashRoot: smartDeleteRoot,
                                                         duplicateDiscoveryApprovals: review.duplicateDiscoveryApprovals, validate: {
                        _ = try await self.validate(candidate, review: review, removal: proof, ticket: ticket)
                    })
                    if candidate.category == .applicationBundle {
                        guard receipt.resultingIdentity?.file == review.target.identity else {
                            throw ApplicationCleanerError.recoveryRequired("The moved application copy could not be verified.")
                        }
                        removalProof = .movedToTrash(receipt.trashURL)
                    }
                }
                completed += 1
            } catch {
                let message = error is CancellationError ? "Cancelled before the next item." : error.localizedDescription
                try await recordSafeFailure(candidate, batchID: batchID, reason: message)
                stopped = candidate.category == .applicationBundle
                    ? "Application removal did not complete. No associated data was removed. \(message)"
                    : "Stopped before another associated item. \(message)"
                break
            }
        }
        let result = try await journal.finish(batchID: batchID, reason: stopped)
        await progress(ApplicationCleanerProgress(batchID: batchID, completed: ordered.count, total: ordered.count, current: nil))
        return result
    }

    /// Never turn a failed journal write or uncertain mutation into a report
    /// that nothing happened. Preserve the prepared record for reconciliation.
    private func recordSafeFailure(_ candidate: ApplicationDataCandidate, batchID: UUID, reason: String) async throws {
        let record = try await journal.record()
        guard let pending = record.pending, pending.id == batchID,
              let item = pending.items.first(where: { $0.candidate.id == candidate.id }) else {
            throw ApplicationCleanerError.recoveryRequired(reason)
        }
        switch item.status {
        case .selected: try await journal.fail(candidateID: candidate.id, batchID: batchID, reason: reason)
        case .prepared, .needsReview, .moved, .removed: throw ApplicationCleanerError.recoveryRequired(reason)
        default: break
        }
    }

    private func removeManaged(_ managed: ApplicationCleanerManagedReview, candidate: ApplicationDataCandidate,
                               review: ApplicationDataReview, batchID: UUID, ticket: UUID) async throws -> ApplicationRemovalEvidence {
        let before = try await evidence(for: review.target, library: review.authorizedLibrary, ticket: ticket)
        _ = try validateManaged(review, evidence: before)
        try Task.checkCancellation()
        try await journal.beginManaged(candidate: candidate, batchID: batchID)
        let result: CaskRemovalResult
        do {
            result = try await managed.target.uninstall(managed.reviewed, validateCopy: {
                let current = try await self.evidence(for: review.target, library: review.authorizedLibrary, ticket: ticket)
                _ = try self.validateManaged(review, evidence: current)
                return !Task.isCancelled
            })
        } catch {
            // The package adapter only throws before the effect was attempted.
            try await journal.failManagedBeforeEffect(candidateID: candidate.id, batchID: batchID, reason: error.localizedDescription)
            throw error
        }
        if result.verified {
            try await journal.completeManaged(candidateID: candidate.id, batchID: batchID)
            return .verifiedManagedRemoval
        }
        if result.bundle == .present, result.installationRecord == .present {
            let unchanged: Bool
            do {
                let current = try await evidence(for: review.target, library: review.authorizedLibrary, ticket: ticket)
                _ = try validateManaged(review, evidence: current)
                unchanged = true
            } catch { unchanged = false }
            if unchanged {
                try await journal.completeManagedFailure(candidateID: candidate.id, batchID: batchID, reason: result.message)
                throw ApplicationCleanerError.operationFailed(result.message)
            }
        }
        try await journal.markManagedNeedsReview(candidateID: candidate.id, batchID: batchID, reason: result.message)
        throw ApplicationCleanerError.recoveryRequired(result.message)
    }

    private func validate(_ candidate: ApplicationDataCandidate, review: ApplicationDataReview,
                          removal: ApplicationRemovalEvidence?, ticket: UUID) async throws -> [String] {
        try await prepareDuplicateIfNeeded(review)
        let evidence = try await evidence(for: review.target, library: review.authorizedLibrary, ticket: ticket)
        try await validateDuplicateIfNeeded(review, evidence: evidence)
        try await validateSmartDeleteIfNeeded(review, evidence: evidence)
        _ = try ApplicationDataProtection.revalidate(candidate, from: review, in: evidence.snapshot, afterRemoval: removal,
            activeApplicationPaths: evidence.activePaths, activeBundleIDs: evidence.activeIDs, openPaths: evidence.openPaths,
            userProtectedDirectories: evidence.protection.userProtectedDirectories, personalProtectionReason: evidence.reason)
        try Task.checkCancellation()
        return evidence.protection.userProtectedDirectories
    }

    private nonisolated func validateManaged(_ review: ApplicationDataReview, evidence: Evidence) throws -> ApplicationDataCandidate {
        try ApplicationDataProtection.revalidateManagedRemoval(from: review, in: evidence.snapshot,
            activeApplicationPaths: evidence.activePaths, activeBundleIDs: evidence.activeIDs, openPaths: evidence.openPaths,
            userProtectedDirectories: evidence.protection.userProtectedDirectories, personalProtectionReason: evidence.reason)
    }

    private struct Evidence: Sendable {
        let snapshot: InstalledAppsSnapshot
        let protection: ApplicationCleanerProtection
        let activePaths: Set<URL>
        let activeIDs: Set<String>
        let activeOperation: ApplicationOperationRegistry.Operation?
        let ownedTicket: UUID?
        let openPaths: Set<URL>
        let reason: String?
    }

    private func verifiedLibrary(_ selected: URL?) async throws -> URL? {
        guard let selected else { return nil }
        guard let configured = await inventory.authorizedSupportLibrary(selected) else {
            throw ApplicationDataProtectionError.protected("Choose the configured home Library. Other homes, backups and redirected Library paths require manual review.")
        }
        return configured
    }

    private func evidence(for app: InstalledApplication, library: URL?, ticket: UUID? = nil) async throws -> Evidence {
        let library = try await verifiedLibrary(library)
        let snapshot = try await inventory.freshSnapshot()
        let related = ApplicationDataProtection.relatedProcessIDs(for: app, in: snapshot)
        let roots = [app.url] + (library.map { [$0] } ?? [])
        let openPaths = try await inspectOpenFiles(related, roots).paths
        // The active process set and persisted settings can change during the
        // targeted inspection. Read them again immediately before assessment.
        let running = await inventory.currentRunningApplications()
        let current = InstalledAppsSnapshot(applications: snapshot.applications, runningApplications: running,
            incomplete: snapshot.incomplete, discoveredAt: snapshot.discoveredAt, unreadableRoots: snapshot.unreadableRoots,
            caskLinks: snapshot.caskLinks)
        let settings = try await readProtection()
        let active = await registry.active()
        let other = active?.id != ticket ? active : nil
        let exact = current.applications.first(where: { app.matchesReviewedCopy($0) })
        let reason = settings.persistentReason(for: app) ?? exact.flatMap { settings.protectionReason(for: $0) }
        return Evidence(snapshot: current, protection: settings, activePaths: Set(other.map { [$0.url] } ?? []),
                        activeIDs: Set(other.map { [$0.bundleID] } ?? []), activeOperation: other,
                        ownedTicket: ticket, openPaths: openPaths, reason: reason)
    }

    private func validateSmartDeleteIfNeeded(_ review: ApplicationDataReview, evidence: Evidence) async throws {
        guard case .leftovers(let proof) = review.intent else { return }
        guard case .smartDelete(let proposal) = proof, review.target.matchesReviewedCopy(proposal.target) else {
            throw ApplicationCleanerError.smartDeleteUnavailable("Review leftovers from a verified SmartDelete proposal.")
        }
        try await validateSmartDelete(proposal, evidence: evidence)
    }

    private func validateSmartDelete(_ proposal: SmartDeleteProposal, evidence: Evidence) async throws {
        guard proposal.observedAt >= proposal.target.discoveredAt, proposal.confirmedAt >= proposal.observedAt,
              Date().timeIntervalSince(proposal.confirmedAt) >= -2 else {
            throw ApplicationCleanerError.smartDeleteUnavailable("The SmartDelete observation could not be confirmed.")
        }
        let record = try await journal.record()
        guard record.preferences.smartDeleteEnabled else {
            throw ApplicationCleanerError.smartDeleteUnavailable("SmartDelete is disabled. No leftover data was moved.")
        }
        guard record.preferences.approvedTrashRoots.contains(where: { Self.samePath($0, proposal.trash.root) }) else {
            throw ApplicationCleanerError.smartDeleteUnavailable("The application's Trash location is no longer approved.")
        }
        // The same volume-specific resolver used for actual Trash moves also
        // verifies the approved observation root. A replaced or redirected
        // root cannot inherit the proposal's exact directory identity.
        let mutation = trash
        guard let approved = try? SmartDeleteTrashRoot.approve(proposal.trash.root, resolver: {
            try mutation.resolvedTrash(for: $0)
        }), approved.identity.matchesDirectoryLocation(proposal.trash.rootIdentity),
              let current = SmartDeleteTrashCopy.inspect(url: proposal.trash.url, root: approved.url,
                                                       rootIdentity: proposal.trash.rootIdentity),
              current.sameEvidence(as: proposal.trash) else {
            throw ApplicationCleanerError.smartDeleteUnavailable("The reviewed Trash copy or its location changed. Review the application again.")
        }
        guard !SmartDeleteEligibility.originatedInUpkima(target: proposal.target, trash: current, record: record) else {
            throw ApplicationCleanerError.smartDeleteUnavailable("This application removal belongs to an existing Upkima Activity entry.")
        }
        // Debounced inventory events may arrive after a related mutation's
        // reservation is released. Recheck this bounded session evidence too;
        // the exact current cleanup ticket is not an external removal signal.
        let operations = await registry.operations(since: proposal.target.discoveredAt)
        guard !operations.contains(where: { operation in
            operation.id != evidence.ownedTicket && SmartDeleteEligibility.operationMayBeRelated(operation, target: proposal.target)
        }) else {
            throw ApplicationCleanerError.smartDeleteUnavailable("A related Upkima application operation invalidated this SmartDelete proposal.")
        }
        guard SmartDeleteEligibility.canPropose(target: proposal.target, trash: current, snapshot: evidence.snapshot,
                                                protection: evidence.protection, activeOperation: evidence.activeOperation,
                                                now: Date()) else {
            throw ApplicationCleanerError.smartDeleteUnavailable("The application's removal or exclusive ownership could not be confirmed. It may have been restored, replaced, protected or updated.")
        }
        try Task.checkCancellation()
    }

    private func makeReview(_ app: InstalledApplication, intent: ApplicationDataIntent,
                            library: URL?, evidence: Evidence, duplicateProof: DuplicateRemovalProof? = nil,
                            duplicateDiscoveryApprovals: [ApplicationDiscoveryRootApproval]? = nil) throws -> ApplicationDataReview {
        let current: InstalledApplication
        if case .leftovers = intent {
            current = app
        } else {
            guard let exact = evidence.snapshot.applications.first(where: { app.matchesReviewedCopy($0) }) else {
                throw ApplicationDataProtectionError.reviewChanged
            }
            current = exact
        }
        return try ApplicationDataProtection.review(current, in: evidence.snapshot, authorizedLibrary: library, intent: intent,
            duplicateProof: duplicateProof, duplicateDiscoveryApprovals: duplicateDiscoveryApprovals,
            activeApplicationPaths: evidence.activePaths, activeBundleIDs: evidence.activeIDs, openPaths: evidence.openPaths,
            userProtectedDirectories: evidence.protection.userProtectedDirectories, personalProtectionReason: evidence.reason)
    }

    private func validateRestore(_ target: ApplicationCleanupTarget, item: ApplicationCleanupItem) async throws -> [String] {
        if let component = target.component {
            return try await validateComponentRestore(target, component: component, item: item)
        }
        try Task.checkCancellation()
        let snapshot = try await inventory.freshSnapshot()
        let settings = try await readProtection()
        guard !snapshot.incomplete, let receipt = item.receipt, item.canRestore else {
            throw ApplicationDataProtectionError.reviewChanged
        }
        if let reason = settings.personalReason(bundleID: target.bundleID, url: target.url) {
            throw ApplicationDataProtectionError.protected(reason)
        }
        let related = snapshot.applications.filter { app in
            app.bundleID.caseInsensitiveCompare(target.bundleID) == .orderedSame ||
                (target.signingTeam != nil && app.signingTeam == target.signingTeam) ||
                ApplicationDataDiscovery.vendorNamespace(target.bundleID).map { $0 == ApplicationDataDiscovery.vendorNamespace(app.bundleID) } == true
        }
        let matches: @Sendable (RunningApplicationFact) -> Bool = { fact in
            let id = fact.bundleID ?? ""
            return id.caseInsensitiveCompare(target.bundleID) == .orderedSame || target.helperBundleIDs.contains(id) ||
                related.contains(where: { Self.process(fact, belongsTo: $0) }) ||
                fact.url.map { Self.samePath($0, target.url) } == true
        }
        let runningRelated = await inventory.currentRunningApplications().filter(matches)
        let open = try await inspectOpenFiles(Set(runningRelated.map(\.processID)), [receipt.originalURL, receipt.trashURL])
        let latestRunning = await inventory.currentRunningApplications()
        guard runningRelated.isEmpty, !latestRunning.contains(where: matches),
              !related.contains(where: \.running), open.paths.isEmpty else {
            throw ApplicationDataProtectionError.protected("Close the affected application and helpers before restoring it or its data.")
        }
        if item.candidate.category != .applicationBundle,
           related.contains(where: { $0.identity != target.identity || $0.version != target.version || $0.build != target.build }) {
            throw ApplicationDataProtectionError.protected("Another installed application or version may use this data. Review restoration manually.")
        }
        let latest = try await readProtection()
        guard latest.personalReason(bundleID: target.bundleID, url: target.url) == nil,
              !ApplicationPathProtection.overlapsUserProtectedDirectory(receipt.originalURL.path, protectedDirectories: latest.userProtectedDirectories),
              !ApplicationPathProtection.overlapsUserProtectedDirectory(receipt.trashURL.path, protectedDirectories: latest.userProtectedDirectories) else {
            throw ApplicationDataProtectionError.protected("A user-designated protection prevents this restoration.")
        }
        try Task.checkCancellation()
        return latest.userProtectedDirectories
    }

    private func validateComponentRestore(_ target: ApplicationCleanupTarget, component: ApplicationCleanupComponent,
                                          item: ApplicationCleanupItem) async throws -> [String] {
        try Task.checkCancellation()
        guard Self.supportedStandaloneComponent(component.format), item.candidate.category == .componentBundle,
              let receipt = item.receipt, item.canRestore, receipt.originalURL.path == target.url.path,
              receipt.originalIdentity.file == target.identity else { throw ApplicationDataProtectionError.reviewChanged }
        let approved = try await journal.record().preferences.approvedComponentRoots ?? []
        guard let root = await inventory.authorizedComponentRoot(component.root, format: component.format, approvedRoots: approved),
              component.rootIdentity.matchesDirectoryLocation(root) else {
            throw ApplicationDataProtectionError.protected("The original component folder changed or is no longer approved. Review the restoration manually.")
        }
        let snapshot = try await inventory.refreshComponents(approvedRoots: approved)
        guard !snapshot.incomplete else { throw ApplicationDataProtectionError.reviewChanged }
        if snapshot.components.contains(where: { other in
            other.format == component.format && other.bundleID.caseInsensitiveCompare(target.bundleID) == .orderedSame &&
                other.identity?.file != target.identity && other.location == .userStandalone
        }) {
            throw ApplicationDataProtectionError.protected("Another standalone component with this identifier is installed. Review restoration manually first.")
        }
        let paths = [receipt.originalURL, receipt.trashURL]
        let running = await inventory.currentRunningApplications()
        let opened = try await inspectOpenFiles(Set(running.map(\.processID)), paths)
        let latestRunning = await inventory.currentRunningApplications()
        guard InstalledComponent.relatedProcessIDs(format: component.format, urls: paths, bundleID: target.bundleID, running: running).isEmpty,
              InstalledComponent.relatedProcessIDs(format: component.format, urls: paths, bundleID: target.bundleID, running: latestRunning).isEmpty,
              opened.paths.isEmpty else {
            throw ApplicationDataProtectionError.protected("Close the component's host and affected processes before restoring it.")
        }
        // Verify that the trashed package's critical metadata still matches
        // its review and no installer now claims the original vacant path.
        guard try await inventory.componentRestoreOwnership(trashURL: receipt.trashURL, originalURL: receipt.originalURL,
            format: component.format, approvedRoots: approved, expectedMetadataFingerprint: component.metadataFingerprint) == .unclaimed else {
            throw ApplicationDataProtectionError.protected("The trashed component changed or its original location is now managed. Review restoration manually.")
        }
        let finalRunning = await inventory.currentRunningApplications()
        guard InstalledComponent.relatedProcessIDs(format: component.format, urls: paths, bundleID: target.bundleID,
                                                   running: finalRunning).isEmpty else {
            throw ApplicationDataProtectionError.protected("The component's host opened again. Close it before restoring.")
        }
        let settings = try await readProtection()
        let latestApprovals = try await journal.record().preferences.approvedComponentRoots ?? []
        guard Set(latestApprovals) == Set(approved), settings.personalReason(bundleID: target.bundleID, url: target.url) == nil,
              !ApplicationPathProtection.overlapsUserProtectedDirectory(receipt.originalURL.path, protectedDirectories: settings.userProtectedDirectories),
              !ApplicationPathProtection.overlapsUserProtectedDirectory(receipt.trashURL.path, protectedDirectories: settings.userProtectedDirectories),
              let currentRoot = await inventory.authorizedComponentRoot(component.root, format: component.format, approvedRoots: latestApprovals),
              root.matchesDirectoryLocation(currentRoot) else {
            throw ApplicationDataProtectionError.protected("Component approval or protection changed. Review restoration again.")
        }
        try Task.checkCancellation()
        return settings.userProtectedDirectories
    }

    private nonisolated static func samePath(_ lhs: URL, _ rhs: URL) -> Bool {
        ApplicationPathProtection.userProtectionReason(for: lhs.path, userProtectedDirectories: [rhs.path]) != nil &&
            ApplicationPathProtection.userProtectionReason(for: rhs.path, userProtectedDirectories: [lhs.path]) != nil
    }

    private nonisolated static func process(_ process: RunningApplicationFact, belongsTo app: InstalledApplication) -> Bool {
        if let url = process.url,
           ApplicationPathProtection.userProtectionReason(for: url.path, userProtectedDirectories: [app.url.path]) != nil { return true }
        if let executable = process.executableURL,
           ApplicationPathProtection.userProtectionReason(for: executable.path, userProtectedDirectories: [app.url.path]) != nil { return true }
        if let id = process.bundleID {
            if app.helperBundleIDs.contains(id) { return true }
            if process.url == nil && id.caseInsensitiveCompare(app.bundleID) == .orderedSame { return true }
        }
        return false
    }

    @MainActor private static func normalQuit(_ app: InstalledApplication) async -> Bool {
        let copies = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).filter {
            !$0.isTerminated && $0.bundleURL.map { samePath($0, app.url) } == true
        }
        guard copies.count == 1, let running = copies.first, running.terminate() else { return false }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(12)
        while !running.isTerminated, clock.now < deadline {
            do { try await clock.sleep(for: .milliseconds(150)) }
            catch { return false }
        }
        return running.isTerminated
    }
}
