import CryptoKit
import Darwin
import Foundation
import RuleCore

/// A single-owner SQLite connection. The app serializes access on its main actor.
package final class Store {
    private let db: StoreDatabase
    private let key: SymmetricKey

    package convenience init(directory: URL, testing: Bool = false) throws {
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
        if version != 1 && version != 2 && version != 3 {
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
                try writeSettings(Configuration())
            }
        } else {
            // Never offer write access under a mismatched key or after losing settings.
            _ = try load()
        }
        if version < 2 {
            try db.transaction {
                try db.execute("CREATE TABLE journal(id INTEGER PRIMARY KEY CHECK(id = 1), record BLOB NOT NULL)")
                try db.execute("CREATE TABLE exclusions(id INTEGER PRIMARY KEY CHECK(id = 1), record BLOB NOT NULL)")
                try db.execute("PRAGMA user_version = 2")
            }
        }
        // Existing development builds may already have a v2 journal.
        try db.execute("CREATE TABLE IF NOT EXISTS checkpoints(id INTEGER PRIMARY KEY CHECK(id = 1), record BLOB NOT NULL)")
        // Earlier clients would discard the meaning of keep-newest, protect
        // and Trash fields. Refuse a downgrade after adopting these semantics.
        if version < 3 { try db.execute("PRAGMA user_version = 3") }
    }

    package func load() throws -> Configuration {
        let query = try SQLiteStatement(db.handle, "SELECT record FROM settings WHERE id = 1")
        guard try query.step() else {
            throw StorageError("Saved settings are missing. Restore your database backup.")
        }
        return try open(query.data(), kind: .configuration)
    }

    package func save(_ configuration: Configuration) throws {
        let previous = try load()
        try db.transaction {
            try writeSettings(configuration)
            guard previous.folders != configuration.folders else { return }
            // A paused, removed or changed watch must never resume from an old checkpoint.
            try db.execute("DELETE FROM checkpoints")
            let saved = try exclusions()
            let retained = saved.filter { item in
                guard let old = previous.folders.first(where: { $0.id == item.folderID }),
                      let new = configuration.folders.first(where: { $0.id == item.folderID }),
                      old.hasSameSelection(as: new) else { return false }
                return item.restored || old.rules == new.rules
            }
            if retained.count != saved.count { try writeExclusions(retained) }
        }
    }

    private func writeSettings(_ configuration: Configuration) throws {
        let sql = "INSERT OR REPLACE INTO settings (id, record) VALUES (1, ?)"
        try SQLiteStatement(db.handle, sql).run(seal(configuration, kind: .configuration))
    }

    /// Input is oldest first. Only the 500 most recently recorded actions are retained.
    package func append(_ entries: [Activity]) throws {
        guard !entries.isEmpty else { return }
        try db.transaction { try insertHistory(entries) }
    }

    private func insertHistory(_ entries: [Activity]) throws {
        let insert = try SQLiteStatement(db.handle, "INSERT INTO history (record) VALUES (?)")
        for entry in entries.suffix(500) {
            try insert.run(seal(entry, kind: .activity))
        }
        try db.execute("DELETE FROM history WHERE id NOT IN (SELECT id FROM history ORDER BY id DESC LIMIT 500)")
    }

    package func history() throws -> [Activity] {
        let query = try SQLiteStatement(db.handle, "SELECT record FROM history ORDER BY id DESC LIMIT 500")
        var results: [Activity] = []
        while try query.step() { results.append(try open(query.data(), kind: .activity)) }
        return results
    }

    package func clearHistory() throws { try db.execute("DELETE FROM history") }

    // This optional record is independent of folder settings, history and exports.
    package func loadAppUpdates() throws -> Data? {
        let sql = "SELECT COUNT(*) FROM sqlite_schema WHERE type = 'table' AND name = 'app_updates'"
        guard try db.scalar(sql) != 0 else { return nil }
        let query = try SQLiteStatement(db.handle, "SELECT record FROM app_updates WHERE id = 1")
        guard try query.step() else { return nil }
        return try open(query.data(), kind: .appUpdates)
    }

    package func saveAppUpdates(_ data: Data) throws {
        try db.transaction {
            try db.execute("CREATE TABLE IF NOT EXISTS app_updates(id INTEGER PRIMARY KEY CHECK(id = 1), record BLOB NOT NULL)")
            let sql = "INSERT OR REPLACE INTO app_updates (id, record) VALUES (1, ?)"
            try SQLiteStatement(db.handle, sql).run(seal(data, kind: .appUpdates))
        }
    }

    private enum Record: String {
        case configuration = "configuration-v1"
        case activity = "activity-v1"
        case intent = "intent-v1"
        case exclusions = "exclusions-v1"
        case checkpoints = "watch-checkpoints-v1"
        case appUpdates = "app-updates-v1"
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

/// The journal stores one encrypted operation until its history entry and
/// watcher exclusions have committed together.
extension Store {
    struct Intent: Codable {
        let entry: Activity
        let reversing: Bool
        var stagingSource: Snapshot?
    }

    /// A missing subfolder can be created while preparing a receipt. Journal
    /// this phase separately so even a crash during mkdir leaves a record.
    func stage(_ entry: Activity, source: Snapshot) throws {
        let intent = Intent(entry: entry, reversing: false, stagingSource: source)
        try SQLiteStatement(db.handle, "INSERT INTO journal(id,record) VALUES(1,?)")
            .run(seal(intent, kind: .intent))
    }

    private func promote(_ entry: Activity) throws {
        try db.transaction {
            guard let staged = try pending(), staged.entry.id == entry.id, staged.stagingSource != nil else {
                throw StorageError("The pending move changed. Reopen Folder Rules and check Activity.")
            }
            try SQLiteStatement(db.handle, "UPDATE journal SET record=? WHERE id=1")
                .run(seal(Intent(entry: entry, reversing: false), kind: .intent))
        }
    }

    func begin(_ entry: Activity, reversing: Bool) throws {
        let insert = try SQLiteStatement(db.handle, "INSERT INTO journal(id,record) VALUES(1,?)")
        try insert.run(seal(Intent(entry: entry, reversing: reversing), kind: .intent))
    }

    private func pending() throws -> Intent? {
        let query = try SQLiteStatement(db.handle, "SELECT record FROM journal WHERE id=1")
        return try query.step() ? try open(query.data(), kind: .intent) : nil
    }

    private func exclusions() throws -> [WatchExclusion] {
        let query = try SQLiteStatement(db.handle, "SELECT record FROM exclusions WHERE id=1")
        return try query.step() ? try open(query.data(), kind: .exclusions) : []
    }

    private func writeExclusions(_ items: [WatchExclusion]) throws {
        try SQLiteStatement(db.handle, "INSERT OR REPLACE INTO exclusions(id,record) VALUES(1,?)")
            .run(seal(items, kind: .exclusions))
    }

    package func exclusions(for folder: WatchedFolder) throws -> [WatchExclusion] {
        let saved = try exclusions()
        let retained = try saved.filter { item in
            if item.folderID != folder.id { return true }
            return try item.isCurrent(in: folder)
        }
        if retained.count != saved.count { try writeExclusions(retained) }
        return retained.filter { $0.folderID == folder.id }
    }

    private func replaceHistory(_ entry: Activity) throws {
        let query = try SQLiteStatement(db.handle, "SELECT id,record FROM history ORDER BY id DESC")
        while try query.step() {
            let stored: Activity = try open(query.data(column: 1), kind: .activity)
            if entry.id == stored.id {
                let statement = try SQLiteStatement(db.handle, "UPDATE history SET record=? WHERE id=\(query.integer())")
                try statement.run(seal(entry, kind: .activity))
                return
            }
        }
        throw StorageError("The original activity is no longer available.")
    }

    /// One filesystem change in flight. The outcome, any new watcher exclusion
    /// and deletion of the pending operation become visible atomically.
    private func finish(_ entry: Activity, folder: WatchedFolder, reversing: Bool,
                        journaled: Bool = true, pause: Bool = false) throws {
        try db.transaction {
            if journaled {
                guard let intent = try pending(), intent.entry.id == entry.id, intent.reversing == reversing else {
                    throw StorageError("An interrupted operation needs recovery. Reopen Folder Rules.")
                }
            }
            if reversing { try replaceHistory(entry) } else { try insertHistory([entry]) }
            if pause {
                var config = try load()
                if let index = config.folders.firstIndex(where: { $0.id == entry.folderID }) {
                    config.folders[index].watching = false
                    try writeSettings(config)
                }
            } else if !reversing || entry.undoneAt != nil {
                let items = try exclusions()
                var retained = items.filter { $0.folderID != entry.folderID || $0.filename != entry.source }
                if reversing || entry.error != nil {
                    if let item = try? WatchExclusion.capture(folder, filename: entry.source, restored: reversing) {
                        retained.append(item)
                    } else if reversing {
                        throw StorageError("Couldn’t verify the restored file. Reopen Folder Rules to reconcile it.")
                    }
                }
                // Keep restored identities even after history rotation. Failed
                // attempts have bounded retention and are eligible after edits.
                if retained.count > 500 {
                    var budget = 500
                    retained = retained.reversed().filter { item in
                        if item.restored { return true }
                        budget -= 1
                        return budget >= 0
                    }.reversed()
                }
                if retained != items { try writeExclusions(retained) }
            }
            if journaled { try db.execute("DELETE FROM journal WHERE id=1") }
        }
    }

    /// Check locations and identity only. Never repeat an interrupted action.
    @discardableResult
    package func reconcile() throws -> Activity? {
        guard let intent = try pending() else { return nil }
        var entry = intent.entry
        guard let folder = try load().folders.first(where: { $0.id == entry.folderID }) else {
            throw StorageError("Interrupted move outside your current folders. Restore the matching settings backup.")
        }
        if let original = intent.stagingSource {
            // The rename cannot start until the fully prepared receipt is durable.
            let unchanged = original.matchesStagedSource(entry.source, in: folder)
            entry.error = unchanged
                ? "Stopped before moving the file. The new subfolder may be empty. Preview to retry."
                : "The source changed during preparation. Check both locations in Finder."
            try finish(entry, folder: folder, reversing: false, pause: !unchanged)
            return entry
        }
        guard let receipt = entry.receipt, receipt.matches(folder) else {
            throw StorageError("Interrupted move outside your current folders. Restore the matching settings backup.")
        }
        var pause = false
        do {
            if intent.reversing {
                if try Engine.recoveredUndo(receipt) {
                    entry.undoneAt = Date()
                    entry.undoError = nil
                } else {
                    entry.undoError = "Undo was interrupted. Try again."
                }
            } else if let completed = try Engine.recover(receipt) {
                entry.receipt = completed
            } else {
                entry.error = "Move was interrupted. Preview again to retry."
                entry.receipt = nil
            }
        } catch {
            pause = true
            entry.error = "Review both locations in Finder. \(error.localizedDescription)"
            entry.receipt = nil
        }
        try finish(entry, folder: folder, reversing: intent.reversing, pause: pause)
        return entry
    }

    /// Only the UI's serialized workspace runs these operations. The database
    /// stays on the main actor. Filesystem work runs away from the UI thread.
    @MainActor
    package func move(_ plan: Plan, in folder: WatchedFolder, batchID: UUID, automatic: Bool) async throws -> Activity {
        guard plan.folderID == folder.id else { throw StorageError("Select the matching folder.") }
        var entry = Activity(folderID: folder.id, ruleName: plan.ruleName, source: plan.source.lastPathComponent,
                             destination: plan.displayDestination)
        entry.batchID = batchID
        entry.automatic = automatic
        entry.trashed = plan.trash ? true : nil
        let stagingSource = plan.stagingSource
        if let stagingSource { try stage(entry, source: stagingSource) }
        let prepared: MoveReceipt
        do {
            prepared = try await Task.detached { try Engine.prepare(plan, in: folder) }.value
        } catch {
            entry.error = error.localizedDescription
            try finish(entry, folder: folder, reversing: false, journaled: stagingSource != nil)
            return entry
        }
        guard prepared.matches(folder) else { throw StorageError("The selected folder changed. Preview again.") }
        entry.receipt = prepared
        if stagingSource != nil { try promote(entry) }
        else { try begin(entry, reversing: false) }
        do {
            entry.receipt = try await Task.detached { try Engine.perform(prepared) }.value
        } catch {
            entry.error = error.localizedDescription
            entry.receipt = nil
        }
        try finish(entry, folder: folder, reversing: false)
        return entry
    }

    @MainActor
    package func undo(_ id: UUID, in folder: WatchedFolder) async throws -> Activity {
        guard var entry = try history().first(where: { $0.id == id && $0.folderID == folder.id }),
              entry.canUndo, let receipt = entry.receipt, receipt.matches(folder),
              try load().folders.contains(where: { $0.id == folder.id && $0.hasSameSelection(as: folder) })
        else { throw StorageError("This move can’t be undone. Check the original folder and Activity.") }
        try begin(entry, reversing: true)
        do {
            try await Task.detached { try Engine.undo(receipt) }.value
            entry.undoneAt = Date()
            entry.undoError = nil
        } catch {
            entry.undoError = error.localizedDescription
        }
        try finish(entry, folder: folder, reversing: true)
        return entry
    }
}

extension Store {
    /// A clean quit is the only point where a baseline is persisted. Taking
    /// the record once prevents replay of a stale baseline after a crash.
    package func saveCheckpoints(_ checkpoints: [WatchBaseline]) throws {
        let config = try load()
        let eligible = Set(config.folders.filter { $0.watching && $0.includeExisting != true }.map(\.id))
        let allowed = checkpoints.filter { eligible.contains($0.folderID) }
        if allowed.isEmpty { try db.execute("DELETE FROM checkpoints") }
        else {
            try SQLiteStatement(db.handle, "INSERT OR REPLACE INTO checkpoints(id,record) VALUES(1,?)")
                .run(seal(allowed, kind: .checkpoints))
        }
    }

    package func takeCheckpoints() throws -> [WatchBaseline] {
        var results: [WatchBaseline] = []
        try db.transaction {
            let query = try SQLiteStatement(db.handle, "SELECT record FROM checkpoints WHERE id=1")
            if try query.step() {
                results = try open(query.data(), kind: .checkpoints)
                try db.execute("DELETE FROM checkpoints")
            }
        }
        return results
    }
}
