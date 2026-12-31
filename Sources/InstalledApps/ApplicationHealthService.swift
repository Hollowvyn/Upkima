import FileSafety
import Foundation

package struct ApplicationHealthRecoveryReview: Sendable {
    package let candidate: ApplicationHealthRecoveryCandidate
    package var sourceURL: URL { candidate.sourceURL }
    package var destinationURL: URL { candidate.destinationURL }
    package let protectionReason: String?
    package let requiresQuit: Bool
    package let canQuit: Bool
    package let warning: String
    package var requiresInferredDestinationConfirmation: Bool { candidate.requiresInferredDestinationConfirmation }
    package var canRestore: Bool { protectionReason == nil && plan != nil }
    fileprivate let plan: ApplicationHealthRecoveryPlan?
}

package struct ApplicationHealthProgress: Sendable {
    package enum Phase: String, Sendable { case validating, quitting, restoring, recovering }
    package let phase: Phase
    package let message: String
}

/// Explicit Health diagnostics and recovery share the existing inventory,
/// application-operation reservation and authenticated journal. Diagnostic
/// Trash approval belongs to the Health inspector session, not SmartDelete.
package actor ApplicationHealthService {
    package typealias ReadProtection = ApplicationCleanerService.ReadProtection
    package typealias QuitApplication = ApplicationCleanerService.QuitApplication
    package typealias InspectSourceOpenFiles = @Sendable (URL, ApplicationDataIdentity, URL, ApplicationDataIdentity) async throws -> ApplicationOpenFileEvidence
    package typealias Progress = @Sendable (ApplicationHealthProgress) async -> Void

    private let inventory: InstalledAppsService
    private let registry: ApplicationOperationRegistry
    private let cleanupJournal: ApplicationCleanupJournal
    private let journal: ApplicationHealthRecoveryJournal
    private let inspector: ApplicationHealthInspector
    private let readProtection: ReadProtection
    private let mutation: ApplicationHealthRecoveryMutation
    private let quitApplication: QuitApplication
    private let inspectSourceOpenFiles: InspectSourceOpenFiles

    package init(inventory: InstalledAppsService, registry: ApplicationOperationRegistry,
                 cleanupJournal: ApplicationCleanupJournal, journal: ApplicationHealthRecoveryJournal,
                 inspector: ApplicationHealthInspector, readProtection: @escaping ReadProtection,
                 mutation: ApplicationHealthRecoveryMutation = ApplicationHealthRecoveryMutation(),
                 quitApplication: QuitApplication? = nil, inspectSourceOpenFiles: InspectSourceOpenFiles? = nil) {
        self.inventory = inventory
        self.registry = registry
        self.cleanupJournal = cleanupJournal
        self.journal = journal
        self.inspector = inspector
        self.readProtection = readProtection
        self.mutation = mutation
        self.quitApplication = quitApplication ?? { await ApplicationCleanerService.normalQuit($0) }
        self.inspectSourceOpenFiles = inspectSourceOpenFiles ?? {
            try await ApplicationHealthSourceOpenInspector.inspect(source: $0, identity: $1, trashRoot: $2, trashRootIdentity: $3)
        }
    }

    @discardableResult
    package func approveLibrary(_ url: URL) async throws -> ApplicationHealthScope {
        _ = try await inspector.approveLibrary(url)
        return await inspector.approvals()
    }

    @discardableResult
    package func approveTrashRoot(_ url: URL) async throws -> ApplicationHealthScope {
        _ = try await inspector.approveTrashRoot(url)
        return await inspector.approvals()
    }

    @discardableResult
    package func revokeLibrary() async -> ApplicationHealthScope {
        await inspector.revokeLibrary()
        return await inspector.approvals()
    }

    @discardableResult
    package func revokeTrashRoot(_ url: URL) async -> ApplicationHealthScope {
        await inspector.revokeTrashRoot(url)
        return await inspector.approvals()
    }

    @discardableResult
    package func clearApprovals() async -> ApplicationHealthScope {
        await inspector.clearApprovals()
        return await inspector.approvals()
    }

    package func approvals() async -> ApplicationHealthScope { await inspector.approvals() }

    package func scan(_ app: InstalledApplication, selectedTrashItems: [URL] = []) async throws -> ApplicationHealthScan {
        try await applyDiscoveryApprovals()
        return try await inspector.scan(app, selectedTrashItems: selectedTrashItems)
    }

    package func catalog() async throws -> ApplicationHealthCatalog { try await journal.catalog() }

    package func reviewRecovery(_ candidate: ApplicationHealthRecoveryCandidate) async throws -> ApplicationHealthRecoveryReview {
        try await recoveryReview(candidate, ticket: nil)
    }

    /// Quitting is a distinct, explicit user action. It never restores data
    /// or terminates another copy or vendor process. Positive observation
    /// from the current issued scan survives a normal quit only while the
    /// exact selected app, source and scope remain valid.
    package func quitAndReview(_ review: ApplicationHealthRecoveryReview,
                               progress: @escaping Progress = { _ in }) async throws -> ApplicationHealthRecoveryReview {
        guard review.requiresQuit, review.canQuit else {
            throw ApplicationHealthRecoveryError.protected(review.protectionReason ?? "Close the affected applications and helpers before reviewing restoration.")
        }
        let candidate = review.candidate
        return try await reserved(url: candidate.target.url, bundleID: candidate.target.bundleID, identity: candidate.target.identity) { ticket in
            let before = try await self.assess(candidate, ticket: ticket)
            if !before.requiresQuit { return try await self.recoveryReview(candidate, ticket: ticket) }
            guard before.canQuit else {
                throw ApplicationHealthRecoveryError.protected("Close the affected applications and helpers normally before reviewing restoration.")
            }
            await progress(.init(phase: .quitting, message: "Requesting the selected application to quit normally."))
            let latest = try await self.assess(candidate, ticket: ticket)
            if !latest.requiresQuit { return try await self.recoveryReview(candidate, ticket: ticket) }
            guard latest.canQuit else { throw ApplicationHealthRecoveryError.changed }
            try Task.checkCancellation()
            guard await self.quitApplication(latest.target) else {
                throw ApplicationHealthRecoveryError.protected("The selected application stayed open. Save your work and close it normally before trying again.")
            }
            return try await self.recoveryReview(candidate, ticket: ticket)
        }
    }

    /// The caller must separately confirm the exact displayed destination.
    /// An authenticated prior move or a diagnostic inference never implies
    /// restoration authority on its own.
    package func restore(_ review: ApplicationHealthRecoveryReview, confirmedOriginalLocation: Bool,
                         progress: @escaping Progress = { _ in }) async throws -> ApplicationHealthRecoveryActivity {
        guard confirmedOriginalLocation else { throw ApplicationHealthRecoveryError.confirmationRequired }
        guard review.canRestore, let plan = review.plan, plan.candidateID == review.candidate.id else {
            throw ApplicationHealthRecoveryError.protected(review.protectionReason ?? "Review the exact original location before restoring.")
        }
        let candidate = review.candidate
        let result: ApplicationHealthRecoveryActivity
        do {
            result = try await reserved(url: plan.target.url, bundleID: plan.target.bundleID, identity: plan.target.identity) { ticket in
                await progress(.init(phase: .validating, message: "Checking the exact application, source and original destination."))
                _ = try await self.validatePlan(plan, candidate: candidate, ticket: ticket, pendingID: nil)
                try Task.checkCancellation()
                try await self.journal.begin(plan, confirmedOriginalLocation: confirmedOriginalLocation)
                await progress(.init(phase: .restoring, message: "Checking the complete group for open files before restoring it."))
                return try await self.journal.perform(plan, mutation: self.mutation, validateAndMove: {
                    _ = try await self.validatePlan(plan, candidate: candidate, ticket: ticket, pendingID: plan.id)
                    try await self.validateSourceIsClosed(plan)
                    let final = try await self.assess(candidate, ticket: ticket, pendingID: plan.id)
                    guard !final.requiresQuit else { throw ApplicationHealthRecoveryError.protected(Self.closeApplicationsReason) }
                    try Task.checkCancellation()
                    // The inspector serializes the last issued-candidate and
                    // session-scope proof with the synchronous exact rename.
                    // Clearing/revoking Health access cannot interleave here.
                    let mutation = self.mutation
                    let directories = final.protection.userProtectedDirectories
                    return try await self.inspector.withRecoveryAuthority(candidate, in: final.snapshot, perform: {
                        try mutation.perform(plan, userProtectedDirectories: directories)
                    })
                })
            }
        } catch {
            await refreshInventory()
            throw error
        }
        await refreshInventory()
        return result
    }

    package func recover() async throws -> ApplicationHealthCatalog {
        guard let pending = try await journal.catalog().pending else { return try await journal.catalog() }
        let plan = pending.plan
        let result: ApplicationHealthCatalog
        do {
            result = try await reserved(url: plan.target.url, bundleID: plan.target.bundleID, identity: plan.target.identity) { _ in
                guard try await self.journal.catalog().pending == pending else { throw ApplicationHealthRecoveryError.changed }
                // The authenticated pending operation records the exact
                // previously authorized endpoints. After restart, observe
                // only those; never replay a recovery or reapprove a scope.
                guard let library = await self.inventory.authorizedSupportLibrary(plan.library),
                      library.path == plan.library.path,
                      let stamp = ApplicationDataIdentity.read(at: library), stamp.matchesDirectoryLocation(plan.libraryIdentity) else {
                    try await self.journal.markNeedsReview(plan.id, reason: "The recorded configured Library is unavailable or changed.")
                    throw ApplicationHealthRecoveryError.needsReview
                }
                _ = try await self.journal.reconcile(mutation: self.mutation)
                return try await self.journal.catalog()
            }
        } catch {
            await refreshInventory()
            throw error
        }
        await refreshInventory()
        return result
    }

    package func closeUnresolved(_ id: UUID) async throws -> ApplicationHealthCatalog {
        guard let pending = try await journal.catalog().pending, pending.id == id else { throw ApplicationHealthRecoveryError.changed }
        return try await reserved(url: pending.plan.target.url, bundleID: pending.plan.target.bundleID, identity: pending.plan.target.identity) { _ in
            _ = try await self.journal.archiveUnresolved(activityID: id)
            return try await self.journal.catalog()
        }
    }

    private struct Assessment: Sendable {
        let snapshot: InstalledAppsSnapshot
        let target: InstalledApplication
        let protection: ApplicationCleanerProtection
        let requiresQuit: Bool
        let canQuit: Bool
    }

    private static let closeApplicationsReason = "Close the affected application and related helpers before restoring its data."

    private func recoveryReview(_ candidate: ApplicationHealthRecoveryCandidate, ticket: UUID?) async throws -> ApplicationHealthRecoveryReview {
        do {
            let assessment = try await assess(candidate, ticket: ticket)
            if assessment.requiresQuit { return blockedReview(candidate, assessment: assessment, reason: Self.closeApplicationsReason) }
            let plan = try mutation.prepare(candidate, userProtectedDirectories: assessment.protection.userProtectedDirectories)
            try await validateSourceIsClosed(plan)
            let final = try await assess(candidate, ticket: ticket)
            if final.requiresQuit { return blockedReview(candidate, assessment: final, reason: Self.closeApplicationsReason) }
            guard try mutation.prepare(candidate, operationID: plan.id, userProtectedDirectories: final.protection.userProtectedDirectories) == plan else {
                throw ApplicationHealthRecoveryError.changed
            }
            try Task.checkCancellation()
            return ApplicationHealthRecoveryReview(candidate: candidate, protectionReason: nil, requiresQuit: false,
                canQuit: false, warning: Self.reviewWarning(candidate), plan: plan)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return blockedReview(candidate, assessment: nil, reason: error.localizedDescription)
        }
    }

    private func blockedReview(_ candidate: ApplicationHealthRecoveryCandidate, assessment: Assessment?, reason: String) -> ApplicationHealthRecoveryReview {
        ApplicationHealthRecoveryReview(candidate: candidate, protectionReason: reason,
            requiresQuit: assessment?.requiresQuit ?? false, canQuit: assessment?.canQuit ?? false,
            warning: Self.reviewWarning(candidate), plan: nil)
    }

    private nonisolated static func reviewWarning(_ candidate: ApplicationHealthRecoveryCandidate) -> String {
        let origin = candidate.requiresInferredDestinationConfirmation
            ? "The original location is inferred from the exact bundle identifier and the selected application's observed open file. Confirm that this is the correct destination."
            : "The original location is established by the authenticated move receipt. Confirm this exact destination."
        if candidate.kind == .applicationSupportDirectory {
            return origin + " The entire reviewed directory, including related database files, moves together to its vacant original location."
        }
        return origin + " The reviewed preference file moves to its vacant original location."
    }

    private func reserved<Result: Sendable>(url: URL, bundleID: String, identity: ApplicationFileIdentity?,
                                            operation: (UUID) async throws -> Result) async throws -> Result {
        guard let ticket = await registry.reserve(kind: .recovery, url: url, bundleID: bundleID, copyIdentity: identity?.token) else {
            throw ApplicationHealthRecoveryError.busy
        }
        do {
            try Task.checkCancellation()
            let result = try await operation(ticket)
            await registry.release(ticket)
            return result
        } catch {
            await registry.release(ticket)
            throw error
        }
    }

    private func applyDiscoveryApprovals() async throws {
        let preferences = try await cleanupJournal.record().preferences
        await inventory.applyDiscoveryApprovals(preferences.additionalDiscoveryApprovals ?? [],
                                                unapprovedHints: preferences.additionalDiscoveryRoots)
    }

    private func checkOperation(ticket: UUID?, pendingID: UUID? = nil) async throws {
        let record = try await cleanupJournal.record()
        if record.hasPendingOperation {
            guard let pendingID, record.pending == nil, record.backups?.pending == nil,
                  record.health?.pending?.id == pendingID else { throw ApplicationHealthRecoveryError.needsReview }
        } else if pendingID != nil { throw ApplicationHealthRecoveryError.changed }
        if let active = await registry.active(), active.id != ticket {
            throw ApplicationHealthRecoveryError.busy
        }
    }

    private func assess(_ candidate: ApplicationHealthRecoveryCandidate, ticket: UUID?, pendingID: UUID? = nil) async throws -> Assessment {
        try Task.checkCancellation()
        try await checkOperation(ticket: ticket, pendingID: pendingID)
        // Occupation is always a conflict. Even a subsequently authenticated
        // receipt grants no permission to merge or replace newer settings.
        guard case .missing = ApplicationDataIdentity.probe(candidate.destinationURL) else {
            throw ApplicationHealthRecoveryError.conflict
        }
        try await applyDiscoveryApprovals()
        let snapshot = try await inventory.freshSnapshot()
        guard !snapshot.incomplete, let target = snapshot.applications.first(where: { candidate.target.matchesReviewedCopy($0) }),
              target.metadataComplete, target.hasExecutable,
              ApplicationDataProtection.relatedCopies(for: target, in: snapshot).isEmpty else {
            throw ApplicationHealthRecoveryError.protected("The current application or independent ownership of its data could not be verified. Review related copies and discovery access.")
        }
        guard await inspector.validateCandidate(candidate, in: snapshot) else { throw ApplicationHealthRecoveryError.changed }
        guard try await inspector.validateOriginEvidence(candidate) else { throw ApplicationHealthRecoveryError.changed }
        let policy = try await readProtection()
        try validateProtection(policy, target: target, candidate: candidate)
        let running = await inventory.currentRunningApplications()
        let current = replacingRunning(in: snapshot, with: running)
        try Task.checkCancellation()
        return assessment(snapshot: current, target: target, protection: policy)
    }

    private func validateProtection(_ settings: ApplicationCleanerProtection, target: InstalledApplication,
                                    candidate: ApplicationHealthRecoveryCandidate) throws {
        if let reason = settings.persistentReason(for: target) { throw ApplicationHealthRecoveryError.protected(reason) }
        guard !ApplicationPathProtection.overlapsUserProtectedDirectory(candidate.sourceURL.path,
                  protectedDirectories: settings.userProtectedDirectories),
              !ApplicationPathProtection.overlapsUserProtectedDirectory(candidate.destinationURL.path,
                  protectedDirectories: settings.userProtectedDirectories) else {
            throw ApplicationHealthRecoveryError.protected("A user-designated directory protection prevents restoring this item.")
        }
    }

    private func assessment(snapshot: InstalledAppsSnapshot, target: InstalledApplication,
                            protection: ApplicationCleanerProtection) -> Assessment {
        let related = ApplicationDataProtection.relatedProcessIDs(for: target, in: snapshot)
        let direct = ApplicationDataProtection.directProcessIDs(for: target, in: snapshot)
        let requiresQuit = target.running || !related.isEmpty
        return Assessment(snapshot: snapshot, target: target, protection: protection,
                          requiresQuit: requiresQuit, canQuit: requiresQuit && direct.count == 1)
    }

    private func replacingRunning(in snapshot: InstalledAppsSnapshot, with running: [RunningApplicationFact]) -> InstalledAppsSnapshot {
        InstalledAppsSnapshot(applications: snapshot.applications, runningApplications: running, incomplete: snapshot.incomplete,
            discoveredAt: snapshot.discoveredAt, unreadableRoots: snapshot.unreadableRoots, caskLinks: snapshot.caskLinks,
            componentClaims: snapshot.componentClaims, componentClaimsComplete: snapshot.componentClaimsComplete)
    }

    private func validatePlan(_ plan: ApplicationHealthRecoveryPlan, candidate: ApplicationHealthRecoveryCandidate,
                              ticket: UUID, pendingID: UUID?) async throws -> Assessment {
        let current = try await assess(candidate, ticket: ticket, pendingID: pendingID)
        guard !current.requiresQuit else { throw ApplicationHealthRecoveryError.protected(Self.closeApplicationsReason) }
        guard plan.candidateID == candidate.id,
              try mutation.prepare(candidate, operationID: plan.id, userProtectedDirectories: current.protection.userProtectedDirectories) == plan else {
            throw ApplicationHealthRecoveryError.changed
        }
        return current
    }

    private func validateSourceIsClosed(_ plan: ApplicationHealthRecoveryPlan) async throws {
        let open = try await inspectSourceOpenFiles(plan.sourceURL, plan.sourceIdentity, plan.trashRoot, plan.trashRootIdentity)
        guard open.paths.isEmpty else {
            throw ApplicationHealthRecoveryError.protected("A process still has files open in the selected Trash item. Close it before restoring the complete group.")
        }
        guard open.status == .complete else {
            throw ApplicationHealthRecoveryError.unavailable("Open-file verification for this exact Trash item was incomplete or unavailable. Review it manually before restoring.")
        }
        try Task.checkCancellation()
    }

    private func refreshInventory() async {
        let inventory = inventory
        _ = await Task.detached(priority: .utility) { try? await inventory.freshSnapshot() }.value
    }
}
