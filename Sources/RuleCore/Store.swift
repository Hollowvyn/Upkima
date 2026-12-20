import CryptoKit
import Darwin
import Foundation

/// A single-owner SQLite connection. The app serializes access on its main actor.
public final class Store {
    private let db: StoreDatabase
    private let key: SymmetricKey

    public convenience init(directory: URL, testing: Bool = false) throws {
        let filename = testing ? "Testing.sqlite" : "FolderRules.sqlite"
        try self.init(directory: directory, filename: filename) { isNew in
            if testing { return StoreKey.testKey }
            return try StoreKey.local(createIfMissing: isNew)
        }
    }

    init(directory: URL, filename: String, resolveKey: (Bool) throws -> SymmetricKey) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        guard try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw StorageError("The storage folder is a link. Restore the original folder and try again.")
        }
        // SQLite NOFOLLOW rejects symlinks even in parent components. Foundation
        // shortens /private/var to /var, so use the canonical POSIX directory.
        guard let path = realpath(directory.path, nil) else {
            throw StorageError("Cannot locate the storage directory. Check permissions and retry.")
        }
        defer { free(path) }
        let parent = URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)
        db = try StoreDatabase(url: parent.appendingPathComponent(filename))
        try db.execute("PRAGMA secure_delete = ON")
        let version = try db.scalar("PRAGMA user_version")
        let isNew = version == 0
        if version != 1 {
            guard isNew, try db.scalar("SELECT COUNT(*) FROM sqlite_schema") == 0 else {
                throw StorageError("Unrecognized database. Check your app version or restore a backup.")
            }
        }
        key = try resolveKey(isNew)
        if isNew {
            try db.transaction {
                try db.execute("CREATE TABLE settings(id INTEGER PRIMARY KEY CHECK(id = 1), record BLOB NOT NULL)")
                try db.execute("CREATE TABLE history(id INTEGER PRIMARY KEY, record BLOB NOT NULL)")
                try db.execute("PRAGMA user_version = 1")
                try save(Configuration())
            }
        } else {
            // Never offer write access under a mismatched key or after losing settings.
            _ = try load()
        }
    }

    public func load() throws -> Configuration {
        let query = try SQLiteStatement(db.handle, "SELECT record FROM settings WHERE id = 1")
        guard try query.step() else {
            throw StorageError("Saved settings are missing. Restore your database backup.")
        }
        return try open(query.data(), kind: .configuration)
    }

    public func save(_ configuration: Configuration) throws {
        let sql = "INSERT OR REPLACE INTO settings (id, record) VALUES (1, ?)"
        try SQLiteStatement(db.handle, sql).run(seal(configuration, kind: .configuration))
    }

    /// Input is oldest first. Only the 500 most recently recorded actions are retained.
    public func append(_ entries: [Activity]) throws {
        guard !entries.isEmpty else { return }
        try db.transaction {
            let insert = try SQLiteStatement(db.handle, "INSERT INTO history (record) VALUES (?)")
            for entry in entries.suffix(500) {
                try insert.run(seal(entry, kind: .activity))
            }
            try db.execute("DELETE FROM history WHERE id NOT IN (SELECT id FROM history ORDER BY id DESC LIMIT 500)")
        }
    }

    public func history() throws -> [Activity] {
        let query = try SQLiteStatement(db.handle, "SELECT record FROM history ORDER BY id DESC LIMIT 500")
        var results: [Activity] = []
        while try query.step() { results.append(try open(query.data(), kind: .activity)) }
        return results
    }

    public func clearHistory() throws { try db.execute("DELETE FROM history") }

    private enum Record: String {
        case configuration = "configuration-v1"
        case activity = "activity-v1"
    }

    private func seal(_ value: some Encodable, kind: Record) throws -> Data {
        let plaintext = try JSONEncoder().encode(value)
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: Data(kind.rawValue.utf8))
        guard let data = box.combined else { throw StorageError("Could not encrypt the local record. Try again.") }
        return data
    }

    private func open<T: Decodable>(_ record: Data, kind: Record) throws -> T {
        do {
            let box = try AES.GCM.SealedBox(combined: record)
            let data = try AES.GCM.open(box, using: key, authenticating: Data(kind.rawValue.utf8))
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw StorageError("Could not read saved data. Check the database backup and matching Keychain entry.")
        }
    }
}
