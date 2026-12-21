import Foundation
import SQLite3

struct StorageError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) {
        self.message = message
    }

    init(database: OpaquePointer?) {
        guard let database, let detail = sqlite3_errmsg(database) else {
            self.init("Couldn’t connect to the local database.")
            return
        }
        self.init("Local database error. " + String(cString: detail))
    }
}

/// Store owns the connection and serializes all operations, including transactions.
final class StoreDatabase {
    let handle: OpaquePointer

    init(url: URL) throws {
        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        let result = url.withUnsafeFileSystemRepresentation { path in
            sqlite3_open_v2(path, &connection, flags, nil)
        }
        guard result == SQLITE_OK, let opened = connection else {
            let failure = StorageError(database: connection)
            sqlite3_close_v2(connection)
            throw failure
        }
        handle = opened
        guard sqlite3_busy_timeout(opened, 2_000) == SQLITE_OK else {
            throw StorageError(database: opened)
        }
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
