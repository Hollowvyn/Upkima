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
    package var smartDeleteEnabled = false
    package var approvedTrashRoots: [URL] = []

    package init() {}
}

package enum ApplicationCleanupKind: String, Codable, Equatable, Sendable {
    case uninstall, duplicate, leftovers, restore
}

package enum ApplicationCleanupItemStatus: String, Codable, Equatable, Sendable {
    case selected, prepared, moved, removed, failed, skipped, needsReview, restored
}

package enum ApplicationCleanupStatus: String, Equatable, Sendable {
    case inProgress, completed, partial, failed, needsReview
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

    init(_ target: InstalledApplication) {
        url = target.url
        bundleID = target.bundleID
        name = target.name
        version = target.version
        build = target.build
        identity = target.identity
        source = target.source
        helperBundleIDs = target.helperBundleIDs
        signingTeam = target.signingTeam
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

    package init() {}
}

package enum ApplicationCleanupJournalError: LocalizedError, Equatable, Sendable {
    case busy, changed, invalidSelection, invalidRecord, needsReview, smartDeleteRevoked

    package var errorDescription: String? {
        switch self {
        case .busy: "An application operation is still in progress."
        case .changed: "The recorded application selection changed. Review again."
        case .invalidSelection: "Review and select distinct, authorized application items first."
        case .invalidRecord: "The saved application-management record could not be verified. Keep the existing record for recovery."
        case .needsReview: "An interrupted application operation needs review before another removal can start."
        case .smartDeleteRevoked: "SmartDelete or its approved Trash location is no longer enabled. No further items were moved."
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

    package func updatePreferences(_ preferences: ApplicationCleanerPreferences) throws {
        try change { record in
            // Presentation preferences may change while a batch is active;
            // changes to its authorization and discovery policy must wait.
            if record.pending != nil {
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
                guard available == preferences else { throw ApplicationCleanupJournalError.busy }
            }
            record.preferences = preferences
        }
    }

    @discardableResult
    package func begin(target: InstalledApplication, kind: ApplicationCleanupKind,
                       candidates: [ApplicationDataCandidate]) throws -> UUID {
        guard !awaitingEffect else { throw ApplicationCleanupJournalError.busy }
        guard kind != .restore, !candidates.isEmpty, candidates.count <= 1_000,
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
            guard record.pending == nil else { throw ApplicationCleanupJournalError.needsReview }
            let batch = ApplicationCleanupActivity(target: ApplicationCleanupTarget(target), kind: kind, candidates: candidates)
            record.pending = batch
            return batch.id
        }
    }

    /// Stage an exact Trash receipt before waiting for the caller's fresh
    /// inventory and running-process validation. A failed validation has no
    /// filesystem effect and can be recorded as a definite failure.
    package func move(candidate: ApplicationDataCandidate, batchID: UUID, mutation: ApplicationTrashMutation,
                      userProtectedDirectories: [String] = [], smartDeleteTrashRoot: URL? = nil,
                      validate: @escaping @Sendable () async throws -> Void = {}) async throws -> ApplicationTrashReceipt {
        guard !awaitingEffect else { throw ApplicationCleanupJournalError.busy }
        let prepared = try mutation.prepare(candidate, userProtectedDirectories: userProtectedDirectories)
        let kind = try stage(candidate, batchID: batchID, receipt: prepared)
        awaitingEffect = true
        defer { awaitingEffect = false }
        do {
            try await validate()
            if kind == .leftovers { try verifySmartDeleteApproval(batchID: batchID, root: smartDeleteTrashRoot) }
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
            guard record.pending == nil else { throw ApplicationCleanupJournalError.needsReview }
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
        do { try await validate() }
        catch {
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
        guard record.version == 1, record.history.count <= Self.historyLimit,
              record.history.allSatisfy(Self.validArchivedActivity),
              record.pending?.finishedAt == nil,
              record.pending?.acknowledgedUnresolved != true,
              record.pending.map({ $0.items.filter(\.unresolved).count <= 1 }) ?? true,
              Set(record.history.map(\.id)).count == record.history.count,
              !record.history.contains(where: { $0.id == record.pending?.id }) else {
            throw ApplicationCleanupJournalError.invalidRecord
        }
        let activities = record.history + (record.pending.map { [$0] } ?? [])
        guard activities.allSatisfy({ !$0.items.isEmpty && Set($0.items.map(\.id)).count == $0.items.count }) else {
            throw ApplicationCleanupJournalError.invalidRecord
        }
        return (data, record)
    }

    private static func validArchivedActivity(_ activity: ApplicationCleanupActivity) -> Bool {
        guard activity.finishedAt != nil,
              !activity.items.contains(where: { $0.status == .prepared || $0.status == .selected }) else { return false }
        let uncertain = activity.items.contains(where: { $0.status == .needsReview })
        return uncertain == (activity.acknowledgedUnresolved == true)
    }
}
