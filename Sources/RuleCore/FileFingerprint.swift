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
// Adapt Forel’s fingerprint and cached path comparison for exclusions only.

import Foundation

/// A replaced or remounted folder needs an explicit new session. Never treat
/// the entire contents of its replacement as new arrivals.
struct WatchRoot: Sendable {
    private let path: String
    private let identity: Identity
    let stamp: FolderStamp

    init(folder: WatchedFolder) throws {
        let directory = try Directory(folder.path, expected: folder.selection)
        self.path = folder.path
        self.identity = directory.identity
        self.stamp = directory.stamp
    }

    private func reopen() throws -> Directory {
        let directory = try Directory(path, expected: stamp)
        guard directory.identity == identity else { throw WatchFailure.inaccessible }
        return directory
    }

    func current(_ name: String, includeBusy: Bool = false) throws -> Snapshot? {
        try reopen().readyFile(name, includeBusy: includeBusy)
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

extension Snapshot {
    /// A device number may change across mounts. The selected folder itself
    /// is verified before this comparison, so compare inode and birth time.
    func sameFile(as other: Snapshot) -> Bool {
        identity.inode == other.identity.inode && birth == other.birth
    }

    /// As in Forel's FileFingerprint, an attribute change alone (e.g. a
    /// Finder tag) shouldn't cause a failed move to run again.
    func unchanged(as other: Snapshot) -> Bool {
        sameFile(as: other) && size == other.size && modified == other.modified
    }
}

/// Save names only for files involved in an undo or failed move. The separate
/// baseline contains digests only. An exclusion doesn't affect manual runs.
public struct WatchExclusion: Codable, Sendable, Equatable {
    public let folderID: UUID
    public let filename: String
    public let restored: Bool
    private let fingerprint: Snapshot

    init(folderID: UUID, filename: String, restored: Bool, fingerprint: Snapshot) {
        self.folderID = folderID
        self.filename = filename
        self.restored = restored
        self.fingerprint = fingerprint
    }

    public static func capture(_ folder: WatchedFolder, filename: String,
                               restored: Bool = true) throws -> WatchExclusion? {
        let directory = try Directory(folder.path, expected: folder.selection)
        guard let item = try directory.readyFile(filename, includeBusy: true) else { return nil }
        return WatchExclusion(folderID: folder.id, filename: filename, restored: restored, fingerprint: item)
    }

    public func isCurrent(in folder: WatchedFolder) throws -> Bool {
        guard folderID == folder.id else { return false }
        let directory = try Directory(folder.path, expected: folder.selection)
        guard let item = try directory.readyFile(filename, includeBusy: true) else { return false }
        return matches(item)
    }

    func matches(_ item: Snapshot) -> Bool {
        restored ? fingerprint.sameFile(as: item) : fingerprint.unchanged(as: item)
    }
}
