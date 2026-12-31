import FileSafety
import Foundation

package struct ApplicationCleanerPreferences: Codable, Equatable, Sendable {
    package enum StartupMode: String, Codable, CaseIterable, Sendable { case applications, dropZone }

    package var startupMode: StartupMode = .applications
    package var showProtectedApps = true
    package var protectRunningApps = true
    package var protectedBundleIDs: Set<String> = []
    package var protectedPaths: Set<String> = []
    package var additionalDiscoveryRoots: [URL] = []
    // Old URL-only preferences are hints, never an exact discovery grant.
    package var additionalDiscoveryApprovals: [ApplicationDiscoveryRootApproval]? = nil
    package var smartDeleteEnabled = false
    package var approvedTrashRoots: [URL] = []
    // Optional so existing authenticated preference payloads decode without a migration.
    package var approvedComponentRoots: [URL]? = nil

    package init() {}
}

package enum ApplicationCleanupKind: String, Codable, Equatable, Sendable {
    case uninstall, duplicate, leftovers, componentRemoval, restore
}

package enum ApplicationCleanupItemStatus: String, Codable, Equatable, Sendable {
    case selected, prepared, moved, removed, failed, skipped, needsReview, restored
}

package enum ApplicationCleanupStatus: String, Equatable, Sendable {
    case inProgress, completed, partial, failed, needsReview
}

/// Standalone component metadata is preserved alongside the common Activity
/// fields. Existing application activities decode this optional field as nil.
package struct ApplicationCleanupComponent: Codable, Equatable, Sendable {
    package let kind: InstalledComponentKind
    package let format: InstalledComponentFormat
    package let root: URL
    package let rootIdentity: ApplicationDataIdentity
    package let metadataFingerprint: String
}

/// The installation explicitly chosen to remain when removing a duplicate.
/// Its evidence stays in Activity independently of later inventory changes.
package struct ApplicationCleanupDuplicate: Codable, Equatable, Sendable {
    package let groupID: String
    package let url: URL
    package let name: String
    package let bundleID: String
    package let version: String
    package let build: String
    package let identity: ApplicationFileIdentity
    package let source: InstallationSource
    fileprivate let directoryStamp: ApplicationDataIdentity
    fileprivate let infoStamp: ApplicationDataIdentity
    fileprivate let executableURL: URL
    fileprivate let executableStamp: ApplicationDataIdentity
    fileprivate let fromStore: Bool
    fileprivate let hasUpdater: Bool
    fileprivate let targetDirectoryStamp: ApplicationDataIdentity
    fileprivate let targetInfoStamp: ApplicationDataIdentity
    fileprivate let targetExecutableURL: URL
    fileprivate let targetExecutableStamp: ApplicationDataIdentity

    fileprivate init?(proof: DuplicateRemovalProof) {
        let application = proof.retained
        guard let identity = application.identity, let executableURL = application.executableURL,
              let targetExecutableURL = proof.target.executableURL else { return nil }
        groupID = proof.groupID
        url = application.url
        name = application.name
        bundleID = application.bundleID
        version = application.version
        build = application.build
        self.identity = identity
        source = application.source
        directoryStamp = proof.retainedStamp
        infoStamp = proof.retainedInfoStamp
        self.executableURL = executableURL
        executableStamp = proof.retainedExecutableStamp
        fromStore = application.fromStore
        hasUpdater = application.hasUpdater
        targetDirectoryStamp = proof.targetStamp
        targetInfoStamp = proof.targetInfoStamp
        self.targetExecutableURL = targetExecutableURL
        targetExecutableStamp = proof.targetExecutableStamp
        guard isCurrent else { return nil }
    }

    fileprivate var isCurrent: Bool {
        guard let metadata = ApplicationBundleMetadata(at: url), metadata.url.path == url.path,
              metadata.identity == identity, metadata.bundleID == bundleID, metadata.version == version,
              metadata.build == build, metadata.executableURL == executableURL, metadata.metadataComplete,
              metadata.fromStore == fromStore, metadata.hasUpdater == hasUpdater else { return false }
        return ApplicationDataIdentity.read(at: url) == directoryStamp &&
            ApplicationDataIdentity.read(at: url.appendingPathComponent("Contents/Info.plist")) == infoStamp &&
            ApplicationDataIdentity.read(at: executableURL) == executableStamp
    }

    fileprivate func targetIsCurrent(_ target: ApplicationCleanupTarget) -> Bool {
        guard let metadata = ApplicationBundleMetadata(at: target.url), metadata.url.path == target.url.path,
              metadata.identity == target.identity, metadata.bundleID == target.bundleID, metadata.version == target.version,
              metadata.build == target.build, metadata.executableURL == targetExecutableURL, metadata.metadataComplete,
              target.source == .manual, !metadata.fromStore, !metadata.hasUpdater else { return false }
        return ApplicationDataIdentity.read(at: target.url) == targetDirectoryStamp &&
            ApplicationDataIdentity.read(at: target.url.appendingPathComponent("Contents/Info.plist")) == targetInfoStamp &&
            ApplicationDataIdentity.read(at: targetExecutableURL) == targetExecutableStamp
    }
}

package struct ApplicationCleanupTarget: Codable, Equatable, Sendable {
    package let url: URL
    package let bundleID: String
    package let name: String
    package let version: String
    package let build: String
    package let identity: ApplicationFileIdentity?
    package let source: InstallationSource
    package let helperBundleIDs: Set<String>
    package let signingTeam: String?
    package let component: ApplicationCleanupComponent?
    package let duplicate: ApplicationCleanupDuplicate?

    init(_ target: InstalledApplication, duplicate: ApplicationCleanupDuplicate? = nil) {
        url = target.url
        bundleID = target.bundleID
        name = target.name
        version = target.version
        build = target.build
        identity = target.identity
        source = target.source
        helperBundleIDs = target.helperBundleIDs
        signingTeam = target.signingTeam
        component = nil
        self.duplicate = duplicate
    }

    fileprivate init(_ target: InstalledComponent) throws {
        guard let identity = target.identity, let rootIdentity = target.rootIdentity,
              let fingerprint = target.metadataFingerprint, !fingerprint.isEmpty else {
            throw ApplicationCleanupJournalError.invalidSelection
        }
        url = target.url
        bundleID = target.bundleID
        name = target.name
        version = target.version
        build = target.build
        self.identity = identity.file
        source = .manual
        helperBundleIDs = []
        signingTeam = nil
        component = ApplicationCleanupComponent(kind: target.kind, format: target.format,
                                                root: target.root, rootIdentity: rootIdentity, metadataFingerprint: fingerprint)
        duplicate = nil
    }
}

package struct ApplicationCleanupItem: Identifiable, Codable, Equatable, Sendable {
    package var id: String { candidate.id }
    package let candidate: ApplicationDataCandidate
    package fileprivate(set) var status: ApplicationCleanupItemStatus = .selected
    package fileprivate(set) var receipt: ApplicationTrashReceipt?
    package fileprivate(set) var reason: String?
    package fileprivate(set) var startedAt: Date?
    package fileprivate(set) var finishedAt: Date?
    package fileprivate(set) var restoredIdentity: ApplicationDataIdentity?

    package var canRestore: Bool { status == .moved && receipt?.canRestore == true }

    fileprivate init(candidate: ApplicationDataCandidate) { self.candidate = candidate }

    fileprivate var unresolved: Bool { status == .prepared || status == .needsReview }

    fileprivate var succeeded: Bool { [.moved, .removed, .restored].contains(status) }

    fileprivate mutating func prepare(receipt: ApplicationTrashReceipt? = nil) {
        self.receipt = receipt
        status = .prepared
        startedAt = Date()
    }

    fileprivate mutating func finish(_ status: ApplicationCleanupItemStatus, reason: String? = nil) {
        self.status = status
        self.reason = reason
        finishedAt = Date()
        if status == .failed { receipt = nil }
    }
}

package struct ApplicationCleanupActivity: Identifiable, Codable, Equatable, Sendable {
    package let id: UUID
    package let target: ApplicationCleanupTarget
    package let kind: ApplicationCleanupKind
    package let startedAt: Date
    package fileprivate(set) var finishedAt: Date?
    package fileprivate(set) var items: [ApplicationCleanupItem]
    package fileprivate(set) var reason: String?
    package fileprivate(set) var acknowledgedUnresolved: Bool?
    fileprivate let restoringActivityID: UUID?
    fileprivate let restoringCandidateID: String?

    fileprivate init(target: ApplicationCleanupTarget, kind: ApplicationCleanupKind, candidates: [ApplicationDataCandidate],
                     restoringActivityID: UUID? = nil, restoringCandidateID: String? = nil) {
        id = UUID()
        self.target = target
        self.kind = kind
        startedAt = Date()
        items = candidates.map(ApplicationCleanupItem.init(candidate:))
        self.restoringActivityID = restoringActivityID
        self.restoringCandidateID = restoringCandidateID
    }

    package var status: ApplicationCleanupStatus {
        if items.contains(where: { $0.status == .needsReview }) { return .needsReview }
        guard finishedAt != nil else { return .inProgress }
        let succeeded = items.filter(\.succeeded).count
        if succeeded == items.count && !items.isEmpty { return .completed }
        return succeeded > 0 ? .partial : .failed
    }
}

/// Separate from the folder move journal and Activity retention. A pending
/// application operation is never subject to completed-history trimming.
package struct ApplicationManagementRecord: Codable, Equatable, Sendable {
    fileprivate var version = 1
    package fileprivate(set) var pending: ApplicationCleanupActivity?
    package fileprivate(set) var history: [ApplicationCleanupActivity] = []
    package fileprivate(set) var preferences = ApplicationCleanerPreferences()
    package fileprivate(set) var backups: ApplicationBackupCatalog?
    package fileprivate(set) var health: ApplicationHealthCatalog?

    package var hasPendingOperation: Bool { pending != nil || backups?.pending != nil || health?.pending != nil }

    package init() {}
}

package enum ApplicationCleanupJournalError: LocalizedError, Equatable, Sendable {
    case busy, changed, invalidSelection, invalidRecord, needsReview, smartDeleteRevoked, componentApprovalRevoked, duplicateApprovalChanged, duplicateRetainedChanged, duplicateTargetChanged

    package var errorDescription: String? {
        switch self {
        case .busy: "An application operation is still in progress."
        case .changed: "The recorded application selection changed. Review again."
        case .invalidSelection: "Review and select distinct, authorized application items first."
        case .invalidRecord: "The saved application-management record could not be verified. Keep the existing record for recovery."
        case .needsReview: "An interrupted application operation needs review before another removal can start."
        case .smartDeleteRevoked: "SmartDelete or its approved Trash location is no longer enabled. No further items were moved."
        case .componentApprovalRevoked: "The component's original directory is no longer approved. Review again before moving it."
        case .duplicateApprovalChanged: "Approved application discovery locations changed. Review the duplicate copies again."
        case .duplicateRetainedChanged: "The chosen retained application changed. Review both copies again."
        case .duplicateTargetChanged: "The duplicate selected for removal changed. Review both copies again."
        }
    }
}

/// Session-owned durable application mutation journal. The injected writer
/// compares the previous encrypted-store payload atomically. No caller can
/// mistake a write failure after a rename for a cleanly failed removal.
package actor ApplicationCleanupJournal {
    private let read: @Sendable () throws -> Data?
    private let write: @Sendable (Data?, Data) throws -> Void
    private var awaitingEffect = false
    private var managedInFlight: (batch: UUID, item: String)?
    private static let historyLimit = 500

    package init(read: @escaping @Sendable () throws -> Data?, write: @escaping @Sendable (Data?, Data) throws -> Void) {
        self.read = read
        self.write = write
    }

    package func record() throws -> ApplicationManagementRecord { try load().record }

    func backupCatalog() throws -> ApplicationBackupCatalog {
        try load().record.backups ?? ApplicationBackupCatalog()
    }

    /// Merge one exact archive transition into the current encrypted record.
    /// Concurrent presentation/preference changes are not overwritten.
    func saveBackupCatalog(_ next: ApplicationBackupCatalog, replacing expected: ApplicationBackupCatalog) throws {
        try change { record in
            guard (record.backups ?? ApplicationBackupCatalog()) == expected else {
                throw ApplicationBackupError.changed
            }
            guard next.pending == nil || (record.pending == nil && record.health?.pending == nil) else {
                throw ApplicationBackupError.busy
            }
            guard next.isValid else { throw ApplicationBackupError.invalidRecord }
            record.backups = next
            record.version = max(record.version, 2)
        }
    }

    func healthCatalog() throws -> ApplicationHealthCatalog {
        try load().record.health ?? ApplicationHealthCatalog()
    }

    /// The Health catalog is a distinct durable operation record. Retain the
    /// original Cleaner receipt when it establishes the original location,
    /// and mark that exact item restored in the same committed record.
    func saveHealthCatalog(_ next: ApplicationHealthCatalog, replacing expected: ApplicationHealthCatalog,
                           restored: ApplicationHealthRecoveryReceipt? = nil) throws {
        try change { record in
            guard (record.health ?? ApplicationHealthCatalog()) == expected else {
                throw ApplicationHealthRecoveryError.changed
            }
            guard next.pending == nil || (record.pending == nil && record.backups?.pending == nil) else {
                throw ApplicationHealthRecoveryError.busy
            }
            guard next.isValid else { throw ApplicationHealthRecoveryError.invalidRecord }
            if let pending = next.pending, expected.pending == nil {
                try Self.verifyHealthReceiptEvidence(pending.plan, in: record)
            }
            if let restored {
                guard let pending = expected.pending, restored.matches(pending.plan), next.pending == nil,
                      next.history.contains(where: { $0.id == pending.id && $0.receipt == restored && $0.outcome == .restored }) else {
                    throw ApplicationHealthRecoveryError.changed
                }
                if case .applicationActivity(let activityID, let candidateID, let receipt) = pending.plan.evidence,
                   let activity = record.history.firstIndex(where: { $0.id == activityID }),
                   let item = record.history[activity].items.firstIndex(where: {
                       $0.id == candidateID && $0.canRestore && $0.receipt == receipt
                   }) {
                    record.history[activity].items[item].status = .restored
                    record.history[activity].items[item].restoredIdentity = restored.restoredIdentity
                }
            }
            record.health = next
            record.version = 3
        }
    }

    func verifyHealthIntent(_ plan: ApplicationHealthRecoveryPlan) throws {
        let record = try record()
        guard let pending = record.health?.pending, pending.plan == plan,
              pending.confirmedOriginalLocation, pending.phase == .prepared,
              record.pending == nil, record.backups?.pending == nil else {
            throw ApplicationHealthRecoveryError.changed
        }
        try Self.verifyHealthReceiptEvidence(plan, in: record)
    }

    private static func verifyHealthReceiptEvidence(_ plan: ApplicationHealthRecoveryPlan,
                                                     in record: ApplicationManagementRecord) throws {
        if case .applicationActivity(let activityID, let candidateID, let receipt) = plan.evidence {
            guard let activity = record.history.first(where: { $0.id == activityID }),
                  activity.target.bundleID.caseInsensitiveCompare(plan.target.bundleID) == .orderedSame,
                  activity.items.contains(where: { $0.id == candidateID && $0.canRestore && $0.receipt == receipt }) else {
                throw ApplicationHealthRecoveryError.changed
            }
        }
    }

    package func updatePreferences(_ preferences: ApplicationCleanerPreferences) throws {
        try change { record in
            // Presentation preferences may change while a batch is active;
            // changes to its authorization and discovery policy must wait.
            if record.hasPendingOperation {
                var available = record.preferences
                available.startupMode = preferences.startupMode
                available.showProtectedApps = preferences.showProtectedApps
                // Revoking SmartDelete or narrowing its approved Trash roots
                // must remain possible even when another item needs recovery.
                // A pending operation never grants new monitoring authority.
                if !preferences.smartDeleteEnabled { available.smartDeleteEnabled = false }
                if Set(preferences.approvedTrashRoots).isSubset(of: Set(available.approvedTrashRoots)) {
                    available.approvedTrashRoots = preferences.approvedTrashRoots
                }
                if Set(preferences.approvedComponentRoots ?? []).isSubset(of: Set(available.approvedComponentRoots ?? [])) {
                    available.approvedComponentRoots = preferences.approvedComponentRoots
                }
                if (preferences.additionalDiscoveryApprovals ?? []).allSatisfy({
                    (available.additionalDiscoveryApprovals ?? []).contains($0)
                }) { available.additionalDiscoveryApprovals = preferences.additionalDiscoveryApprovals }
                if Set(preferences.additionalDiscoveryRoots).isSubset(of: Set(available.additionalDiscoveryRoots)) {
                    available.additionalDiscoveryRoots = preferences.additionalDiscoveryRoots
                }
                guard available == preferences else { throw ApplicationCleanupJournalError.busy }
            }
            record.preferences = preferences
        }
    }

    @discardableResult
    package func begin(target: InstalledApplication, kind: ApplicationCleanupKind,
                       candidates: [ApplicationDataCandidate]) throws -> UUID {
        guard kind != .componentRemoval, kind != .duplicate else { throw ApplicationCleanupJournalError.invalidSelection }
        return try begin(target: ApplicationCleanupTarget(target), kind: kind, candidates: candidates)
    }

    @discardableResult
    package func beginDuplicate(proof: DuplicateRemovalProof, candidate: ApplicationDataCandidate) throws -> UUID {
        guard let retained = proof.retained.identity, let target = proof.target.identity, retained != target,
              proof.target.source == .manual, proof.target.isUserControlledCopy, proof.target.homebrewLinks.isEmpty,
              candidate.category == .applicationBundle, candidate.canSelect,
              candidate.url.path == proof.target.url.path, candidate.identity == proof.targetStamp,
              let keep = ApplicationCleanupDuplicate(proof: proof) else {
            throw ApplicationCleanupJournalError.invalidSelection
        }
        return try begin(target: ApplicationCleanupTarget(proof.target, duplicate: keep), kind: .duplicate, candidates: [candidate])
    }

    @discardableResult
    package func beginComponent(target: InstalledComponent, candidate: ApplicationDataCandidate) throws -> UUID {
        guard target.location == .userStandalone, target.ownershipChecked, !target.managedClaim,
              target.canReviewRemoval, candidate.canSelect, candidate.category == .componentBundle,
              candidate.evidence.contains(.exactComponentCopy), candidate.evidence.contains(.standaloneOwnershipVerified),
              candidate.url.path == target.url.path,
              candidate.identity == target.identity else { throw ApplicationCleanupJournalError.invalidSelection }
        return try begin(target: ApplicationCleanupTarget(target), kind: .componentRemoval, candidates: [candidate])
    }

    private func begin(target: ApplicationCleanupTarget, kind: ApplicationCleanupKind,
                       candidates: [ApplicationDataCandidate]) throws -> UUID {
        guard !awaitingEffect else { throw ApplicationCleanupJournalError.busy }
        guard kind != .restore, (kind == .componentRemoval) == (target.component != nil),
              (kind == .duplicate) == (target.duplicate != nil),
              !candidates.isEmpty, candidates.count <= 1_000,
              (kind == .componentRemoval ? candidates.count == 1 && candidates[0].category == .componentBundle
                  : candidates.allSatisfy { $0.category != .componentBundle }),
              (kind != .duplicate || candidates.count == 1 && candidates[0].category == .applicationBundle && candidates[0].canSelect),
              Set(candidates.map(\.id)).count == candidates.count,
              Set(candidates.compactMap { $0.identity?.file }).count == candidates.count,
              candidates.allSatisfy({ $0.canSelect || ($0.category == .applicationBundle && $0.availability == .managedRemoval) }),
              candidates.filter({ $0.availability == .managedRemoval }).count <= 1 else {
            throw ApplicationCleanupJournalError.invalidSelection
        }
        for (index, candidate) in candidates.enumerated() {
            if candidates.dropFirst(index + 1).contains(where: {
                ApplicationPathProtection.overlapsUserProtectedDirectory(candidate.id, protectedDirectories: [$0.id])
            }) { throw ApplicationCleanupJournalError.invalidSelection }
        }
        return try change { record in
            guard !record.hasPendingOperation else { throw ApplicationCleanupJournalError.needsReview }
            let batch = ApplicationCleanupActivity(target: target, kind: kind, candidates: candidates)
            record.pending = batch
            return batch.id
        }
    }

    /// Stage an exact Trash receipt before waiting for the caller's fresh
    /// inventory and running-process validation. A failed validation has no
    /// filesystem effect and can be recorded as a definite failure.
    package func move(candidate: ApplicationDataCandidate, batchID: UUID, mutation: ApplicationTrashMutation,
                      userProtectedDirectories: [String] = [], smartDeleteTrashRoot: URL? = nil,
                      duplicateDiscoveryApprovals: [ApplicationDiscoveryRootApproval]? = nil,
                      validate: @escaping @Sendable () async throws -> Void = {}) async throws -> ApplicationTrashReceipt {
        guard !awaitingEffect else { throw ApplicationCleanupJournalError.busy }
        let prepared = try mutation.prepare(candidate, userProtectedDirectories: userProtectedDirectories)
        let kind = try stage(candidate, batchID: batchID, receipt: prepared)
        awaitingEffect = true
        defer { awaitingEffect = false }
        do {
            try await validate()
            if kind == .leftovers { try verifySmartDeleteApproval(batchID: batchID, root: smartDeleteTrashRoot) }
            if kind == .componentRemoval { try verifyComponentApproval(batchID: batchID) }
            if kind == .duplicate { try verifyDuplicateApprovals(batchID: batchID, expected: duplicateDiscoveryApprovals) }
        } catch {
            try finishPrepared(candidateID: candidate.id, batchID: batchID, status: .failed, reason: error.localizedDescription)
            throw error
        }
        let result: ApplicationTrashReceipt
        do {
            result = try mutation.perform(prepared, userProtectedDirectories: userProtectedDirectories)
        } catch let effectError {
            let observed: ApplicationTrashReceipt?
            do { observed = try mutation.reconcile(prepared) }
            catch {
                try noteUncertain(candidateID: candidate.id, batchID: batchID, reason: error.localizedDescription)
                throw ApplicationCleanupJournalError.needsReview
            }
            guard let observed else {
                try finishPrepared(candidateID: candidate.id, batchID: batchID, status: .failed, reason: effectError.localizedDescription)
                throw effectError
            }
            result = observed
        }
        // If this save fails the prepared receipt is still durable. Recovery
        // will observe it; the effect must not be attempted a second time.
        try finishPrepared(candidateID: candidate.id, batchID: batchID, status: .moved, receipt: result)
        return result
    }

    /// Recheck opt-in and the exact approved path on the journal actor after
    /// its asynchronous validation closure returns, immediately before effect.
    private func verifySmartDeleteApproval(batchID: UUID, root: URL?) throws {
        let state = try record()
        guard let batch = state.pending, batch.id == batchID, batch.kind == .leftovers else {
            throw ApplicationCleanupJournalError.changed
        }
        guard let root, state.preferences.smartDeleteEnabled,
              state.preferences.approvedTrashRoots.contains(where: { approved in
                  ApplicationPathProtection.userProtectionReason(for: root.path, userProtectedDirectories: [approved.path]) != nil &&
                      ApplicationPathProtection.userProtectionReason(for: approved.path, userProtectedDirectories: [root.path]) != nil
              }) else { throw ApplicationCleanupJournalError.smartDeleteRevoked }
    }

    private func verifyComponentApproval(batchID: UUID) throws {
        let state = try record()
        guard let batch = state.pending, batch.id == batchID, let component = batch.target.component,
              (state.preferences.approvedComponentRoots ?? []).contains(where: { approved in
                  ApplicationPathProtection.userProtectionReason(for: component.root.path, userProtectedDirectories: [approved.path]) != nil &&
                      ApplicationPathProtection.userProtectionReason(for: approved.path, userProtectedDirectories: [component.root.path]) != nil
              }) else { throw ApplicationCleanupJournalError.componentApprovalRevoked }
    }

    private func verifyDuplicateApprovals(batchID: UUID, expected: [ApplicationDiscoveryRootApproval]?) throws {
        let state = try record()
        guard let batch = state.pending, batch.id == batchID, batch.kind == .duplicate else {
            throw ApplicationCleanupJournalError.changed
        }
        guard let retained = batch.target.duplicate else { throw ApplicationCleanupJournalError.invalidSelection }
        guard let expected, (state.preferences.additionalDiscoveryApprovals ?? []) == expected else {
            throw ApplicationCleanupJournalError.duplicateApprovalChanged
        }
        guard retained.isCurrent else {
            throw ApplicationCleanupJournalError.duplicateRetainedChanged
        }
        guard retained.targetIsCurrent(batch.target) else {
            throw ApplicationCleanupJournalError.duplicateTargetChanged
        }
    }

    package func beginManaged(candidate: ApplicationDataCandidate, batchID: UUID) throws {
        guard !awaitingEffect, managedInFlight == nil, candidate.availability == .managedRemoval,
              ApplicationDataIdentity.read(at: candidate.url) == candidate.identity else {
            throw ApplicationCleanupJournalError.changed
        }
        _ = try stage(candidate, batchID: batchID, receipt: nil)
        managedInFlight = (batchID, candidate.id)
    }

    package func completeManaged(candidateID: String, batchID: UUID) throws {
        defer { releaseManagedFlight(candidateID: candidateID, batchID: batchID) }
        let item = try managedItem(candidateID, batchID: batchID)
        guard case .missing = ApplicationDataIdentity.probe(item.candidate.url) else { throw ApplicationCleanupJournalError.changed }
        try finishPrepared(candidateID: candidateID, batchID: batchID, status: .removed)
    }

    package func failManagedBeforeEffect(candidateID: String, batchID: UUID, reason: String) throws {
        defer { releaseManagedFlight(candidateID: candidateID, batchID: batchID) }
        _ = try managedItem(candidateID, batchID: batchID)
        try finishPrepared(candidateID: candidateID, batchID: batchID, status: .failed, reason: reason)
    }

    /// The caller has verified both the reviewed application and the original
    /// managed installation receipt are unchanged after the external command.
    package func completeManagedFailure(candidateID: String, batchID: UUID, reason: String) throws {
        defer { releaseManagedFlight(candidateID: candidateID, batchID: batchID) }
        let item = try managedItem(candidateID, batchID: batchID)
        guard ApplicationDataIdentity.read(at: item.candidate.url) == item.candidate.identity else {
            throw ApplicationCleanupJournalError.changed
        }
        try finishPrepared(candidateID: candidateID, batchID: batchID, status: .failed, reason: reason)
    }

    package func markManagedNeedsReview(candidateID: String, batchID: UUID, reason: String) throws {
        defer { releaseManagedFlight(candidateID: candidateID, batchID: batchID) }
        _ = try managedItem(candidateID, batchID: batchID)
        try noteUncertain(candidateID: candidateID, batchID: batchID, reason: reason)
    }

    /// An unstarted item can be skipped after a preflight failure. A prepared
    /// receipt cannot be erased by this path, even after a storage write error.
    package func fail(candidateID: String, batchID: UUID, reason: String) throws {
        guard !awaitingEffect else { throw ApplicationCleanupJournalError.busy }
        try editItem(candidateID, batchID: batchID) { item in
            guard item.status == .selected else { throw ApplicationCleanupJournalError.changed }
            item.finish(.failed, reason: reason)
        }
    }

    package func finish(batchID: UUID, reason: String? = nil) throws -> ApplicationCleanupActivity {
        guard !awaitingEffect else { throw ApplicationCleanupJournalError.busy }
        return try change { record in
            guard let batch = record.pending, batch.id == batchID else { throw ApplicationCleanupJournalError.changed }
            guard !batch.items.contains(where: \.unresolved) else { throw ApplicationCleanupJournalError.needsReview }
            return try Self.archive(batch, reason: reason, in: &record)
        }
    }

    /// Close an explicitly reviewed uncertain operation without converting
    /// uncertainty into removal evidence or attempting another filesystem
    /// effect. Keep the original receipt, item status and explanation.
    package func archiveUnresolved(activityID: UUID) throws -> ApplicationCleanupActivity {
        guard !awaitingEffect, managedInFlight == nil else { throw ApplicationCleanupJournalError.busy }
        return try change { record in
            guard var batch = record.pending, batch.id == activityID,
                  batch.items.contains(where: { $0.status == .needsReview }),
                  !batch.items.contains(where: { $0.status == .prepared }) else {
                throw ApplicationCleanupJournalError.changed
            }
            batch.acknowledgedUnresolved = true
            return try Self.archive(batch, reason: "Review closed without further cleanup. The uncertain result remains recorded.", in: &record)
        }
    }

    /// Each restore is itself an independently journaled operation. The prior
    /// removal and new restore outcome commit together after verification.
    package func restore(activityID: UUID, candidateID: String, mutation: ApplicationTrashMutation,
                         userProtectedDirectories: [String] = [],
                         validate: @escaping @Sendable () async throws -> Void = {}) async throws -> ApplicationCleanupActivity {
        guard !awaitingEffect else { throw ApplicationCleanupJournalError.busy }
        let batch = try change { record in
            guard !record.hasPendingOperation else { throw ApplicationCleanupJournalError.needsReview }
            guard let original = record.history.first(where: { $0.id == activityID }),
                  let item = original.items.first(where: { $0.id == candidateID }), item.canRestore,
                  let receipt = item.receipt else { throw ApplicationCleanupJournalError.changed }
            var restore = ApplicationCleanupActivity(target: original.target, kind: .restore, candidates: [item.candidate],
                                                     restoringActivityID: activityID, restoringCandidateID: candidateID)
            restore.items[0].prepare(receipt: receipt)
            record.pending = restore
            return restore
        }
        let receipt = try requireReceipt(batch.items[0])
        awaitingEffect = true
        defer { awaitingEffect = false }
        do {
            try await validate()
            if batch.target.component != nil { try verifyComponentApproval(batchID: batch.id) }
        } catch {
            try finishPrepared(candidateID: candidateID, batchID: batch.id, status: .failed, reason: error.localizedDescription)
            _ = try finishAfterEffect(batchID: batch.id, reason: error.localizedDescription)
            throw error
        }

        let restored: ApplicationDataIdentity
        do { restored = try mutation.restore(receipt, userProtectedDirectories: userProtectedDirectories) }
        catch let effectError {
            let observed: ApplicationDataIdentity?
            do { observed = try mutation.reconcileRestore(receipt) }
            catch {
                try noteUncertain(candidateID: candidateID, batchID: batch.id, reason: error.localizedDescription)
                throw ApplicationCleanupJournalError.needsReview
            }
            guard let observed else {
                try finishPrepared(candidateID: candidateID, batchID: batch.id, status: .failed, reason: effectError.localizedDescription)
                _ = try finishAfterEffect(batchID: batch.id, reason: effectError.localizedDescription)
                throw effectError
            }
            restored = observed
        }
        try finishPrepared(candidateID: candidateID, batchID: batch.id, status: .restored, restoredIdentity: restored)
        return try finishAfterEffect(batchID: batch.id)
    }

    /// On startup or an explicit rescan: observe the single unresolved item
    /// and archive verified results. Never replay a rename or external command.
    @discardableResult
    package func reconcile(mutation: ApplicationTrashMutation = ApplicationTrashMutation()) throws -> ApplicationCleanupActivity? {
        guard !awaitingEffect, managedInFlight == nil else { throw ApplicationCleanupJournalError.busy }
        guard let batch = try record().pending else { return nil }
        if let item = batch.items.first(where: \.unresolved) {
            guard let receipt = item.receipt else {
                if item.status != .needsReview || item.reason == nil {
                    try noteUncertain(candidateID: item.id, batchID: batch.id,
                                      reason: "A managed removal was interrupted. Verify the application and its installation before continuing.")
                }
                return try record().pending
            }
            do {
                if batch.kind == .restore {
                    if let restored = try mutation.reconcileRestore(receipt) {
                        try finishPrepared(candidateID: item.id, batchID: batch.id, status: .restored, restoredIdentity: restored)
                    } else {
                        try finishPrepared(candidateID: item.id, batchID: batch.id, status: .failed,
                                           reason: "Restore stopped before moving. Review before retrying.")
                    }
                } else if let observed = try mutation.reconcile(receipt) {
                    try finishPrepared(candidateID: item.id, batchID: batch.id, status: .moved, receipt: observed)
                } else {
                    try finishPrepared(candidateID: item.id, batchID: batch.id, status: .failed,
                                       reason: "Removal stopped before moving. Review before retrying.")
                }
            } catch let error as ApplicationTrashError {
                try noteUncertain(candidateID: item.id, batchID: batch.id, reason: error.localizedDescription)
                return try record().pending
            }
        }
        return try finish(batchID: batch.id, reason: "Recovered the prior operation by checking its recorded locations.")
    }

    private func finishAfterEffect(batchID: UUID, reason: String? = nil) throws -> ApplicationCleanupActivity {
        try change { record in
            guard let batch = record.pending, batch.id == batchID, !batch.items.contains(where: \.unresolved) else {
                throw ApplicationCleanupJournalError.needsReview
            }
            return try Self.archive(batch, reason: reason, in: &record)
        }
    }

    private static func archive(_ batch: ApplicationCleanupActivity, reason: String?, in record: inout ApplicationManagementRecord) throws -> ApplicationCleanupActivity {
        var finished = batch
        finished.finishedAt = Date()
        finished.reason = reason
        for index in finished.items.indices where finished.items[index].status == .selected {
            finished.items[index].finish(.skipped, reason: reason ?? "The item was not started. Review before retrying.")
        }
        if finished.kind == .restore, let restored = finished.items.first, restored.status == .restored {
            guard let reference = finished.restoringActivityID, let candidateID = finished.restoringCandidateID,
                  let activity = record.history.firstIndex(where: { $0.id == reference }),
                  let item = record.history[activity].items.firstIndex(where: { $0.id == candidateID }),
                  record.history[activity].items[item].canRestore else { throw ApplicationCleanupJournalError.changed }
            record.history[activity].items[item].status = .restored
            record.history[activity].items[item].restoredIdentity = restored.restoredIdentity
        }
        record.history.insert(finished, at: 0)
        if record.history.count > historyLimit { record.history.removeLast(record.history.count - historyLimit) }
        record.pending = nil
        return finished
    }

    private func stage(_ candidate: ApplicationDataCandidate, batchID: UUID, receipt: ApplicationTrashReceipt?) throws -> ApplicationCleanupKind {
        try change { record in
            guard var batch = record.pending, batch.id == batchID, batch.kind != .restore,
                  batch.kind != .duplicate || batch.target.duplicate != nil,
                  !batch.items.contains(where: \.unresolved),
                  let index = batch.items.firstIndex(where: { $0.candidate == candidate }),
                  batch.items[index].status == .selected else { throw ApplicationCleanupJournalError.changed }
            batch.items[index].prepare(receipt: receipt)
            record.pending = batch
            return batch.kind
        }
    }

    private func finishPrepared(candidateID: String, batchID: UUID, status: ApplicationCleanupItemStatus,
                                receipt: ApplicationTrashReceipt? = nil, restoredIdentity: ApplicationDataIdentity? = nil,
                                reason: String? = nil) throws {
        try editItem(candidateID, batchID: batchID) { item in
            guard item.unresolved else { throw ApplicationCleanupJournalError.changed }
            if let receipt { item.receipt = receipt }
            item.restoredIdentity = restoredIdentity
            item.finish(status, reason: reason)
        }
    }

    private func noteUncertain(candidateID: String, batchID: UUID, reason: String) throws {
        try editItem(candidateID, batchID: batchID) { item in
            guard item.unresolved else { throw ApplicationCleanupJournalError.changed }
            item.status = .needsReview
            item.reason = reason
        }
    }

    /// The external command has returned (or was refused before launch).
    /// Even if the next storage read fails, let the exact durable pending
    /// ticket be reconciled; a different caller cannot release it.
    private func releaseManagedFlight(candidateID: String, batchID: UUID) {
        if let active = managedInFlight, active.batch == batchID, active.item == candidateID {
            managedInFlight = nil
        }
    }

    private func managedItem(_ candidateID: String, batchID: UUID) throws -> ApplicationCleanupItem {
        guard !awaitingEffect, managedInFlight.map({ $0.batch == batchID && $0.item == candidateID }) ?? true,
              let batch = try record().pending, batch.id == batchID,
              let item = batch.items.first(where: { $0.id == candidateID }), item.unresolved,
              item.candidate.availability == .managedRemoval, item.receipt == nil else { throw ApplicationCleanupJournalError.changed }
        return item
    }

    private func requireReceipt(_ item: ApplicationCleanupItem) throws -> ApplicationTrashReceipt {
        guard let receipt = item.receipt else { throw ApplicationCleanupJournalError.invalidRecord }
        return receipt
    }

    private func editItem(_ candidateID: String, batchID: UUID, _ action: (inout ApplicationCleanupItem) throws -> Void) throws {
        try change { record in
            guard var batch = record.pending, batch.id == batchID,
                  let index = batch.items.firstIndex(where: { $0.id == candidateID }) else { throw ApplicationCleanupJournalError.changed }
            try action(&batch.items[index])
            record.pending = batch
        }
    }

    private func change<T>(_ update: (inout ApplicationManagementRecord) throws -> T) throws -> T {
        let (data, record) = try load()
        var next = record
        let result = try update(&next)
        if next != record { try write(data, JSONEncoder().encode(next)) }
        return result
    }

    private func load() throws -> (data: Data?, record: ApplicationManagementRecord) {
        guard let data = try read() else { return (nil, ApplicationManagementRecord()) }
        let record: ApplicationManagementRecord
        do { record = try JSONDecoder().decode(ApplicationManagementRecord.self, from: data) }
        catch { throw ApplicationCleanupJournalError.invalidRecord }
        let validVersion = (record.version == 1 && record.backups == nil && record.health == nil) ||
            (record.version == 2 && record.backups != nil && record.health == nil) ||
            (record.version == 3 && record.health != nil)
        let pendingCount = [record.pending != nil, record.backups?.pending != nil, record.health?.pending != nil].filter { $0 }.count
        guard validVersion, record.backups?.isValid ?? true, record.health?.isValid ?? true,
              pendingCount <= 1,
              record.history.count <= Self.historyLimit,
              record.history.allSatisfy(Self.validArchivedActivity),
              record.pending?.finishedAt == nil,
              record.pending?.acknowledgedUnresolved != true,
              record.pending.map({ $0.items.filter(\.unresolved).count <= 1 }) ?? true,
              Set(record.history.map(\.id)).count == record.history.count,
              !record.history.contains(where: { $0.id == record.pending?.id }) else {
            throw ApplicationCleanupJournalError.invalidRecord
        }
        let activities = record.history + (record.pending.map { [$0] } ?? [])
        guard activities.allSatisfy({ !$0.items.isEmpty && Set($0.items.map(\.id)).count == $0.items.count && Self.validSubject($0) }) else {
            throw ApplicationCleanupJournalError.invalidRecord
        }
        return (data, record)
    }

    private static func validSubject(_ activity: ApplicationCleanupActivity) -> Bool {
        if let component = activity.target.component {
            guard activity.target.duplicate == nil, activity.kind == .componentRemoval || activity.kind == .restore,
                  !component.metadataFingerprint.isEmpty, component.format.supportsStandaloneRemoval,
                  activity.items.count == 1, let candidate = activity.items.first?.candidate else { return false }
            return candidate.category == .componentBundle && candidate.url.path == activity.target.url.path &&
                candidate.identity?.file == activity.target.identity
        }
        if let duplicate = activity.target.duplicate {
            guard activity.kind == .duplicate || activity.kind == .restore,
                  duplicate.identity != activity.target.identity, duplicate.url.path != activity.target.url.path,
                  activity.items.count == 1, let item = activity.items.first else { return false }
            return item.candidate.category == .applicationBundle && item.candidate.url.path == activity.target.url.path &&
                item.candidate.identity == duplicate.targetDirectoryStamp && duplicate.targetDirectoryStamp.file == activity.target.identity &&
                duplicate.directoryStamp.file == duplicate.identity && duplicate.directoryStamp.isDirectory &&
                !duplicate.infoStamp.isDirectory && !duplicate.executableStamp.isDirectory &&
                !duplicate.targetInfoStamp.isDirectory && !duplicate.targetExecutableStamp.isDirectory
        }
        return activity.kind != .componentRemoval && activity.items.allSatisfy { $0.candidate.category != .componentBundle }
    }

    private static func validArchivedActivity(_ activity: ApplicationCleanupActivity) -> Bool {
        guard activity.finishedAt != nil,
              !activity.items.contains(where: { $0.status == .prepared || $0.status == .selected }) else { return false }
        let uncertain = activity.items.contains(where: { $0.status == .needsReview })
        return uncertain == (activity.acknowledgedUnresolved == true)
    }
}
