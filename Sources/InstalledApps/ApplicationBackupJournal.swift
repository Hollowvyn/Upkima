import Foundation

/// Archive records share the same authenticated CAS as Cleaner Activity.
/// Active archives and unresolved receipts remain durable independently of
/// folder history and application-cleanup history limits.
package actor ApplicationBackupJournal {
    private let cleanup: ApplicationCleanupJournal
    private var activeID: UUID?

    package init(cleanup: ApplicationCleanupJournal) { self.cleanup = cleanup }

    package func catalog() async throws -> ApplicationBackupCatalog { try await cleanup.backupCatalog() }

    package func setRetention(_ count: Int?) async throws {
        guard count.map({ $0 > 0 }) ?? true else { throw ApplicationBackupError.invalidRecord }
        try await change { $0.retentionCount = count }
    }

    package func recordVerification(entryID: UUID, expected: ApplicationBackupEntry,
                                    result: ApplicationBackupVerification) async throws -> ApplicationBackupEntry {
        try await change { catalog in
            guard catalog.pending == nil, let index = catalog.entries.firstIndex(where: {
                $0.id == entryID && $0 == expected && !$0.isRemoved
            }) else { throw ApplicationBackupError.changed }
            catalog.entries[index].lastVerification = result
            return catalog.entries[index]
        }
    }

    package func beginCreate(_ plan: ApplicationBackupCreatePlan) async throws {
        try await begin(.create(plan))
    }

    package func beginRestore(_ plan: ApplicationBackupRestorePlan) async throws {
        try await begin(.restore(plan))
    }

    package func beginRemoval(_ plan: ApplicationBackupRemovalPlan) async throws {
        try await begin(.removal(plan))
    }

    package func beginLooseRemoval(_ plan: ApplicationBackupLooseRemovalPlan) async throws {
        try await begin(.sourceRemoval(plan))
    }

    private func begin(_ plan: ApplicationBackupPlan) async throws {
        guard activeID == nil else { throw ApplicationBackupError.busy }
        guard plan.isValid else { throw ApplicationBackupError.invalidRecord }
        // Reserve across the actor suspension; even another direct caller
        // cannot start an effect while the durable intent is being saved.
        activeID = plan.id
        do {
            try await change { catalog in
                guard catalog.pending == nil, !catalog.history.contains(where: { $0.id == plan.id }),
                      !catalog.entries.contains(where: { $0.id == plan.id }) else { throw ApplicationBackupError.busy }
                switch plan {
                case .create:
                    break
                case .restore(let restore):
                    guard catalog.entries.contains(restore.entry), !restore.entry.isRemoved else {
                        throw ApplicationBackupError.changed
                    }
                case .removal(let removal):
                    guard catalog.entries.contains(removal.entry), !removal.entry.isRemoved else {
                        throw ApplicationBackupError.changed
                    }
                case .sourceRemoval(let removal):
                    guard catalog.entries.contains(removal.entry), removal.entry.isVerified else {
                        throw ApplicationBackupError.changed
                    }
                }
                catalog.pending = ApplicationBackupPending(plan: plan)
            }
        } catch {
            activeID = nil
            throw error
        }
    }

    package func markCreateVerified(_ verified: ApplicationBackupVerifiedCreate) async throws {
        try await markVerified(.create(verified), plan: .create(verified.plan))
    }

    package func markRestoreVerified(_ verified: ApplicationBackupVerifiedRestore) async throws {
        try await markVerified(.restore(verified), plan: .restore(verified.plan))
    }

    private func markVerified(_ verified: ApplicationBackupStaging, plan: ApplicationBackupPlan) async throws {
        guard activeID == plan.id else { throw ApplicationBackupError.changed }
        try await change { catalog in
            guard var pending = catalog.pending, pending.plan == plan, pending.phase == .planned else {
                throw ApplicationBackupError.changed
            }
            pending.verified = verified
            guard pending.isValid else { throw ApplicationBackupError.invalidRecord }
            catalog.pending = pending
        }
    }

    @discardableResult
    package func commitCreate(_ entry: ApplicationBackupEntry, operationID: UUID) async throws -> ApplicationBackupActivity {
        try await commit(.created(entry), id: operationID)
    }

    @discardableResult
    package func commitRestore(_ receipt: ApplicationBackupRestoreReceipt, operationID: UUID) async throws -> ApplicationBackupActivity {
        try await commit(.restored(receipt), id: operationID)
    }

    @discardableResult
    package func commitRemoval(_ receipt: ApplicationBackupRemovalReceipt, operationID: UUID) async throws -> ApplicationBackupActivity {
        try await commit(.removed(receipt), id: operationID)
    }

    @discardableResult
    package func commitLooseRemoval(_ receipt: ApplicationBackupLooseRemovalReceipt, operationID: UUID) async throws -> ApplicationBackupActivity {
        try await commit(.sourceRemoved(receipt), id: operationID)
    }

    private func commit(_ receipt: ApplicationBackupEffectReceipt, id: UUID) async throws -> ApplicationBackupActivity {
        guard activeID == id || activeID == nil else { throw ApplicationBackupError.busy }
        defer { if activeID == id { activeID = nil } }
        return try await change { catalog in
            guard let pending = catalog.pending, pending.id == id,
                  receipt.matches(pending) else { throw ApplicationBackupError.changed }
            switch receipt {
            case .created(let entry):
                guard !catalog.entries.contains(where: { $0.id == entry.id }) else { throw ApplicationBackupError.changed }
                catalog.entries.insert(entry, at: 0)
            case .restored(let receipt):
                guard catalog.entries.contains(where: { $0.id == receipt.entryID && !$0.isRemoved }) else {
                    throw ApplicationBackupError.changed
                }
            case .sourceRemoved(let receipt):
                guard catalog.entries.contains(where: { $0.id == receipt.entryID && $0.isVerified }) else {
                    throw ApplicationBackupError.changed
                }
            case .removed(let receipt):
                guard let index = catalog.entries.firstIndex(where: { $0.id == receipt.entryID && !$0.isRemoved }) else {
                    throw ApplicationBackupError.changed
                }
                catalog.entries[index].removedAt = Date()
                catalog.entries[index].removalReceipt = receipt
            }
            return Self.finish(pending, outcome: .committed, receipt: receipt, reason: nil, catalog: &catalog)
        }
    }

    /// A failed pre-effect validation is definite only when the recorded
    /// endpoints show no publication or remaining staging artifact.
    @discardableResult
    package func failBeforeEffect(_ id: UUID, reason: String) async throws -> ApplicationBackupActivity {
        guard activeID == id || activeID == nil else { throw ApplicationBackupError.busy }
        defer { if activeID == id { activeID = nil } }
        guard let pending = try await catalog().pending, pending.id == id else { throw ApplicationBackupError.changed }
        guard try ApplicationBackupMutation().observe(pending) == nil else { throw ApplicationBackupError.needsReview }
        return try await change { catalog in
            guard catalog.pending == pending else { throw ApplicationBackupError.changed }
            return Self.finish(pending, outcome: .failed, receipt: nil, reason: reason, catalog: &catalog)
        }
    }

    /// The service may report an uncertain/staged effect after all I/O has
    /// returned. Keep the exact planned and verified endpoints for recovery.
    package func markNeedsReview(_ id: UUID, reason: String) async throws {
        guard activeID == id || activeID == nil else { throw ApplicationBackupError.busy }
        defer { if activeID == id { activeID = nil } }
        try await change { catalog in
            guard var pending = catalog.pending, pending.id == id else { throw ApplicationBackupError.changed }
            pending.issue = reason.isEmpty ? ApplicationBackupError.needsReview.localizedDescription : reason
            catalog.pending = pending
        }
    }

    /// Recovery observes only. A staged archive or extraction is never
    /// published again, and an ambiguous endpoint is never removed.
    @discardableResult
    package func reconcile(mutation: ApplicationBackupMutation) async throws -> ApplicationBackupActivity? {
        guard activeID == nil else { throw ApplicationBackupError.busy }
        guard let pending = try await catalog().pending else { return nil }
        let observed: ApplicationBackupEffectReceipt?
        do { observed = try mutation.observe(pending) }
        catch {
            try await markNeedsReview(pending.id, reason: error.localizedDescription)
            throw ApplicationBackupError.needsReview
        }
        if let observed { return try await commit(observed, id: pending.id) }
        return try await change { catalog in
            guard catalog.pending == pending else { throw ApplicationBackupError.changed }
            return Self.finish(pending, outcome: .failed, receipt: nil,
                               reason: "No verified completed archive effect was observed. Review before retrying.",
                               catalog: &catalog)
        }
    }

    @discardableResult
    package func archiveUnresolved(_ id: UUID) async throws -> ApplicationBackupActivity {
        guard activeID == nil else { throw ApplicationBackupError.busy }
        return try await change { catalog in
            guard let pending = catalog.pending, pending.id == id, pending.phase == .needsReview else {
                throw ApplicationBackupError.changed
            }
            return Self.finish(pending, outcome: .acknowledgedUnresolved, receipt: nil,
                               reason: "Closed after review without performing another filesystem effect.", catalog: &catalog)
        }
    }

    private static func finish(_ pending: ApplicationBackupPending, outcome: ApplicationBackupOutcome,
                               receipt: ApplicationBackupEffectReceipt?, reason: String?,
                               catalog: inout ApplicationBackupCatalog) -> ApplicationBackupActivity {
        let activity = ApplicationBackupActivity(operation: pending, outcome: outcome, finishedAt: Date(),
                                                 reason: reason, receipt: receipt)
        catalog.history.insert(activity, at: 0)
        catalog.pending = nil
        return activity
    }

    private func change<T: Sendable>(_ action: (inout ApplicationBackupCatalog) throws -> T) async throws -> T {
        let previous = try await catalog()
        var next = previous
        let result = try action(&next)
        if next != previous {
            try await cleanup.saveBackupCatalog(next, replacing: previous)
        }
        return result
    }
}

// Validate decoded receipts structurally before callers can use them as
// filesystem authority. Live paths and identities are independently checked
// by the descriptor-pinned adapter at every effect and observation.
extension ApplicationBackupCatalog {
    var isValid: Bool {
        guard retentionCount.map({ $0 > 0 }) ?? true,
              Set(entries.map(\.id)).count == entries.count, entries.allSatisfy(\.isValid),
              Set(history.map(\.id)).count == history.count, history.allSatisfy(\.isValid),
              pending?.isValid ?? true else { return false }
        if let pending {
            guard !history.contains(where: { $0.id == pending.id }),
                  !entries.contains(where: { $0.id == pending.id }) else { return false }
            switch pending.plan {
            case .create: break
            case .restore(let plan): guard entries.contains(plan.entry) else { return false }
            case .removal(let plan): guard entries.contains(plan.entry) else { return false }
            case .sourceRemoval(let plan): guard entries.contains(plan.entry) else { return false }
            }
        }
        return true
    }
}

extension ApplicationBackupRoot {
    var isValid: Bool { url.isFileURL && identity.isDirectory && !url.lastPathComponent.isEmpty }
}

extension ApplicationBackupSource {
    var isValid: Bool {
        originalURL.isFileURL && originalURL.pathExtension.lowercased() == "app" && identity.isDirectory &&
            !bundleID.isEmpty && executableURL.isFileURL && executableURL.path.hasPrefix(originalURL.path + "/") &&
            !infoIdentity.isDirectory && !executableIdentity.isDirectory &&
            infoIdentity.file.device == identity.file.device && executableIdentity.file.device == identity.file.device
    }
}

extension ApplicationBackupEntry {
    var isValid: Bool {
        guard manifest.schema == 1, manifest.source.isValid, root.isValid,
              manifest.integrity.matchesSource(manifest.source), validBackupDigest(manifestSHA256),
              directoryURL == ApplicationBackupPaths.archive(root: root, id: id),
              directoryIdentity.isDirectory, directoryIdentity.parent == root.identity.file,
              archiveURL == directoryURL.appending(component: "archive.zip"),
              manifestURL == directoryURL.appending(component: "manifest.json"),
              archiveIdentity.parent == directoryIdentity.file, !archiveIdentity.isDirectory, archiveIdentity.links == 1,
              manifestIdentity.parent == directoryIdentity.file, !manifestIdentity.isDirectory, manifestIdentity.links == 1,
              archiveIdentity.size == manifest.integrity.archiveBytes,
              (removedAt == nil) == (removalReceipt == nil) else { return false }
        return removalReceipt.map { $0.entryID == id && directoryIdentity.matchesAfterRename($0.trashedIdentity) } ?? true
    }
}

extension ApplicationBackupPlan {
    var isValid: Bool {
        switch self {
        case .create(let plan):
            return plan.source.isValid && plan.root.isValid &&
                plan.workspaceURL == ApplicationBackupPaths.workspace(parent: plan.root.url, id: plan.id) &&
                plan.destinationURL == ApplicationBackupPaths.archive(root: plan.root, id: plan.id)
        case .restore(let plan):
            return plan.entry.isValid && !plan.entry.isRemoved && plan.destinationURL.isFileURL &&
                plan.destinationURL.lastPathComponent == plan.entry.manifest.integrity.bundleName &&
                plan.destinationURL.pathExtension.lowercased() == "app" && plan.destinationParentIdentity.isDirectory &&
                plan.workspaceURL == ApplicationBackupPaths.workspace(parent: plan.destinationURL.deletingLastPathComponent(), id: plan.id)
        case .removal(let plan):
            return plan.entry.isValid && !plan.entry.isRemoved && plan.trashURL.isFileURL &&
                plan.trashDirectoryIdentity.isDirectory && plan.trashDirectoryIdentity.file.device == plan.entry.directoryIdentity.file.device &&
                plan.trashURL.lastPathComponent == ApplicationBackupPaths.trashName(plan.id)
        case .sourceRemoval(let plan):
            let source = plan.entry.manifest.source
            return plan.entry.isValid && plan.entry.isVerified && source.isHistoricalBackup && !source.hasManagedClaims &&
                source.location == .additional && plan.trashURL.isFileURL && plan.trashDirectoryIdentity.isDirectory &&
                plan.trashDirectoryIdentity.file.device == source.identity.file.device &&
                plan.trashURL.lastPathComponent == ApplicationBackupPaths.looseTrashName(plan.id)
        }
    }
}

extension ApplicationBackupPending {
    var isValid: Bool {
        guard plan.isValid else { return false }
        switch (plan, verified) {
        case (_, nil): return true
        case (.create(let plan), .create(let stage)):
            return stage.plan == plan && stage.workspace.url == plan.workspaceURL &&
                stage.workspace.identity.isDirectory && stage.workspace.identity.parent == plan.root.identity.file &&
                stage.archive.url == stage.workspace.url.appending(component: "archive.zip") &&
                stage.archive.sourceURL == plan.source.originalURL && stage.archive.sourceIdentity == plan.source.identity &&
                stage.archive.identity.parent == stage.workspace.identity.file && !stage.archive.identity.isDirectory &&
                stage.archive.identity.links == 1 && stage.archive.integrity == stage.manifest.integrity &&
                stage.manifest.schema == 1 && stage.manifest.operationID == plan.id && stage.manifest.source == plan.source &&
                stage.manifest.integrity.matchesSource(plan.source) &&
                stage.manifestIdentity.parent == stage.workspace.identity.file && !stage.manifestIdentity.isDirectory &&
                stage.manifestIdentity.links == 1 &&
                stage.archive.identity.size == stage.manifest.integrity.archiveBytes && validBackupDigest(stage.manifestSHA256)
        case (.restore(let plan), .restore(let stage)):
            return stage.plan == plan && stage.workspace.url == plan.workspaceURL &&
                stage.workspace.identity.isDirectory && stage.workspace.identity.parent == plan.destinationParentIdentity.file &&
                stage.extracted.url == stage.workspace.url.appending(component: plan.entry.manifest.integrity.bundleName, directoryHint: .isDirectory) &&
                stage.extracted.identity.parent == stage.workspace.identity.file && stage.extracted.identity.isDirectory &&
                stage.extracted.integrity == plan.entry.manifest.integrity
        default:
            return false
        }
    }
}

extension ApplicationBackupEffectReceipt {
    func matches(_ pending: ApplicationBackupPending) -> Bool {
        switch (self, pending.plan, pending.verified) {
        case (.created(let entry), .create(let plan), .create(let verified)):
            return entry.isValid && !entry.isRemoved && entry.id == plan.id && entry.root == plan.root &&
                entry.manifest == verified.manifest && entry.directoryURL == plan.destinationURL &&
                verified.workspace.identity.matchesAfterRename(entry.directoryIdentity) &&
                entry.archiveIdentity == verified.archive.identity && entry.manifestIdentity == verified.manifestIdentity &&
                entry.manifestSHA256 == verified.manifestSHA256
        case (.restored(let receipt), .restore(let plan), .restore(let verified)):
            return receipt.planID == plan.id && receipt.entryID == plan.entry.id &&
                receipt.destinationURL == plan.destinationURL &&
                verified.extracted.identity.matchesAfterRename(receipt.restoredIdentity) &&
                receipt.restoredIdentity.parent == plan.destinationParentIdentity.file
        case (.removed(let receipt), .removal(let plan), nil):
            return receipt.planID == plan.id && receipt.entryID == plan.entry.id && receipt.trashURL == plan.trashURL &&
                plan.entry.directoryIdentity.matchesAfterRename(receipt.trashedIdentity) &&
                receipt.trashedIdentity.parent == plan.trashDirectoryIdentity.file
        case (.sourceRemoved(let receipt), .sourceRemoval(let plan), nil):
            let source = plan.entry.manifest.source
            return receipt.planID == plan.id && receipt.entryID == plan.entry.id &&
                receipt.originalURL == source.originalURL && receipt.originalIdentity == source.identity &&
                receipt.trashURL == plan.trashURL && receipt.trashDirectoryIdentity == plan.trashDirectoryIdentity &&
                source.identity.matchesAfterRename(receipt.trashedIdentity) &&
                receipt.trashedIdentity.parent == plan.trashDirectoryIdentity.file
        default:
            return false
        }
    }
}

extension ApplicationBackupActivity {
    var isValid: Bool {
        guard operation.isValid else { return false }
        switch outcome {
        case .committed: return receipt?.matches(operation) == true
        case .failed: return receipt == nil
        case .acknowledgedUnresolved: return receipt == nil && operation.phase == .needsReview
        }
    }
}

private func validBackupDigest(_ value: String) -> Bool {
    value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}

private extension ApplicationArchiveIntegrity {
    func matchesSource(_ source: ApplicationBackupSource) -> Bool {
        bundleName == source.originalURL.lastPathComponent && archiveBytes > 0 &&
            validBackupDigest(archiveSHA256) && bundleFingerprint.schema == 1 &&
            validBackupDigest(bundleFingerprint.digest) && bundleFingerprint.entryCount > 0 &&
            bundleFingerprint.regularBytes >= 0 && bundleFingerprint.attributeBytes >= 0
    }
}
