import Darwin
import FileSafety
import Foundation

/// The current configured destination is distinct from former locations that
/// remain authorized for reading, verifying and removing their exact entries.
package struct ApplicationBackupRootAccess: Sendable {
    package let current: ApplicationBackupRoot?
    package let approved: [ApplicationBackupRoot]
    /// Retain configured paths even if their exact directory grant is now
    /// inaccessible. Application restoration must never use those locations.
    package let protectedPaths: [String]

    package init(current: ApplicationBackupRoot?, approved: [ApplicationBackupRoot], protectedPaths: [String] = []) {
        self.current = current
        self.approved = approved
        self.protectedPaths = protectedPaths + approved.map { $0.url.path } + (current.map { [$0.url.path] } ?? [])
    }
}

package struct ApplicationBackupRestoreReview: Sendable {
    package let entry: ApplicationBackupEntry
    package var destination: URL { entry.manifest.source.originalURL }
    package let protectionReason: String?
    package var canRestore: Bool { protectionReason == nil && plan != nil }
    package let warning: String
    fileprivate let plan: ApplicationBackupRestorePlan?
}

package struct ApplicationBackupRemovalReview: Sendable {
    package var entry: ApplicationBackupEntry { plan.entry }
    package var trashURL: URL { plan.trashURL }
    package let warning: String
    fileprivate let plan: ApplicationBackupRemovalPlan
}

package struct ApplicationBackupProgress: Sendable {
    package enum Phase: String, Sendable {
        case validating, verifying, extracting, restoring, removing, recovering
    }

    package let phase: Phase
    package let message: String
}

/// Manage existing verified archives under the shared application operation
/// reservation. Restoration, explicit archive removal and observation of an
/// earlier interrupted operation retain their exact destination authority.
package actor ApplicationBackupService {
    package typealias ReadProtection = ApplicationCleanerService.ReadProtection
    package typealias ReadRoots = @Sendable () async throws -> ApplicationBackupRootAccess
    package typealias Progress = @Sendable (ApplicationBackupProgress) async -> Void

    private let inventory: InstalledAppsService
    private let registry: ApplicationOperationRegistry
    private let cleanupJournal: ApplicationCleanupJournal
    private let journal: ApplicationBackupJournal
    private let readProtection: ReadProtection
    private let readRoots: ReadRoots
    private let mutation: ApplicationBackupMutation
    private let codec: ApplicationArchiveCodec

    package init(inventory: InstalledAppsService, registry: ApplicationOperationRegistry,
                 cleanupJournal: ApplicationCleanupJournal, journal: ApplicationBackupJournal,
                 readProtection: @escaping ReadProtection, readRoots: @escaping ReadRoots,
                 mutation: ApplicationBackupMutation = ApplicationBackupMutation(),
                 codec: ApplicationArchiveCodec = ApplicationArchiveCodec()) {
        self.inventory = inventory
        self.registry = registry
        self.cleanupJournal = cleanupJournal
        self.journal = journal
        self.readProtection = readProtection
        self.readRoots = readRoots
        self.mutation = mutation
        self.codec = codec
    }

    package func catalog() async throws -> ApplicationBackupCatalog { try await journal.catalog() }

    package func verify(_ entryID: UUID, progress: @escaping Progress = { _ in }) async throws -> ApplicationBackupEntry {
        let reviewed = try await activeEntry(entryID)
        return try await reserved(kind: .backup, source: reviewed.manifest.source) {
            try await self.requireIdle()
            let entry = try await self.activeEntry(entryID, expected: reviewed)
            await progress(.init(phase: .verifying, message: "Checking the archive and recorded integrity."))
            let result: ApplicationBackupVerification
            do {
                try await self.validateEntry(entry)
                try await self.codec.verifyArchiveFile(archive: entry.archiveURL, identity: entry.archiveIdentity,
                                                       integrity: entry.manifest.integrity)
                try await self.validateEntry(entry)
                result = .init(status: .verified)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A changed or unavailable archive is visible in its durable
                // catalog row and cannot displace another verified backup.
                let status: ApplicationBackupVerificationStatus
                if let failure = error as? ApplicationBackupError, case .unavailable = failure { status = .unavailable }
                else { status = .changed }
                result = .init(status: status, reason: error.localizedDescription)
            }
            try Task.checkCancellation()
            return try await self.journal.recordVerification(entryID: entry.id, expected: entry, result: result)
        }
    }

    package func reviewRestore(_ entryID: UUID) async throws -> ApplicationBackupRestoreReview {
        let entry = try await activeEntry(entryID)
        let warning = "Restore to the exact original application path only if it is vacant. The archive remains available."
        do {
            try await validateEntry(entry)
            guard Self.canRestoreSource(entry.manifest.source) else {
                throw ApplicationBackupError.protected("Use the application's supported installer or verified vendor recovery instructions for this archived installation.")
            }
            guard case .missing = ApplicationDataIdentity.probe(entry.manifest.source.originalURL) else { throw ApplicationBackupError.conflict }
            try await codec.verifyArchiveFile(archive: entry.archiveURL, identity: entry.archiveIdentity,
                                              integrity: entry.manifest.integrity)
            try await validateEntry(entry)
            let latestParent = try await validateRestoreDestination(entry)
            let directories = try await effectiveProtectedDirectories()
            let plan = try mutation.prepareRestore(entry: entry, destination: entry.manifest.source.originalURL,
                                                   userProtectedDirectories: directories)
            guard plan.destinationParentIdentity.matchesDirectoryLocation(latestParent) else { throw ApplicationBackupError.changed }
            return ApplicationBackupRestoreReview(entry: entry, protectionReason: nil, warning: warning, plan: plan)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return ApplicationBackupRestoreReview(entry: entry, protectionReason: error.localizedDescription, warning: warning, plan: nil)
        }
    }

    package func restore(_ review: ApplicationBackupRestoreReview, progress: @escaping Progress = { _ in }) async throws -> ApplicationBackupRestoreReceipt {
        guard review.canRestore, let plan = review.plan else {
            throw ApplicationBackupError.protected(review.protectionReason ?? "Review restoration before continuing.")
        }
        let source = review.entry.manifest.source
        let receipt: ApplicationBackupRestoreReceipt
        do {
            receipt = try await reserved(kind: .recovery, source: source) {
                try await self.requireIdle()
                await progress(.init(phase: .validating, message: "Checking the original destination and archive approval."))
                let directories = try await self.validateRestore(plan)
                try Task.checkCancellation()
                try await self.journal.beginRestore(plan)
                var stagingAttempted = false
                do {
                    try Task.checkCancellation()
                    stagingAttempted = true
                    let workspace = try self.mutation.makeRestoreWorkspace(plan, userProtectedDirectories: directories)
                    await progress(.init(phase: .extracting, message: "Extracting and verifying the application in private staging."))
                    let entry = plan.entry
                    let extracted = try await self.codec.extract(archive: entry.archiveURL, identity: entry.archiveIdentity,
                        integrity: entry.manifest.integrity, workspace: workspace.url, workspaceIdentity: workspace.identity)
                    try Task.checkCancellation()
                    let verified = try self.mutation.verifyRestoreStage(plan, workspace: workspace, extracted: extracted)
                    try await self.journal.markRestoreVerified(verified)
                    await progress(.init(phase: .restoring, message: "Restoring the verified application to the reviewed vacant path."))
                    let latest = try await self.validateRestore(plan)
                    // The private extraction waited for the durable staging
                    // write and fresh destination/receipt validation. Verify
                    // its full tree again before the synchronous exclusive
                    // rename; a nested change may leave the root inode intact.
                    let fingerprint = try await self.codec.fingerprint(bundle: verified.extracted.url, identity: verified.extracted.identity)
                    guard fingerprint == plan.entry.manifest.integrity.bundleFingerprint else { throw ApplicationBackupError.changed }
                    try Task.checkCancellation()
                    let receipt = try self.mutation.publishRestore(verified, userProtectedDirectories: latest)
                    try await self.journal.commitRestore(receipt, operationID: plan.id)
                    return receipt
                } catch {
                    try await self.recordFailure(plan.id, error: error, attemptedEffect: stagingAttempted)
                    throw error
                }
            }
        } catch {
            await refreshInventory()
            throw error
        }
        await refreshInventory()
        return receipt
    }

    package func reviewRemoval(_ entryID: UUID) async throws -> ApplicationBackupRemovalReview {
        let entry = try await activeEntry(entryID)
        try await validateEntry(entry)
        let directories = (try await readProtection()).userProtectedDirectories
        let plan = try mutation.prepareRemoval(entry: entry, userProtectedDirectories: directories)
        _ = try await validateRemoval(plan)
        return ApplicationBackupRemovalReview(warning: "Move this exact archive and manifest to the volume's Trash. The source application is unaffected.", plan: plan)
    }

    package func remove(_ review: ApplicationBackupRemovalReview, progress: @escaping Progress = { _ in }) async throws -> ApplicationBackupRemovalReceipt {
        let plan = review.plan
        return try await reserved(kind: .backup, source: plan.entry.manifest.source) {
            try await self.requireIdle()
            await progress(.init(phase: .validating, message: "Checking the exact archive and the reviewed Trash destination."))
            _ = try await self.validateRemoval(plan)
            try Task.checkCancellation()
            try await self.journal.beginRemoval(plan)
            var removalAttempted = false
            do {
                await progress(.init(phase: .removing, message: "Moving the selected archive to Trash."))
                let directories = try await self.validateRemoval(plan)
                try Task.checkCancellation()
                removalAttempted = true
                let receipt = try self.mutation.removeArchive(plan, userProtectedDirectories: directories)
                try await self.journal.commitRemoval(receipt, operationID: plan.id)
                return receipt
            } catch {
                try await self.recordFailure(plan.id, error: error, attemptedEffect: removalAttempted)
                throw error
            }
        }
    }

    package func recover() async throws -> ApplicationBackupCatalog {
        guard let pending = try await journal.catalog().pending else { return try await journal.catalog() }
        let result: ApplicationBackupCatalog
        do {
            result = try await reserved(kind: .recovery, source: pending.plan.source) {
                guard try await self.journal.catalog().pending == pending else { throw ApplicationBackupError.changed }
                do {
                    try await self.validateRecoveryAuthority(pending)
                    try await self.verifyObservedRecovery(pending)
                    try await self.validateRecoveryAuthority(pending)
                    _ = try await self.journal.reconcile(mutation: self.mutation)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if let current = try await self.journal.catalog().pending, current.id == pending.id,
                       current.issue == nil {
                        try await self.journal.markNeedsReview(pending.id, reason: error.localizedDescription)
                    }
                    throw error
                }
                return try await self.journal.catalog()
            }
        } catch {
            await refreshInventory()
            throw error
        }
        await refreshInventory()
        return result
    }

    package func closeUnresolved(_ id: UUID) async throws -> ApplicationBackupCatalog {
        guard let pending = try await journal.catalog().pending, pending.id == id else { throw ApplicationBackupError.changed }
        return try await reserved(kind: .recovery, source: pending.plan.source) {
            _ = try await self.journal.archiveUnresolved(id)
            return try await self.journal.catalog()
        }
    }

    private func reserved<Result: Sendable>(kind: ApplicationOperationRegistry.Kind, source: ApplicationBackupSource,
                                           operation: () async throws -> Result) async throws -> Result {
        guard let ticket = await registry.reserve(kind: kind, url: source.originalURL, bundleID: source.bundleID,
                                                  copyIdentity: source.identity.file.token) else { throw ApplicationBackupError.busy }
        do {
            try Task.checkCancellation()
            let result = try await operation()
            await registry.release(ticket)
            return result
        } catch {
            await registry.release(ticket)
            throw error
        }
    }

    private func requireIdle() async throws {
        guard try await cleanupJournal.record().hasPendingOperation == false else {
            throw ApplicationBackupError.needsReview
        }
    }

    private func recordFailure(_ id: UUID, error: Error, attemptedEffect: Bool) async throws {
        let reason = error is CancellationError ? "Cancelled. Review recorded staging before continuing." : error.localizedDescription
        // Do not claim a failed operation had no effect if private staging or
        // an exclusive publication was attempted. Persist the exact plan for
        // observation-only recovery even if the original error is cancellation.
        if attemptedEffect { try await journal.markNeedsReview(id, reason: reason) }
        else {
            do { _ = try await journal.failBeforeEffect(id, reason: reason) }
            catch { try await journal.markNeedsReview(id, reason: reason) }
        }
    }

    private func refreshInventory() async {
        let inventory = inventory
        _ = await Task.detached(priority: .utility) { try? await inventory.freshSnapshot() }.value
    }

    private func applyDiscoveryApprovals() async throws {
        let preferences = try await cleanupJournal.record().preferences
        await inventory.applyDiscoveryApprovals(preferences.additionalDiscoveryApprovals ?? [],
                                                unapprovedHints: preferences.additionalDiscoveryRoots)
    }

    private func validateOutsideBackupRoots(_ applicationURL: URL, in access: ApplicationBackupRootAccess) throws {
        guard !ApplicationPathProtection.overlapsUserProtectedDirectory(applicationURL.path, protectedDirectories: access.protectedPaths) else {
            throw ApplicationBackupError.protected("Choose an application location separate from current and historical application archive directories.")
        }
    }

    private func authorizeRoot(_ root: ApplicationBackupRoot, in access: ApplicationBackupRootAccess) throws {
        let approved = access.approved + (access.current.map { [$0] } ?? [])
        guard approved.contains(where: { Self.sameRoot($0, root) && Self.currentRoot($0) }), Self.currentRoot(root) else {
            throw ApplicationBackupError.unavailable("The recorded backup location is unavailable or its directory approval changed.")
        }
    }

    private nonisolated static func currentRoot(_ root: ApplicationBackupRoot) -> Bool {
        guard let identity = ApplicationDataIdentity.read(at: root.url), identity.owner == geteuid() else { return false }
        return identity.matchesDirectoryLocation(root.identity)
    }

    private nonisolated static func sameRoot(_ lhs: ApplicationBackupRoot, _ rhs: ApplicationBackupRoot) -> Bool {
        lhs.url.path == rhs.url.path && lhs.identity.matchesDirectoryLocation(rhs.identity)
    }

    private func activeEntry(_ id: UUID, expected: ApplicationBackupEntry? = nil) async throws -> ApplicationBackupEntry {
        let catalog = try await journal.catalog()
        guard let entry = catalog.entries.first(where: { $0.id == id && !$0.isRemoved }), expected.map({ $0 == entry }) ?? true else {
            throw ApplicationBackupError.changed
        }
        return entry
    }

    private func validateEntry(_ entry: ApplicationBackupEntry) async throws {
        _ = try await activeEntry(entry.id, expected: entry)
        let access = try await readRoots()
        try authorizeRoot(entry.root, in: access)
        try mutation.validateEntry(entry)
        try Task.checkCancellation()
    }

    private nonisolated static func canRestoreSource(_ source: ApplicationBackupSource) -> Bool {
        guard source.identity.owner == geteuid(), !source.fromStore, !source.hasUpdater, !source.hasManagedClaims else { return false }
        if source.source == .manual, source.isUserControlledCopy {
            return source.location == .applicationRoot || source.location == .approvedDrop
        }
        return source.location == .additional && source.isHistoricalBackup && source.source == .unknown &&
            source.identity.parentOwner == geteuid()
    }

    private func validateRestoreDestination(_ entry: ApplicationBackupEntry) async throws -> ApplicationDataIdentity {
        let source = entry.manifest.source
        guard Self.canRestoreSource(source) else {
            throw ApplicationBackupError.protected("Use the application's supported installer or verified vendor recovery instructions for this archived installation.")
        }
        try validateOutsideBackupRoots(source.originalURL, in: try await readRoots())
        let settings = try await readProtection()
        if let reason = settings.personalReason(bundleID: source.bundleID, url: source.originalURL) {
            throw ApplicationBackupError.protected(reason)
        }
        try await applyDiscoveryApprovals()
        guard let parent = await inventory.authorizedArchiveRestoreParent(originalURL: source.originalURL, location: source.location,
                                                                          originalParent: source.identity.parent) else {
            throw ApplicationBackupError.protected("The original destination directory is no longer an exact authorized writable application location.")
        }
        guard case .missing = ApplicationDataIdentity.probe(source.originalURL) else { throw ApplicationBackupError.conflict }
        let ownership = try await inventory.archiveRestoreOwnership(originalURL: source.originalURL,
                                  executableName: source.executableURL.lastPathComponent, bundleID: source.bundleID)
        guard ownership == .unclaimed else {
            throw ApplicationBackupError.protected("The original path may now belong to a managed installation. Use its supported restore method.")
        }
        let running = await inventory.currentRunningApplications()
        guard !running.contains(where: { Self.relatedProcess($0, url: source.originalURL, bundleID: source.bundleID,
                                  helpers: source.helperBundleIDs, allCopies: true) }) else {
            throw ApplicationBackupError.protected("Close the application and related helpers before restoring the bundle.")
        }
        try await applyDiscoveryApprovals()
        try validateOutsideBackupRoots(source.originalURL, in: try await readRoots())
        let latest = try await readProtection()
        guard latest.personalReason(bundleID: source.bundleID, url: source.originalURL) == nil,
              let currentParent = await inventory.authorizedArchiveRestoreParent(originalURL: source.originalURL, location: source.location,
                                                                                  originalParent: source.identity.parent),
              currentParent.matchesDirectoryLocation(parent),
              case .missing = ApplicationDataIdentity.probe(source.originalURL) else { throw ApplicationBackupError.changed }
        try Task.checkCancellation()
        return currentParent
    }

    private func validateRestore(_ plan: ApplicationBackupRestorePlan) async throws -> [String] {
        try await validateEntry(plan.entry)
        let parent = try await validateRestoreDestination(plan.entry)
        guard plan.destinationURL.path == plan.entry.manifest.source.originalURL.path,
              plan.destinationParentIdentity.matchesDirectoryLocation(parent) else { throw ApplicationBackupError.changed }
        let access = try await readRoots()
        try authorizeRoot(plan.entry.root, in: access)
        try validateOutsideBackupRoots(plan.destinationURL, in: access)
        let settings = try await readProtection()
        if let reason = settings.personalReason(bundleID: plan.entry.manifest.source.bundleID, url: plan.destinationURL) {
            throw ApplicationBackupError.protected(reason)
        }
        return settings.userProtectedDirectories + access.protectedPaths
    }

    private func effectiveProtectedDirectories() async throws -> [String] {
        let settings = try await readProtection()
        let access = try await readRoots()
        return settings.userProtectedDirectories + access.protectedPaths
    }

    private func validateRemoval(_ plan: ApplicationBackupRemovalPlan) async throws -> [String] {
        try await validateEntry(plan.entry)
        let settings = try await readProtection()
        guard !ApplicationPathProtection.overlapsUserProtectedDirectory(plan.entry.directoryURL.path,
                  protectedDirectories: settings.userProtectedDirectories),
              !ApplicationPathProtection.overlapsUserProtectedDirectory(plan.trashURL.path,
                  protectedDirectories: settings.userProtectedDirectories) else {
            throw ApplicationBackupError.protected("A user-designated directory protection prevents moving this archive to Trash.")
        }
        try authorizeRoot(plan.entry.root, in: try await readRoots())
        try Task.checkCancellation()
        return settings.userProtectedDirectories
    }

    /// Verify the observed completed artifact before permitting journal
    /// reconciliation to report success. A partially staged operation is
    /// never replayed, and a changed restored bundle is left for review.
    private func verifyObservedRecovery(_ pending: ApplicationBackupPending) async throws {
        guard let observed = try mutation.observe(pending) else { return }
        switch observed {
        case .created(let entry):
            try await codec.verifyArchiveFile(archive: entry.archiveURL, identity: entry.archiveIdentity,
                                              integrity: entry.manifest.integrity)
        case .restored(let receipt):
            guard case .restore(let plan) = pending.plan else { throw ApplicationBackupError.invalidRecord }
            let fingerprint = try await codec.fingerprint(bundle: receipt.destinationURL, identity: receipt.restoredIdentity)
            guard fingerprint == plan.entry.manifest.integrity.bundleFingerprint else { throw ApplicationBackupError.changed }
        case .removed:
            break
        case .sourceRemoved(let receipt):
            guard case .sourceRemoval(let plan) = pending.plan else { throw ApplicationBackupError.invalidRecord }
            try await codec.verifyArchiveFile(archive: plan.entry.archiveURL, identity: plan.entry.archiveIdentity,
                                              integrity: plan.entry.manifest.integrity)
            let fingerprint = try await codec.fingerprint(bundle: receipt.trashURL, identity: receipt.trashedIdentity)
            guard fingerprint == plan.entry.manifest.integrity.bundleFingerprint else { throw ApplicationBackupError.changed }
        }
        try Task.checkCancellation()
    }

    private func validateRecoveryAuthority(_ pending: ApplicationBackupPending) async throws {
        let access = try await readRoots()
        switch pending.plan {
        case .create(let plan):
            try authorizeRoot(plan.root, in: access)
        case .restore(let plan):
            try authorizeRoot(plan.entry.root, in: access)
            try validateOutsideBackupRoots(plan.destinationURL, in: access)
            // The original name may now exist after a successful exclusive
            // restore; recovery only checks the authorized parent, never moves.
            let source = plan.entry.manifest.source
            try await applyDiscoveryApprovals()
            let expected: ApplicationFileIdentity?
            switch ApplicationDataIdentity.probe(source.originalURL) {
            case .missing: expected = nil
            case .found(let current):
                guard case .restore(let verified) = pending.verified,
                      verified.extracted.identity.file == current.file else { throw ApplicationBackupError.changed }
                expected = current.file
            case .unsafe: throw ApplicationBackupError.changed
            }
            guard let parent = await inventory.authorizedArchiveRestoreParent(originalURL: source.originalURL,
                location: source.location, originalParent: source.identity.parent, expectedRestoredIdentity: expected),
                parent.matchesDirectoryLocation(plan.destinationParentIdentity) else { throw ApplicationBackupError.changed }
        case .removal(let plan):
            try authorizeRoot(plan.entry.root, in: access)
        case .sourceRemoval(let plan):
            try authorizeRoot(plan.entry.root, in: access)
            let source = plan.entry.manifest.source
            try validateOutsideBackupRoots(source.originalURL, in: access)
            try await applyDiscoveryApprovals()
            let expected: ApplicationFileIdentity?
            switch ApplicationDataIdentity.probe(source.originalURL) {
            case .missing: expected = nil
            case .found(let current):
                guard current.file == source.identity.file else { throw ApplicationBackupError.changed }
                expected = current.file
            case .unsafe: throw ApplicationBackupError.changed
            }
            guard await inventory.authorizedArchiveRestoreParent(originalURL: source.originalURL, location: source.location,
                originalParent: source.identity.parent, expectedRestoredIdentity: expected) != nil else {
                throw ApplicationBackupError.changed
            }
        }
    }

    private nonisolated static func relatedProcess(_ fact: RunningApplicationFact, url: URL, bundleID: String,
                                                    helpers: Set<String>, allCopies: Bool) -> Bool {
        if [fact.url, fact.executableURL].compactMap({ $0 }).contains(where: {
            ApplicationPathProtection.userProtectionReason(for: $0.path, userProtectedDirectories: [url.path]) != nil
        }) { return true }
        guard let id = fact.bundleID else { return false }
        if helpers.contains(where: { $0.caseInsensitiveCompare(id) == .orderedSame }) { return true }
        return (allCopies || fact.url == nil) && id.caseInsensitiveCompare(bundleID) == .orderedSame
    }
}
