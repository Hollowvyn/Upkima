import Foundation
import RuleCore

/// Only accepted automatic candidates can be evaluated on restart. A name alone
/// is never sufficient authority to act, even under an active watch.
package struct WatchQueue: Codable, Sendable, Equatable {
    package struct Candidate: Codable, Sendable, Equatable {
        let id: UUID
        let observation: Snapshot
        var retry: MoveRetry?
    }
    var generation = UUID()
    var revision: UInt64 = 0
    package static let pageSize = 128
    package static let limit = 10_000
    package var pages: [[String: Candidate]] = []

    var count: Int { pages.reduce(0) { $0 + $1.count } }

    subscript(name: String) -> Candidate? {
        get {
            for page in pages {
                if let candidate = page[name] { return candidate }
            }
            return nil
        }
        set {
            if let index = pages.firstIndex(where: { $0[name] != nil }) {
                pages[index][name] = newValue
                while pages.last?.isEmpty == true { pages.removeLast() }
            } else if let newValue {
                if let index = pages.firstIndex(where: { $0.count < Self.pageSize }) {
                    pages[index][name] = newValue
                } else {
                    pages.append([name: newValue])
                }
            }
        }
    }

    func candidates(named names: Set<String>) -> [String: Candidate] {
        Dictionary(uniqueKeysWithValues: names.compactMap { name in self[name].map { (name, $0) } })
    }

    private enum CodingKeys: String, CodingKey { case generation, revision, candidates, pages }

    init() {}

    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        generation = try values.decode(UUID.self, forKey: .generation)
        revision = try values.decode(UInt64.self, forKey: .revision)
        pages = try values.decodeIfPresent([[String: Candidate]].self, forKey: .pages) ?? []
        if let candidates = try values.decodeIfPresent([String: Candidate].self, forKey: .candidates) {
            for (name, candidate) in candidates { self[name] = candidate }
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(generation, forKey: .generation)
        try values.encode(revision, forKey: .revision)
        if !pages.isEmpty { try values.encode(pages, forKey: .pages) }
    }
}

package struct WorkLedger: Codable, Sendable, Equatable {
    package var queues: [UUID: WatchQueue] = [:]
    var revisions: [UUID: UInt64] = [:]
    var archives: [UUID: ArchiveMember]?
}

struct WatchCapacityExceeded: LocalizedError {
    var errorDescription: String? { "Too many pending files. Review this folder in Preview." }
}

/// The folder repository does not interpret application-management
/// receipts. It needs only their authenticated pending markers when a
/// settings change would alter a live application's protection authority.
private struct ApplicationMutationHeader: Decodable {
    private struct Pending: Decodable {
        private enum CodingKeys: String, CodingKey { case id }
        init(from decoder: any Decoder) throws {
            _ = try decoder.container(keyedBy: CodingKeys.self)
        }
    }

    private struct Catalog: Decodable { let pending: Pending? }
    private let version: Int
    private let pending: Pending?
    private let backups: Catalog?
    private let health: Catalog?

    static func isPending(_ data: Data?) throws -> Bool {
        guard let data else { return false }
        do {
            let header = try JSONDecoder().decode(Self.self, from: data)
            guard (1...3).contains(header.version) else {
                throw StorageError("The application operation record could not be verified.")
            }
            return header.pending != nil || header.backups?.pending != nil || header.health?.pending != nil
        } catch {
            throw StorageError("Review the application operation record before changing protected directories.")
        }
    }
}

package struct FolderRepository: Sendable {
    package let records: any RecordStore
    package init(_ records: any RecordStore) { self.records = records }

    package func load() throws -> Configuration { try records.read().configuration }
    package func history() throws -> [Activity] { try records.read().history }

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
            try next.validateBackupLocations()
            guard Set(previous.applicationBackupProtectedRoots).isSubset(of: Set(next.applicationBackupProtectedRoots)) else {
                throw StorageError("Existing application backup directories must stay protected.")
            }
            guard next.effectiveProtectedDirectoryPaths == previous.effectiveProtectedDirectoryPaths || state.intent == nil else {
                throw StorageError("Wait for the current file operation before changing protected directories.")
            }
            if next.protectedDirectoryPaths != previous.protectedDirectoryPaths ||
                next.applicationBackupLocations != previous.applicationBackupLocations {
                guard try !ApplicationMutationHeader.isPending(state.applicationManagement) else {
                    throw StorageError("Review the interrupted application operation before changing protected directories.")
                }
            }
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
                if !sameRoot { ledger.archives = ledger.archives?.filter { $0.value.folderID != old.id } }
                state.checkpoints.removeAll { $0.folderID == old.id }
                // Appending disabled copies must not make a failed move eligible on restart.
                let enabledRulesChanged = new?.rules.filter(\.enabled) != old.rules.filter(\.enabled)
                state.exclusions.removeAll {
                    $0.folderID == old.id && (!sameRoot || (!$0.restored && enabledRulesChanged))
                }
                if enabledRulesChanged, var queue = ledger.queues[old.id] {
                    for index in queue.pages.indices {
                        for name in queue.pages[index].keys where queue.pages[index][name]?.retry != nil {
                            queue.pages[index][name]?.retry = nil
                        }
                    }
                    ledger.queues[old.id] = queue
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

    package func saveWaitingCheckpoint(_ checkpoint: WatchBaseline) throws {
        try records.transaction { state in
            state.checkpoints.removeAll { $0.folderID == checkpoint.folderID }
            state.checkpoints.append(checkpoint)
        }
    }

    package func checkpoint(for id: UUID) throws -> WatchBaseline? {
        try records.read().checkpoints.first { $0.folderID == id }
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
        var pending: [String: Snapshot] = [:]
        for page in try queue(for: folder)?.pages ?? [] {
            for (name, candidate) in page { pending[name] = candidate.observation }
        }
        return pending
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
            for name in stale { queue[name] = nil }
            let exclusions = Dictionary(grouping: state.exclusions.filter { $0.folderID == folder.id }, by: \.filename)
            for (name, file) in ready {
                guard !(exclusions[name]?.contains { $0.matches(file) } ?? false) else { continue }
                if queue[name]?.observation != file {
                    queue[name] = .init(id: UUID(), observation: file)
                }
            }
            guard queue.count <= WatchQueue.limit else {
                throw WatchCapacityExceeded()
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
            for (name, candidate) in items where ledger.queues[folder]?[name]?.id == candidate.id {
                ledger.queues[folder]?[name] = nil
            }
            state.work = ledger
        }
    }

    /// These entries suppress replay of a manual batch tail even in a folder
    /// configured to process existing files. They cannot authorize an effect.
    package func protectManualBatch(_ plans: [Plan], in folder: WatchedFolder) throws {
        let plans = plans.filter { $0.archiveSource == nil }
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
                ledger.queues[folder.id]?[name] = nil
            }
            state.work = ledger
        }
    }
}
