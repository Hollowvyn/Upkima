import Foundation
import RuleApplication
import SQLite3

extension StorageError {
    init(database: OpaquePointer?) {
        guard let database, let detail = sqlite3_errmsg(database) else {
            self.init("Couldn’t connect to the local database.")
            return
        }
        self.init("Local database error. " + String(cString: detail))
    }
}

/// Used only for reading and archiving the legacy SQLite format and writing its cutover marker.
final class StoreDatabase {
    let handle: OpaquePointer

    init(url: URL, create: Bool = true, readOnly: Bool = false) throws {
        var connection: OpaquePointer?
        let access = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE
        let flags = access | (create && !readOnly ? SQLITE_OPEN_CREATE : 0) | SQLITE_OPEN_NOFOLLOW
        let result = url.withUnsafeFileSystemRepresentation { path in
            sqlite3_open_v2(path, &connection, flags, nil)
        }
        guard result == SQLITE_OK, let opened = connection else {
            let failure = StorageError(database: connection)
            sqlite3_close_v2(connection)
            throw failure
        }
        guard sqlite3_busy_timeout(opened, 2_000) == SQLITE_OK else {
            let failure = StorageError(database: opened)
            sqlite3_close_v2(opened)
            throw failure
        }
        handle = opened
    }

    deinit { sqlite3_close_v2(handle) }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw StorageError(database: handle)
        }
    }

    func scalar(_ sql: String) throws -> Int {
        let query = try SQLiteStatement(handle, sql)
        guard try query.step(), sqlite3_column_type(query.statement, 0) == SQLITE_INTEGER else {
            throw StorageError("Expected an integer from the local database.")
        }
        return query.integer()
    }

    func backup(to destination: StoreDatabase) throws {
        guard let backup = sqlite3_backup_init(destination.handle, "main", handle, "main") else {
            throw StorageError(database: destination.handle)
        }
        let step = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard step == SQLITE_DONE, finish == SQLITE_OK else {
            throw StorageError(database: destination.handle)
        }
        try destination.execute("PRAGMA journal_mode = DELETE")
    }

    func transaction(_ write: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try write()
            try execute("COMMIT")
        } catch {
            // A failed commit can leave the write transaction active.
            if sqlite3_get_autocommit(handle) == 0 {
                try execute("ROLLBACK")
            }
            throw error
        }
    }
}

final class SQLiteStatement {
    fileprivate let statement: OpaquePointer

    init(_ handle: OpaquePointer, _ sql: String) throws {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK,
              let prepared else {
            throw StorageError(database: handle)
        }
        statement = prepared
    }

    deinit { sqlite3_finalize(statement) }

    func step() throws -> Bool {
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw StorageError(database: sqlite3_db_handle(statement))
        }
    }

    func run(_ record: Data? = nil) throws {
        guard sqlite3_bind_parameter_count(statement) == (record == nil ? 0 : 1) else {
            throw StorageError("The database statement expects different parameters.")
        }
        guard let record else {
            defer { sqlite3_reset(statement) }
            _ = try step()
            return
        }

        // Borrow the buffer only until step returns. Clear even on a failed
        // insert so the next batch row cannot reuse a pointer to stale data.
        try record.withUnsafeBytes { bytes in
            defer {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
            }
            let bound = bytes.isEmpty
                ? sqlite3_bind_zeroblob(statement, 1, 0)
                : sqlite3_bind_blob64(statement, 1, bytes.baseAddress, UInt64(bytes.count), nil)
            guard bound == SQLITE_OK else {
                throw StorageError(database: sqlite3_db_handle(statement))
            }
            _ = try step()
        }
    }

    func integer() -> Int {
        Int(sqlite3_column_int64(statement, 0))
    }

    func number(column: Int32) throws -> Int {
        guard sqlite3_column_type(statement, column) == SQLITE_INTEGER else {
            throw StorageError("The migration marker is incomplete.")
        }
        return Int(sqlite3_column_int64(statement, column))
    }

    func string(column: Int32 = 0) throws -> String? {
        if sqlite3_column_type(statement, column) == SQLITE_NULL { return nil }
        guard let value = sqlite3_column_text(statement, column) else {
            throw StorageError("The migration marker is incomplete.")
        }
        return String(cString: value)
    }

    func data(column: Int32 = 0) throws -> Data {
        guard column >= 0, column < sqlite3_data_count(statement),
              sqlite3_column_type(statement, column) == SQLITE_BLOB else {
            throw StorageError("The saved record is missing or has the wrong format.")
        }
        let count = Int(sqlite3_column_bytes(statement, column))
        if count == 0 { return Data() }
        guard let base = sqlite3_column_blob(statement, column) else {
            throw StorageError(database: sqlite3_db_handle(statement))
        }
        // SQLite invalidates this address when the cursor advances.
        return Data(bytes: base, count: count)
    }
}
