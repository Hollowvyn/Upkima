import CryptoKit
import Foundation
import RuleApplication
import RuleCore
import SwiftData

enum LocalStoreSchema: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    static var models: [any PersistentModel.Type] { [Record.self] }

    @Model
    final class Record {
        var kind: String
        var ordinal: Int
        var payload: Data

        init(kind: RecordKind, ordinal: Int = 0, payload: Data, recordName: String? = nil) {
            self.kind = recordName ?? kind.rawValue
            self.ordinal = ordinal
            self.payload = payload
        }
    }
}

enum LocalStoreMigrations: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [LocalStoreSchema.self] }
    static var stages: [MigrationStage] { [] }
}

/// The caller confines this context, its model objects and the snapshot to the store queue.
final class SwiftDataStore {
    private typealias Row = LocalStoreSchema.Record

    private struct Manifest: Codable {
        let generation: UUID
        let records: [String: Data]
        let activity: Data
    }

    private let context: ModelContext
    private let codec: StoreCodec
    private let generation: UUID
    private var rows: [String: Row] = [:]
    private var hasInlineWork = false
    private var recordDigests: [String: Data] = [:]
    private var activityRows: [Row] = []
    private var activityDigests: [Data] = []
    private var activityDigest = activityHash([])
    private var nextOrdinal = 1
    private(set) var records = StoreRecords()
    private(set) var identity: UUID?

    init(url: URL, generation: UUID, codec: StoreCodec) throws {
        self.codec = codec
        self.generation = generation
        let schema = Schema(versionedSchema: LocalStoreSchema.self)
        let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, migrationPlan: LocalStoreMigrations.self, configurations: [config])
        context = ModelContext(container)
        context.autosaveEnabled = false
        do {
            try load()
        } catch {
            throw StorageError("The saved Upkima store could not be verified. Check the database backup and matching Keychain entry.")
        }
    }

    private func load() throws {
        var fetch = FetchDescriptor<Row>(sortBy: [SortDescriptor(\Row.ordinal, order: .reverse)])
        fetch.includePendingChanges = false
        for row in try context.fetch(fetch) {
            let kind = RecordKind(rawValue: row.kind)
            guard (kind != nil && kind != .workPage) || row.kind.hasPrefix(Self.workPagePrefix) else {
                throw StorageError("Unrecognized Upkima record type.")
            }
            if kind == .activity {
                guard row.ordinal > 0, activityRows.last.map({ $0.ordinal > row.ordinal }) ?? true else {
                    throw StorageError("Upkima activity order is invalid.")
                }
                activityRows.append(row)
            } else {
                guard row.ordinal == 0, rows.updateValue(row, forKey: row.kind) == nil else {
                    throw StorageError("Upkima found duplicate local records.")
                }
            }
        }

        guard !rows.isEmpty || !activityRows.isEmpty else { return }
        guard let header = rows[RecordKind.identity.rawValue], let config = rows[RecordKind.configuration.rawValue],
              activityRows.count <= 500, activityRows.first?.ordinal != Int.max else {
            throw StorageError("The Upkima store is incomplete.")
        }
        let manifest = try codec.decode(Manifest.self, from: header.payload, kind: .identity, generation: generation)
        for (name, row) in rows where name != RecordKind.identity.rawValue {
            recordDigests[name] = Self.digest(row.payload)
        }
        activityDigests = activityRows.map { Self.digest($0.payload) }
        activityDigest = Self.activityHash(activityDigests)
        guard manifest.generation == generation, manifest.records == recordDigests, manifest.activity == activityDigest else {
            throw StorageError("Saved Upkima records are missing or have changed.")
        }
        identity = generation
        records.configuration = try codec.decode(Configuration.self, from: config.payload, kind: .configuration, generation: generation)
        records.history = try activityRows.map {
            try codec.decode(Activity.self, from: $0.payload, kind: .activity, generation: generation, ordinal: $0.ordinal)
        }
        guard Set(records.history.map(\.id)).count == records.history.count else {
            throw StorageError("The Upkima store contains duplicate Activity entries.")
        }
        records.intent = try decode(Data.self, kind: .intent)
        records.exclusions = try decode([WatchExclusion].self, kind: .exclusions) ?? []
        records.checkpoints = try decode([WatchBaseline].self, kind: .checkpoints) ?? []
        records.work = try loadWork()
        records.appUpdates = try decode(Data.self, kind: .appUpdates)
        records.applicationManagement = try decode(Data.self, kind: .applicationManagement)
        nextOrdinal = (activityRows.first?.ordinal ?? 0) + 1
    }

    func authenticate(_ codec: StoreCodec) throws {
        guard let row = rows[RecordKind.identity.rawValue],
              try codec.decode(Manifest.self, from: row.payload, kind: .identity, generation: generation).generation == identity else {
            throw StorageError("The Upkima store could not be verified.")
        }
    }

    func initialize(_ snapshot: StoreRecords) throws {
        guard self.identity == nil else { throw StorageError("The new Upkima store already contains data.") }
        try commit(snapshot)
    }

    func save(_ snapshot: StoreRecords) throws {
        if snapshot != records { try commit(snapshot) }
    }

    private func decode<T: Decodable>(_ type: T.Type, kind: RecordKind) throws -> T? {
        try rows[kind.rawValue].map { try codec.decode(type, from: $0.payload, kind: kind, generation: generation) }
    }

    private func commit(_ snapshot: StoreRecords) throws {
        var nextRows = rows
        var nextDigests = recordDigests
        do {
            if identity == nil || snapshot.configuration != records.configuration {
                try put(snapshot.configuration, kind: .configuration, in: &nextRows, digests: &nextDigests)
            }
            if snapshot.intent != records.intent {
                try put(snapshot.intent, kind: .intent, in: &nextRows, digests: &nextDigests)
            }
            if snapshot.exclusions != records.exclusions {
                try put(snapshot.exclusions.isEmpty ? nil : snapshot.exclusions, kind: .exclusions,
                        in: &nextRows, digests: &nextDigests)
            }
            if snapshot.checkpoints != records.checkpoints {
                try put(snapshot.checkpoints.isEmpty ? nil : snapshot.checkpoints, kind: .checkpoints,
                        in: &nextRows, digests: &nextDigests)
            }
            if hasInlineWork || snapshot.work != records.work {
                try saveWork(snapshot.work, in: &nextRows, digests: &nextDigests)
            }
            if snapshot.appUpdates != records.appUpdates {
                try put(snapshot.appUpdates, kind: .appUpdates, in: &nextRows, digests: &nextDigests)
            }
            if snapshot.applicationManagement != records.applicationManagement {
                try put(snapshot.applicationManagement, kind: .applicationManagement, in: &nextRows, digests: &nextDigests)
            }
            let history = try updateActivity(snapshot.history)
            let manifest = Manifest(generation: generation, records: nextDigests, activity: history.digest)
            try put(manifest, kind: .identity, in: &nextRows, digests: &nextDigests)
            try context.save()
            // Keep the cache and published snapshot aligned with the same successful commit.
            rows = nextRows
            hasInlineWork = false
            recordDigests = nextDigests
            activityRows = history.rows
            activityDigests = history.digests
            activityDigest = history.digest
            nextOrdinal = history.nextOrdinal
            records = snapshot
            identity = generation
        } catch {
            context.rollback()
            throw error
        }
    }

    private func put<T: Encodable>(_ value: T?, kind: RecordKind, in rows: inout [String: Row],
                                   digests: inout [String: Data], recordName: String? = nil) throws {
        let name = recordName ?? kind.rawValue
        guard let value else {
            if let row = rows.removeValue(forKey: name) { context.delete(row) }
            digests[name] = nil
            return
        }
        let payload = try codec.seal(value, kind: kind, generation: generation, recordName: recordName)
        if kind != .identity { digests[name] = Self.digest(payload) }
        if let row = rows[name] {
            row.payload = payload
        } else {
            let row = Row(kind: kind, payload: payload, recordName: recordName)
            context.insert(row)
            rows[name] = row
        }
    }

    private typealias WorkPage = [String: WatchQueue.Candidate]
    private static let workPagePrefix = RecordKind.workPage.rawValue + ":"
    private static let maxWorkPages = (WatchQueue.limit + WatchQueue.pageSize - 1) / WatchQueue.pageSize

    private func loadWork() throws -> WorkLedger? {
        var work = try decode(WorkLedger.self, kind: .work)
        hasInlineWork = work?.queues.values.contains { !$0.pages.isEmpty } == true
        for (name, row) in rows where name.hasPrefix(Self.workPagePrefix) {
            let address = name.dropFirst(Self.workPagePrefix.count).split(separator: ":")
            guard !hasInlineWork, address.count == 2, let id = UUID(uuidString: String(address[0])),
                  let index = Int(address[1]), (0..<Self.maxWorkPages).contains(index),
                  name == Self.workPageName(id, index), var queue = work?.queues[id] else {
                throw StorageError("The Upkima pending queue is invalid.")
            }
            let page = try codec.decode(WorkPage.self, from: row.payload, kind: .workPage,
                                        generation: generation, recordName: name)
            guard !page.isEmpty, page.count <= WatchQueue.pageSize else {
                throw StorageError("The Upkima pending queue page is invalid.")
            }
            while queue.pages.count <= index { queue.pages.append([:]) }
            queue.pages[index] = page
            work?.queues[id] = queue
        }
        for queue in work?.queues.values ?? [:].values {
            let names = queue.pages.flatMap { $0.keys }
            guard names.count <= WatchQueue.limit, Set(names).count == names.count else {
                throw StorageError("The Upkima pending queue contains invalid entries.")
            }
        }
        return work
    }

    private func saveWork(_ work: WorkLedger?, in rows: inout [String: Row], digests: inout [String: Data]) throws {
        let previous = records.work?.queues ?? [:]
        let next = work?.queues ?? [:]
        let header = Self.workHeader(work)
        if hasInlineWork || header != Self.workHeader(records.work) {
            try put(header, kind: .work, in: &rows, digests: &digests)
        }
        for id in Set(previous.keys).union(next.keys) {
            let before = hasInlineWork ? [] : previous[id]?.pages ?? []
            let after = next[id]?.pages ?? []
            guard before != after else { continue }
            for index in 0..<max(before.count, after.count) {
                let old = before.indices.contains(index) ? before[index] : [:]
                let new = after.indices.contains(index) ? after[index] : [:]
                guard new != old else { continue }
                try put(new.isEmpty ? nil : new, kind: .workPage, in: &rows, digests: &digests,
                        recordName: Self.workPageName(id, index))
            }
        }
    }

    private static func workHeader(_ work: WorkLedger?) -> WorkLedger? {
        guard var work else { return nil }
        for id in work.queues.keys { work.queues[id]?.pages = [] }
        return work
    }

    private static func workPageName(_ id: UUID, _ index: Int) -> String {
        "\(workPagePrefix)\(id.uuidString):\(index)"
    }

    private func updateActivity(_ history: [Activity]) throws -> (rows: [Row], digests: [Data], digest: Data, nextOrdinal: Int) {
        guard history != records.history else { return (activityRows, activityDigests, activityDigest, nextOrdinal) }
        let ids = history.map(\.id)
        let retained = Set(ids)
        guard retained.count == ids.count, nextOrdinal <= Int.max - history.count else {
            throw StorageError("Invalid Upkima Activity record.")
        }

        let old = Dictionary(uniqueKeysWithValues: records.history.indices.map { (records.history[$0].id, $0) })
        let oldOrder = records.history.lazy.map(\.id).filter { retained.contains($0) }
        let keptInOrder = ids.drop(while: { old[$0] == nil }).elementsEqual(oldOrder)
        for (entry, row) in zip(records.history, activityRows) where !keptInOrder || !retained.contains(entry.id) {
            context.delete(row)
        }

        let numberOfNewRows = keptInOrder ? ids.prefix(while: { old[$0] == nil }).count : ids.count
        let next = nextOrdinal + numberOfNewRows
        var ordinal = next - 1
        let updated = try history.map { entry -> (Row, Data) in
            if keptInOrder, let index = old[entry.id] {
                let row = activityRows[index]
                if entry == records.history[index] {
                    return (row, activityDigests[index])
                }
                let payload = try codec.seal(entry, kind: .activity, generation: generation, ordinal: row.ordinal)
                row.payload = payload
                return (row, Self.digest(payload))
            }
            let payload = try codec.seal(entry, kind: .activity, generation: generation, ordinal: ordinal)
            let row = Row(kind: .activity, ordinal: ordinal, payload: payload)
            ordinal -= 1
            context.insert(row)
            return (row, Self.digest(payload))
        }
        let digests = updated.map(\.1)
        return (updated.map(\.0), digests, Self.activityHash(digests), next)
    }

    private static func digest(_ payload: Data) -> Data { Data(SHA256.hash(data: payload)) }

    private static func activityHash(_ digests: [Data]) -> Data {
        // The ciphertext digests are fixed width and supplied in authenticated ordinal order.
        var hash = SHA256()
        for digest in digests { hash.update(data: digest) }
        return Data(hash.finalize())
    }
}
