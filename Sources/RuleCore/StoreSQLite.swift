// Forel - A native macOS file-automation app
// Copyright (C) 2026  Lab421
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

// Modified for Folder Rules 2026-12-19. Based on Forel's SQLiteStatement.swift.
// Keep only checked binary bindings and the queries this store needs.

import Foundation
import SQLite3

struct StorageError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) { self.message = message }

    init(database: OpaquePointer?) {
        let detail = database.map { String(cString: sqlite3_errmsg($0)) } ?? "Could not open database"
        message = "Local storage failed (\(detail)). Check available space and permissions, then try again."
    }
}

final class SQLiteStatement {
    private let handle: OpaquePointer
    private var stmt: OpaquePointer?

    init(_ handle: OpaquePointer, _ sql: String) throws {
        self.handle = handle
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw StorageError(database: handle)
        }
    }

    deinit { sqlite3_finalize(stmt) }

    func run(_ record: Data? = nil) throws {
        if let record {
            // SQLite must copy the temporary Swift buffer before the closure exits.
            let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            let result = record.withUnsafeBytes {
                sqlite3_bind_blob64(stmt, 1, $0.baseAddress, UInt64($0.count), copied)
            }
            guard result == SQLITE_OK else { throw StorageError(database: handle) }
        }
        while try step() {}
        guard sqlite3_reset(stmt) == SQLITE_OK else { throw StorageError(database: handle) }
    }

    func step() throws -> Bool {
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW { return true }
        if rc == SQLITE_DONE { return false }
        throw StorageError(database: handle)
    }

    func data(column: Int32 = 0) throws -> Data {
        guard sqlite3_column_type(stmt, column) == SQLITE_BLOB,
              let bytes = sqlite3_column_blob(stmt, column) else {
            throw StorageError("A local record is damaged. Restore a backup before continuing.")
        }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, column)))
    }

    func integer() -> Int { Int(sqlite3_column_int64(stmt, 0)) }
}

final class StoreDatabase {
    let handle: OpaquePointer

    init(url: URL) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK, let db else {
            let error = StorageError(database: db)
            sqlite3_close(db)
            throw error
        }
        handle = db
        sqlite3_busy_timeout(db, 500)
    }

    deinit { sqlite3_close_v2(handle) }

    func execute(_ sql: String) throws { try SQLiteStatement(handle, sql).run() }

    func scalar(_ sql: String) throws -> Int {
        let query = try SQLiteStatement(handle, sql)
        guard try query.step() else { throw StorageError(database: handle) }
        return query.integer()
    }

    func transaction(_ write: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try write()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}
