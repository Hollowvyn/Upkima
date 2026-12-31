import CryptoKit
import Foundation
import RuleApplication

/// The private queue owns the SwiftData contexts, owner lifetimes and file locks. Only snapshots cross it.
package final class Store: RecordStore {
    private static let queueIdentity = QueueIdentity()
    private static let queue: DispatchQueue = {
        let queue = DispatchQueue(label: "local.FolderRules.store", qos: .userInitiated)
        queue.setSpecific(key: queueIdentity.key, value: true)
        return queue
    }()
    private static let owners = Owners()
    private static let session = UUID()
    private let key: String

    private var owner: Owner {
        dispatchPrecondition(condition: .onQueue(Self.queue))
        // A live Store holds one reference count for this canonical key.
        // The owner itself never leaves the queue.
        guard let entry = Self.owners.entries[key] else {
            preconditionFailure("A live store has no registered owner.")
        }
        return entry.owner
    }

    package convenience init(directory: URL, testing: Bool = false) throws {
        let filename = testing ? "Testing.sqlite" : "FolderRules.sqlite"
        try self.init(directory: directory, filename: filename, resolveKey: { create in
            if testing { return StoreKey.testKey }
            return try StoreKey.local(createIfMissing: create)
        }, verifyFresh: {
            if !testing { try StoreKey.verifyFreshInstallation() }
        })
    }

    package convenience init(directory: URL, filename: String,
                             resolveKey: @escaping @Sendable (Bool) throws -> SymmetricKey) throws {
        try self.init(directory: directory, filename: filename, resolveKey: resolveKey, verifyFresh: {})
    }

    private init(directory: URL, filename: String,
                 resolveKey: @escaping @Sendable (Bool) throws -> SymmetricKey,
                 verifyFresh: @escaping @Sendable () throws -> Void) throws {
        dispatchPrecondition(condition: .notOnQueue(Self.queue))
        // A synchronous dispatch onto a serial queue may execute inline on the main thread.
        // Construct the private context on an enqueued background job before exposing this handle.
        let opening = Opening()
        let job = DispatchWorkItem {
            opening.result = Result {
                let files = try StoreFiles(directory: directory, filename: filename)
                if let (key, entry) = try Self.registeredOwner(for: files) {
                    try entry.owner.verifyActiveFile()
                    try entry.owner.database.authenticate(StoreCodec(key: resolveKey(false)))
                    entry.references += 1
                    return key
                }
                let key = files.legacy.path
                let owner = try Self.open(files: files, resolveKey: resolveKey, verifyFresh: verifyFresh)
                Self.owners.entries[key] = RegistryEntry(owner: owner, rootIdentity: files.rootIdentity)
                return key
            }
        }
        Self.queue.async(execute: job)
        job.wait()
        guard let result = opening.result else { throw StorageError("Couldn’t open the Upkima store.") }
        key = try result.get()
    }

    /// realpath normalizes symlinks, but macOS can also expose the same
    /// directory via a Data-volume alias or a differently cased filename.
    /// Reuse the canonical owner only when the actual directory, lock,
    /// marker and active database are the same objects.
    private static func registeredOwner(for files: StoreFiles) throws -> (String, RegistryEntry)? {
        dispatchPrecondition(condition: .onQueue(queue))
        let key = files.legacy.path
        if let entry = owners.entries[key] {
            guard entry.rootIdentity == files.rootIdentity else {
                throw StorageError("The local storage directory was replaced. Restore the saved data before continuing.")
            }
            return (key, entry)
        }
        guard !owners.entries.isEmpty, let lock = try StoreFiles.fileIdentity(files.lock),
              let match = owners.entries.first(where: { $0.value.owner.ownership.identity == lock }) else {
            return nil
        }
        let entry = match.value
        guard entry.rootIdentity == files.rootIdentity,
              let marker = try StoreFiles.fileIdentity(files.legacy),
              try StoreFiles.fileIdentity(URL(fileURLWithPath: match.key)) == marker,
              let generation = entry.owner.database.identity,
              try StoreFiles.fileIdentity(files.validate(generation).appending(component: "Records.store")) == entry.owner.identity else {
            throw StorageError("The Upkima reservation belongs to a different local store.")
        }
        return (match.key, entry)
    }

    deinit {
        let key = key
        if DispatchQueue.getSpecific(key: Self.queueIdentity.key) == true {
            Self.release(key)
        } else {
            Self.queue.sync { Self.release(key) }
        }
    }

    private static func release(_ key: String) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let entry = owners.entries[key], entry.references > 0 else {
            preconditionFailure("A store handle was released without a registered owner.")
        }
        entry.references -= 1
        if entry.references == 0 {
            // Explicitly tear down the database and release its lock before
            // another open can observe an empty registry. ARC may extend
            // temporary Owner lifetimes beyond the dispatch closure.
            entry.owner.close()
            owners.entries.removeValue(forKey: key)
        }
    }

    package func read() throws -> StoreRecords {
        dispatchPrecondition(condition: .notOnQueue(Self.queue))
        return try Self.queue.sync {
            try owner.verifyActiveFile()
            return owner.database.records
        }
    }

    /// The closure runs on the store queue and must not call back into the store. It edits a value copy.
    package func transaction<T>(_ body: (inout StoreRecords) throws -> T) throws -> T {
        dispatchPrecondition(condition: .notOnQueue(Self.queue))
        return try Self.queue.sync {
            try owner.verifyActiveFile()
            let previous = owner.database.records
            var next = previous
            let result = try body(&next)
            if next.history.count > 500 { next.history.removeLast(next.history.count - 500) }
            if !previous.history.isEmpty && next.history.isEmpty {
                // A cleared undo log must not remain in the legacy recovery copy.
                try owner.removeArchive()
            }
            try owner.database.save(next)
            return result
        }
    }

    package func loadAppUpdates() throws -> Data? { try read().appUpdates }

    package func saveAppUpdates(_ data: Data) throws {
        try transaction { $0.appUpdates = data }
    }

    /// The application journal shares the authenticated store transaction but
    /// never competes with the folder journal's pending intent or retention.
    package func loadApplicationManagement() throws -> Data? { try read().applicationManagement }

    package func saveApplicationManagement(_ data: Data, replacing expected: Data?) throws {
        try transaction { state in
            guard state.applicationManagement == expected else {
                throw StorageError("Application management records changed. Review the current activity before continuing.")
            }
            state.applicationManagement = data
        }
    }

    /// Call after startup reconciliation succeeds. Keep the safety copy through the migration session.
    package func retireLegacyArchiveAfterVerifiedRestart() throws {
        dispatchPrecondition(condition: .notOnQueue(Self.queue))
        try Self.queue.sync {
            try owner.verifyActiveFile()
            if owner.archiveCanRetire { try owner.removeArchive() }
        }
    }

    private static func open(files: StoreFiles, resolveKey: (Bool) throws -> SymmetricKey,
                             verifyFresh: () throws -> Void) throws -> Owner {
        let ownership = try StoreOwnership(files.lock)
        do {
            return try open(files: files, ownership: ownership, resolveKey: resolveKey, verifyFresh: verifyFresh)
        } catch {
            // Failed key checks, incomplete installations and migration
            // errors must also relinquish the lock before the next opener.
            ownership.release()
            throw error
        }
    }

    private static func open(files: StoreFiles, ownership: StoreOwnership,
                             resolveKey: (Bool) throws -> SymmetricKey, verifyFresh: () throws -> Void) throws -> Owner {
        if try StoreFiles.fileExists(files.legacy) {
            let db = try StoreDatabase(url: files.legacy, create: false)
            if let marker = try files.marker(in: db) {
                switch marker {
                case let .active(id, migratedBy):
                    let owner = try openActive(id, files: files, ownership: ownership, key: resolveKey(false),
                                               migratedBy: migratedBy)
                    try files.discardInterruptedMigration(keeping: id)
                    return owner
                case let .installing(id):
                    return try finishInstallation(id, files: files, ownership: ownership, resolveKey: resolveKey)
                }
            }
            if try db.scalar("PRAGMA user_version") != 0 || db.scalar("SELECT COUNT(*) FROM sqlite_schema") != 0 {
                return try migrate(db, files: files, ownership: ownership, key: resolveKey(false))
            }
        }
        guard !FileManager.default.fileExists(atPath: files.generations.path) else {
            throw StorageError("The Upkima migration marker is missing. Restore the saved data before continuing.")
        }
        try verifyFresh()
        let id = UUID()
        try files.write(.installing(id))
        return try finishInstallation(id, files: files, ownership: ownership, resolveKey: resolveKey)
    }

    private static func finishInstallation(_ id: UUID, files: StoreFiles, ownership: StoreOwnership,
                                           resolveKey: (Bool) throws -> SymmetricKey) throws -> Owner {
        let directory = try files.prepare(id)
        let databaseURL = directory.appendingPathComponent("Records.store")
        let key = try resolveKey(!StoreFiles.fileExists(databaseURL))
        let codec = StoreCodec(key: key)
        try initializeIfNeeded(url: databaseURL, codec: codec, id: id, records: StoreRecords())
        let owner = try openActive(id, files: files, ownership: ownership, key: key)
        guard owner.database.records == StoreRecords() else {
            throw StorageError("The incomplete Upkima installation contains unexpected data.")
        }
        try files.write(.active(id))
        return owner
    }

    private static func migrate(_ legacy: StoreDatabase, files: StoreFiles, ownership: StoreOwnership,
                                key: SymmetricKey) throws -> Owner {
        let version = try legacy.scalar("PRAGMA user_version")
        guard (1...3).contains(version) else {
            throw StorageError("Unrecognized database. Check your app version or restore a backup.")
        }
        try files.discardInterruptedMigration()

        let id = UUID()
        try files.registerMigration(id)
        let directory = try files.prepare(id)
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: directory) } }
        // Resolve SQLite sidecars before replacing the legacy path with a separate SQLite marker.
        try legacy.execute("PRAGMA journal_mode = DELETE")
        for suffix in ["-wal", "-shm", "-journal"] where try StoreFiles.fileExists(URL(fileURLWithPath: files.legacy.path + suffix)) {
            throw StorageError("Upkima could not close the old database. Quit any other copy and retry.")
        }
        try legacy.execute("BEGIN IMMEDIATE")
        defer { try? legacy.execute("ROLLBACK") }
        let source = try StoreDatabase(url: files.legacy, create: false, readOnly: true)
        let archive = try StoreDatabase(url: directory.appendingPathComponent("Legacy.sqlite"))
        try source.backup(to: archive)
        let codec = StoreCodec(key: key)
        let snapshot = try LegacyStore.read(archive, codec: codec)
        try initializeIfNeeded(url: directory.appendingPathComponent("Records.store"), codec: codec, id: id, records: snapshot)
        let owner = try openActive(id, files: files, ownership: ownership, key: key, migratedBy: session)
        guard owner.database.records == snapshot else {
            throw StorageError("Couldn’t verify the migrated Upkima records. The original database was preserved.")
        }
        try files.write(.active(id, migratedBy: session))
        complete = true
        try files.discardInterruptedMigration(keeping: id)
        return owner
    }

    private static func initializeIfNeeded(url: URL, codec: StoreCodec, id: UUID, records: StoreRecords) throws {
        let database = try SwiftDataStore(url: url, generation: id, codec: codec)
        if database.identity == nil { try database.initialize(records) }
    }

    private static func openActive(_ id: UUID, files: StoreFiles, ownership: StoreOwnership,
                                   key: SymmetricKey, migratedBy: UUID? = nil) throws -> Owner {
        let directory = try files.validate(id)
        let url = directory.appendingPathComponent("Records.store")
        guard try StoreFiles.fileExists(url) else {
            throw StorageError("The Upkima database is missing. Restore the saved data before continuing.")
        }
        let database = try SwiftDataStore(url: url, generation: id, codec: StoreCodec(key: key))
        guard database.identity == id, let identity = try StoreFiles.fileIdentity(url) else {
            throw StorageError("The Upkima database does not match its migration marker.")
        }
        let archive = migratedBy.map { _ in directory.appendingPathComponent("Legacy.sqlite") }
        return Owner(database: database, url: url, identity: identity, archive: archive,
                     archiveCanRetire: migratedBy.map { $0 != session } ?? false,
                     ownership: ownership)
    }

    // These objects are confined to the store queue. DispatchWorkItem.wait synchronizes the single
    // result handoff from Opening to the synchronous initializer. No model objects escape the queue.
    private final class Opening: @unchecked Sendable {
        var result: Result<String, any Error>?
    }

    private final class QueueIdentity: @unchecked Sendable {
        let key = DispatchSpecificKey<Bool>()
    }

    private final class Owner {
        private var storage: SwiftDataStore?
        var database: SwiftDataStore {
            guard let storage else { preconditionFailure("A closed store owner cannot be used.") }
            return storage
        }
        let url: URL
        let identity: StoreFiles.FileIdentity
        let archive: URL?
        let archiveCanRetire: Bool
        let ownership: StoreOwnership

        init(database: SwiftDataStore, url: URL, identity: StoreFiles.FileIdentity, archive: URL?,
             archiveCanRetire: Bool, ownership: StoreOwnership) {
            storage = database
            self.url = url
            self.identity = identity
            self.archive = archive
            self.archiveCanRetire = archiveCanRetire
            self.ownership = ownership
        }

        func close() {
            dispatchPrecondition(condition: .onQueue(Store.queue))
            storage = nil
            ownership.release()
        }

        func verifyActiveFile() throws {
            try ownership.verifyCurrentLocation()
            guard try StoreFiles.fileIdentity(url) == identity else {
                throw StorageError("The Upkima database was removed or replaced. Restore the saved data before continuing.")
            }
        }

        func removeArchive() throws {
            if let archive, try StoreFiles.fileExists(archive) { try FileManager.default.removeItem(at: archive) }
        }
    }

    private final class RegistryEntry {
        let owner: Owner
        let rootIdentity: StoreFiles.FileIdentity
        var references = 1

        init(owner: Owner, rootIdentity: StoreFiles.FileIdentity) {
            self.owner = owner
            self.rootIdentity = rootIdentity
        }
    }

    private final class Owners: @unchecked Sendable {
        var entries: [String: RegistryEntry] = [:]
    }
}
