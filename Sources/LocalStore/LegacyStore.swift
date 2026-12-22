import AppUpdates
import Foundation
import RuleApplication
import RuleCore

enum LegacyStore {
    static func read(_ archive: StoreDatabase, codec: StoreCodec) throws -> StoreRecords {
        let version = try archive.scalar("PRAGMA user_version")
        guard (1...3).contains(version),
              let settings = try record("settings", from: archive) else {
            throw StorageError("Unrecognized database. Check your app version or restore a backup.")
        }

        let config = try codec.decode(Configuration.self, from: settings, kind: .configuration)
        let historyQuery = try SQLiteStatement(archive.handle, "SELECT record FROM history ORDER BY id DESC LIMIT 500")
        var history: [Activity] = []
        while try historyQuery.step() {
            history.append(try codec.decode(Activity.self, from: historyQuery.data(), kind: .activity))
        }

        let intent = try record("journal", from: archive, required: version >= 2).map { try codec.unseal($0, kind: .intent) }
        let exclusions = try record("exclusions", from: archive, required: version >= 2).map {
            try codec.decode([WatchExclusion].self, from: $0, kind: .exclusions)
        } ?? []
        let checkpoints = try record("checkpoints", from: archive, required: version == 3).map {
            try codec.decode([WatchBaseline].self, from: $0, kind: .checkpoints)
        } ?? []
        let appUpdates = try record("app_updates", from: archive).map {
            let data = try codec.decode(Data.self, from: $0, kind: .appUpdates)
            do { _ = try JSONDecoder().decode(AppUpdateRecord.self, from: data) }
            catch { throw StorageError("The saved App Updates record could not be migrated. Your original data is intact.") }
            return data
        }

        let records = StoreRecords(configuration: config, history: history, intent: intent,
                                   exclusions: exclusions, checkpoints: checkpoints, appUpdates: appUpdates)
        try records.validatePendingOperation()
        return records
    }

    private static func record(_ table: String, from database: StoreDatabase, required: Bool = false) throws -> Data? {
        let exists = try database.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE type='table' AND name='\(table)'")
        if exists == 0 {
            guard !required else { throw StorageError("The old Folder Rules database is incomplete. Restore a backup before migrating.") }
            return nil
        }
        let query = try SQLiteStatement(database.handle, "SELECT record FROM \(table) WHERE id=1")
        return try query.step() ? try query.data() : nil
    }
}
