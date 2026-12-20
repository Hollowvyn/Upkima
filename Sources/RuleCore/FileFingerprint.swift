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

// Modified for Folder Rules, 2026-12-19. Reuse the engine’s descriptor-based
// file snapshots and readiness checks, and pin the root identity per session.

import Foundation

/// A replaced or remounted folder needs an explicit new session. Never treat
/// the entire contents of its replacement as new arrivals.
struct WatchRoot: Sendable {
    private let path: String
    private let identity: Identity

    init(folder: WatchedFolder) throws {
        self.path = folder.path
        self.identity = try Directory(folder.path, expected: folder.selection).identity
    }

    private func reopen() throws -> Directory {
        let directory = try Directory(path)
        guard directory.identity == identity else { throw WatchFailure.inaccessible }
        return directory
    }

    func current(_ name: String) throws -> Snapshot? {
        try reopen().readyFile(name)
    }

    func snapshot() throws -> [String: Snapshot] {
        let folder = try reopen()
        var files = [String: Snapshot]()
        for name in try folder.list() {
            files[name] = try folder.readyFile(name)
        }
        return files
    }
}
