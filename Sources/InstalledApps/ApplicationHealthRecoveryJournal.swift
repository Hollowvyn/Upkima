import Foundation

/// A durable Health intent before any recovery effect. The actual move is
/// called within the session's Health approval actor by the service so
/// approval revocation cannot interleave with the final synchronous rename.
package actor ApplicationHealthRecoveryJournal {
    private let cleanup: ApplicationCleanupJournal
    private var activeID: UUID?
    private var awaitingEffect = false

    package init(cleanup: ApplicationCleanupJournal) { self.cleanup = cleanup }

    package func catalog() async throws -> ApplicationHealthCatalog { try await cleanup.healthCatalog() }

    package func begin(_ plan: ApplicationHealthRecoveryPlan, confirmedOriginalLocation: Bool) async throws {
        guard confirmedOriginalLocation else { throw ApplicationHealthRecoveryError.confirmationRequired }
        guard plan.isValid else { throw ApplicationHealthRecoveryError.invalidRecord }
        guard activeID == nil, !awaitingEffect else { throw ApplicationHealthRecoveryError.busy }
        activeID = plan.id
        do {
            try await change { catalog in
                guard catalog.pending == nil, !catalog.history.contains(where: { $0.id == plan.id }) else {
                    throw ApplicationHealthRecoveryError.busy
                }
                catalog.pending = ApplicationHealthRecoveryPending(plan: plan, confirmedOriginalLocation: true,
                                                                   startedAt: Date())
            }
        } catch {
            activeID = nil
            throw error
        }
    }

    /// The service's callback renews exact application, approved scope,
    /// exclusive ownership, quiescence and current protection evidence and
    /// invokes the synchronous pinned mutation while its scope is held.
    @discardableResult
    package func perform(_ plan: ApplicationHealthRecoveryPlan, mutation: ApplicationHealthRecoveryMutation,
                         validateAndMove: @escaping @Sendable () async throws -> ApplicationHealthRecoveryReceipt)
    async throws -> ApplicationHealthRecoveryActivity {
        guard activeID == plan.id, !awaitingEffect else { throw ApplicationHealthRecoveryError.busy }
        awaitingEffect = true
        defer {
            awaitingEffect = false
            activeID = nil
        }
        let pending = try await requirePending(plan.id)
        guard pending.plan == plan, pending.phase == .prepared else { throw ApplicationHealthRecoveryError.changed }
        let receipt: ApplicationHealthRecoveryReceipt
        do {
            try await cleanup.verifyHealthIntent(plan)
            try Task.checkCancellation()
            receipt = try await validateAndMove()
        } catch let effectError {
            // A callback can fail before the move or after an uncertain
            // effect. Never replay it or fabricate a successful receipt.
            let observed: ApplicationHealthRecoveryReceipt?
            do { observed = try mutation.observe(plan) }
            catch {
                try await noteUncertain(plan.id, reason: error.localizedDescription)
                throw ApplicationHealthRecoveryError.needsReview
            }
            if let observed {
                return try await finish(pending, outcome: .restored, receipt: observed, reason: nil)
            }
            _ = try await finish(pending, outcome: .failed, receipt: nil, reason: effectError.localizedDescription)
            throw effectError
        }
        guard receipt.matches(plan) else {
            try await noteUncertain(plan.id, reason: ApplicationHealthRecoveryError.changed.localizedDescription)
            throw ApplicationHealthRecoveryError.needsReview
        }
        // Independently observe the exact reported result before committing
        // any success. A failed save leaves the prepared intent durable.
        do {
            guard try mutation.observe(plan) == receipt else { throw ApplicationHealthRecoveryError.needsReview }
        } catch {
            try await noteUncertain(plan.id, reason: error.localizedDescription)
            throw ApplicationHealthRecoveryError.needsReview
        }
        return try await finish(pending, outcome: .restored, receipt: receipt, reason: nil)
    }

    /// A caller that fails before invoking the effect may record a definite
    /// failure only after the exact planned endpoints show no completed
    /// move. This also releases the live reservation after a cancellation.
    @discardableResult
    package func failBeforeEffect(_ id: UUID, mutation: ApplicationHealthRecoveryMutation,
                                  reason: String) async throws -> ApplicationHealthRecoveryActivity {
        guard activeID == id, !awaitingEffect else { throw ApplicationHealthRecoveryError.busy }
        defer { activeID = nil }
        let pending = try await requirePending(id)
        do {
            if let observed = try mutation.observe(pending.plan) {
                return try await finish(pending, outcome: .restored, receipt: observed, reason: nil)
            }
        } catch {
            try await noteUncertain(id, reason: error.localizedDescription)
            throw ApplicationHealthRecoveryError.needsReview
        }
        return try await finish(pending, outcome: .failed, receipt: nil, reason: reason)
    }

    /// A restarted journal may only inspect the exact previously authorized
    /// endpoints recorded in its pending intent. No session scope is granted
    /// anew and no restoration effect is attempted.
    @discardableResult
    package func reconcile(mutation: ApplicationHealthRecoveryMutation) async throws -> ApplicationHealthRecoveryActivity? {
        guard activeID == nil, !awaitingEffect else { throw ApplicationHealthRecoveryError.busy }
        guard let pending = try await catalog().pending else { return nil }
        awaitingEffect = true
        defer { awaitingEffect = false }
        let observed: ApplicationHealthRecoveryReceipt?
        do { observed = try mutation.observe(pending.plan) }
        catch {
            try await noteUncertain(pending.id, reason: error.localizedDescription)
            throw ApplicationHealthRecoveryError.needsReview
        }
        if let observed {
            return try await finish(pending, outcome: .restored, receipt: observed, reason: nil)
        }
        return try await finish(pending, outcome: .failed, receipt: nil,
                                reason: "No completed restoration was observed. Scan and review again before retrying.")
    }

    package func markNeedsReview(_ id: UUID, reason: String) async throws {
        guard activeID == nil, !awaitingEffect else { throw ApplicationHealthRecoveryError.busy }
        try await noteUncertain(id, reason: reason)
    }

    @discardableResult
    package func archiveUnresolved(activityID: UUID) async throws -> ApplicationHealthRecoveryActivity {
        guard activeID == nil, !awaitingEffect else { throw ApplicationHealthRecoveryError.busy }
        let pending = try await requirePending(activityID)
        guard pending.phase == .needsReview else { throw ApplicationHealthRecoveryError.changed }
        return try await finish(pending, outcome: .acknowledgedUnresolved, receipt: nil,
                                reason: "Closed after review without performing another restoration.")
    }

    private func requirePending(_ id: UUID) async throws -> ApplicationHealthRecoveryPending {
        guard let pending = try await catalog().pending, pending.id == id else {
            throw ApplicationHealthRecoveryError.changed
        }
        return pending
    }

    private func noteUncertain(_ id: UUID, reason: String) async throws {
        try await change { catalog in
            guard var pending = catalog.pending, pending.id == id else { throw ApplicationHealthRecoveryError.changed }
            pending.issue = reason.isEmpty ? ApplicationHealthRecoveryError.needsReview.localizedDescription : reason
            catalog.pending = pending
        }
    }

    private func finish(_ pending: ApplicationHealthRecoveryPending, outcome: ApplicationHealthRecoveryOutcome,
                        receipt: ApplicationHealthRecoveryReceipt?, reason: String?) async throws -> ApplicationHealthRecoveryActivity {
        let previous = try await catalog()
        guard previous.pending == pending else { throw ApplicationHealthRecoveryError.changed }
        var next = previous
        let activity = ApplicationHealthRecoveryActivity(plan: pending.plan, confirmedOriginalLocation: pending.confirmedOriginalLocation,
            startedAt: pending.startedAt, finishedAt: Date(), outcome: outcome, reason: reason, receipt: receipt)
        next.history.insert(activity, at: 0)
        next.pending = nil
        try await cleanup.saveHealthCatalog(next, replacing: previous, restored: receipt)
        return activity
    }

    private func change(_ action: (inout ApplicationHealthCatalog) throws -> Void) async throws {
        let previous = try await catalog()
        var next = previous
        try action(&next)
        if next != previous {
            try await cleanup.saveHealthCatalog(next, replacing: previous)
        }
    }
}

// Decode-time structural checks are independent of live filesystem access.
extension ApplicationHealthCatalog {
    var isValid: Bool {
        guard history.allSatisfy(\.isValid), Set(history.map(\.id)).count == history.count else { return false }
        guard let pending else { return true }
        return pending.plan.isValid && pending.confirmedOriginalLocation && !history.contains { $0.id == pending.id }
    }
}

extension ApplicationHealthRecoveryTarget {
    var isValid: Bool {
        url.isFileURL && url.pathExtension.lowercased() == "app" &&
            ApplicationDataDiscovery.validIdentifier(bundleID) &&
            bundleIdentity.isDirectory && bundleIdentity.file == identity &&
            !infoIdentity.isDirectory && !executableIdentity.isDirectory &&
            infoIdentity.file.device == identity.device && executableIdentity.file.device == identity.device &&
            HealthRecoveryPath.contains(url, executableURL) &&
            location != .system && location != .runningOutsideRoots &&
            !["local.folderrules.app", "local.folderrules.debug.app"].contains(bundleID.lowercased())
    }
}

extension ApplicationHealthRecoveryPlan {
    var isValid: Bool {
        isValidLocationAndEvidence &&
            (kind.isDirectory ? directoryFingerprint.map(validHealthFingerprint) == true : directoryFingerprint == nil)
    }

    var isValidLocationAndEvidence: Bool {
        guard target.isValid, library.isFileURL, library.lastPathComponent.lowercased() == "library",
              libraryIdentity.isDirectory, destinationParentIdentity.isDirectory,
              destinationParentIdentity.parent == libraryIdentity.file,
              HealthRecoveryPath.same(destinationURL.deletingLastPathComponent(), library.appending(component: kind.parentName)),
              destinationURL.lastPathComponent == kind.leaf(bundleID: target.bundleID),
              HealthRecoveryPath.same(sourceURL.deletingLastPathComponent(), trashRoot),
              trashRootIdentity.isDirectory, sourceIdentity.parent == trashRootIdentity.file,
              sourceIdentity.isDirectory == kind.isDirectory, sourceIdentity.file.device == sourceIdentity.parent.device,
              sourceIdentity.file.device == destinationParentIdentity.file.device,
              kind.isDirectory || sourceIdentity.links == 1 else {
            return false
        }
        switch evidence {
        case .applicationActivity(_, let candidateID, let receipt):
            guard let moved = receipt.resultingIdentity else { return false }
            return candidateID == receipt.originalURL.path &&
                HealthRecoveryPath.same(receipt.originalURL, destinationURL) && HealthRecoveryPath.same(receipt.trashURL, sourceURL) &&
                receipt.category == (kind.isDirectory ? .applicationSupport : .preferences) &&
                receipt.originalIdentity.file == sourceIdentity.file &&
                receipt.originalIdentity.parent == destinationParentIdentity.file &&
                receipt.trashDirectoryIdentity.file == trashRootIdentity.file &&
                moved.matchesHealthSourceLocation(sourceIdentity)
        case .folderActivity(let receipt):
            return kind == .preferencesFile && HealthRecoveryPath.same(receipt.originalURL, destinationURL) &&
                HealthRecoveryPath.same(receipt.trashURL, sourceURL) && receipt.fileIdentity == sourceIdentity.file &&
                receipt.originalParentIdentity == destinationParentIdentity.file &&
                receipt.trashRootIdentity == trashRootIdentity.file
        case .directApplicationOpenFiles(let processIDs, let paths):
            return !processIDs.isEmpty && processIDs.allSatisfy { $0 > 0 } && Set(processIDs).count == processIDs.count &&
                !paths.isEmpty && sourceURL.lastPathComponent == destinationURL.lastPathComponent &&
                paths.allSatisfy { path in
                    kind.isDirectory ? HealthRecoveryPath.contains(sourceURL, path) : HealthRecoveryPath.same(path, sourceURL)
                }
        }
    }
}

extension ApplicationHealthRecoveryReceipt {
    func matches(_ plan: ApplicationHealthRecoveryPlan) -> Bool {
        planID == plan.id && sourceURL == plan.sourceURL && destinationURL == plan.destinationURL &&
            sourceIdentity == plan.sourceIdentity && directoryFingerprint == plan.directoryFingerprint &&
            sourceIdentity.matchesAfterRename(restoredIdentity) &&
            restoredIdentity.parent == plan.destinationParentIdentity.file &&
            restoredIdentity.parentMode == plan.destinationParentIdentity.mode &&
            restoredIdentity.parentOwner == plan.destinationParentIdentity.owner &&
            restoredIdentity.parentGroup == plan.destinationParentIdentity.group
    }
}

private extension ApplicationHealthRecoveryActivity {
    var isValid: Bool {
        guard plan.isValid, confirmedOriginalLocation else { return false }
        switch outcome {
        case .restored: return receipt?.matches(plan) == true
        case .failed, .acknowledgedUnresolved: return receipt == nil
        }
    }
}

private func validHealthFingerprint(_ value: String) -> Bool {
    value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}

/// Keep decoded evidence independent of live filesystem access. Only the
/// known macOS root aliases can differ in a recorded path spelling. The
/// descriptor adapter verifies their actual physical identities before use.
private enum HealthRecoveryPath {
    private static func components(_ url: URL) -> [String]? {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0) else { return nil }
        var parts = url.path.split(separator: "/").map(String.init)
        guard let first = parts.first, parts.allSatisfy({ $0 != "." && $0 != ".." }) else { return nil }
        if ["var", "tmp", "etc"].contains(first) { parts.insert("private", at: 0) }
        return parts
    }

    static func same(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let left = components(lhs), let right = components(rhs) else { return false }
        return left == right
    }

    static func contains(_ parent: URL, _ child: URL) -> Bool {
        guard let root = components(parent), let path = components(child) else { return false }
        return path.count > root.count && path.starts(with: root)
    }
}
