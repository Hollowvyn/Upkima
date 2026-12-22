import Foundation
import RuleCore

/// Only accepted automatic candidates can be evaluated on restart. A name alone
/// is never sufficient authority to act, even under an active watch.
struct WatchQueue: Codable, Sendable, Equatable {
    struct Candidate: Codable, Sendable, Equatable {
        let id: UUID
        let observation: Snapshot
        let revision: UInt64
    }
    var generation = UUID()
    var revision: UInt64 = 0
    var candidates: [String: Candidate] = [:]
}

package struct WorkLedger: Codable, Sendable, Equatable {
    var queues: [UUID: WatchQueue] = [:]
    var revisions: [UUID: UInt64] = [:]
    var quarantined: [UUID: Data] = [:]
}

package struct FolderRepository: RuleRepository, ActivityReading {
    package let records: any RecordStore
    package init(_ records: any RecordStore) { self.records = records }

    package func load() throws -> Configuration { try records.read().configuration }
    package func history() throws -> [Activity] { try records.read().history }

    package func activity(in folder: UUID, before cursor: UUID? = nil, limit: Int = 50) throws -> [Activity] {
        let rows = try history()
        var start = 0
        if let cursor {
            guard let index = rows.firstIndex(where: { $0.id == cursor }) else { return [] }
            start = index + 1
        }
        return Array(rows[start...].lazy.filter { $0.folderID == folder }.prefix(max(0, limit)))
    }

    package func clearHistory() throws {
        try records.transaction {
            guard $0.intent == nil else { throw StorageError("Wait for the current file operation to finish.") }
            $0.history.removeAll()
        }
    }

    package func commit(_ next: Configuration, replacing previous: Configuration) throws {
        try records.transaction { state in
            guard state.configuration == previous else { throw StorageError("Settings changed. Review the latest rules.") }
            guard next != previous else { return }
            guard next.folders != previous.folders else {
                state.configuration = next
                return
            }
            var ledger = state.work ?? WorkLedger()
            let pending = try FileIntent.read(state)?.entry.folderID
            for old in previous.folders {
                let new = next.folders.first { $0.id == old.id }
                guard new != old else { continue }
                guard old.id != pending else { throw StorageError("Wait for this folder’s current operation to finish.") }
                let sameRoot = new?.hasSameSelection(as: old) == true
                state.checkpoints.removeAll { $0.folderID == old.id }
                state.exclusions.removeAll {
                    $0.folderID == old.id && (!sameRoot || (!$0.restored && new?.rules != old.rules))
                }
                if !sameRoot || new?.watching != true || new?.includeExisting != old.includeExisting {
                    ledger.queues[old.id] = nil
                }
                if new == nil { ledger.revisions[old.id] = nil }
            }
            for folder in next.folders where !previous.folders.contains(folder) {
                ledger.revisions[folder.id, default: 0] += 1
                if folder.watching {
                    ledger.queues[folder.id, default: WatchQueue()].revision = ledger.revisions[folder.id]!
                }
            }
            state.configuration = next
            state.work = ledger
        }
    }

    package func revision(_ id: UUID) throws -> UInt64 {
        try records.read().work?.revisions[id] ?? 0
    }

    package func saveCheckpoints(_ checkpoints: [WatchBaseline]) throws {
        try records.transaction { state in
            let allowed = Set(state.configuration.folders.filter { $0.watching && $0.includeExisting != true }.map(\.id))
            state.checkpoints = checkpoints.filter { allowed.contains($0.folderID) }
        }
    }

    func queue(for folder: UUID) throws -> WatchQueue? {
        try records.read().work?.queues[folder]
    }

    package func pending(in folder: UUID) throws -> [String: Snapshot] {
        try queue(for: folder)?.candidates.mapValues(\.observation) ?? [:]
    }

    /// A checkpoint is retired in the same save as the work it produced.
    package func admit(_ ready: [String: Snapshot], in folder: WatchedFolder,
                       consuming checkpoint: WatchBaseline? = nil, removing stale: Set<String> = []) throws {
        try records.transaction { state in
            guard folder.watching, state.configuration.folders.contains(folder) else {
                throw StorageError("The watch changed before delivery.")
            }
            if let checkpoint {
                guard state.checkpoints.contains(checkpoint), checkpoint.folderID == folder.id else {
                    throw StorageError("This watch checkpoint was already consumed.")
                }
                state.checkpoints.removeAll { $0.folderID == folder.id }
            }
            var ledger = state.work ?? WorkLedger()
            var queue = ledger.queues[folder.id] ?? WatchQueue()
            for name in stale { queue.candidates[name] = nil }
            let exclusions = Dictionary(grouping: state.exclusions.filter { $0.folderID == folder.id }, by: \.filename)
            for (name, file) in ready {
                guard !(exclusions[name]?.contains { $0.matches(file) } ?? false) else { continue }
                if queue.candidates[name]?.observation != file {
                    queue.candidates[name] = .init(id: UUID(), observation: file, revision: queue.revision)
                }
            }
            guard queue.candidates.count <= 10_000 else {
                throw StorageError("Too many pending files. Review this folder in Preview.")
            }
            ledger.queues[folder.id] = queue
            state.work = ledger
        }
    }

    // Remove only the delivery that was actually evaluated. A replacement at
    // the same name may already have acquired a different candidate ID.
    func retire(_ items: [String: WatchQueue.Candidate], in folder: UUID) throws {
        guard !items.isEmpty else { return }
        try records.transaction { state in
            var ledger = state.work ?? WorkLedger()
            for (name, candidate) in items where ledger.queues[folder]?.candidates[name]?.id == candidate.id {
                ledger.queues[folder]?.candidates[name] = nil
            }
            state.work = ledger
        }
    }

    /// These entries suppress replay of a manual batch tail even in a folder
    /// configured to process existing files. They cannot authorize an effect.
    package func protectManualBatch(_ plans: [Plan], in folder: WatchedFolder) throws {
        guard folder.watching, !plans.isEmpty else { return }
        try records.transaction { state in
            guard state.configuration.folders.contains(folder),
                  plans.allSatisfy({ $0.folderID == folder.id }) else {
                throw StorageError("Preview the current folder again.")
            }
            var ledger = state.work ?? WorkLedger()
            let names = Set(plans.map { $0.source.lastPathComponent })
            state.exclusions.removeAll { $0.folderID == folder.id && names.contains($0.filename) }
            for plan in plans {
                let name = plan.source.lastPathComponent
                state.exclusions.append(WatchExclusion(folderID: folder.id, filename: name,
                                                        restored: true, fingerprint: plan.original))
                ledger.queues[folder.id]?.candidates[name] = nil
            }
            state.work = ledger
        }
    }
}
