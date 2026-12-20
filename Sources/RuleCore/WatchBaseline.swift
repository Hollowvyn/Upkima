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

// Modified for Folder Rules, 2026-12-19. Adapt Forel's watched-path identity
// checks to a single bounded checkpoint per folder. No paths, file contents
// or last-modified times are needed for new-arrivals-only monitoring.

import CryptoKit
import Foundation

/// The Store encrypts these digests and consumes them on the next launch.
/// Never save a partial set. It could misclassify older files as new arrivals.
public struct WatchBaseline: Codable, Sendable, Equatable {
    public static let limit = 10_000
    public let folderID: UUID
    public let overflow: Bool
    private let root: Data
    private let identities: Set<Data>

    init(folderID: UUID, stamp: FolderStamp, observed: [String: Snapshot]) {
        self.folderID = folderID
        self.root = Self.rootDigest(stamp)
        self.overflow = observed.count > Self.limit
        self.identities = overflow ? [] : Set(observed.map { name, file in Self.digest(name, file) })
    }

    func applies(to folderID: UUID, stamp: FolderStamp) -> Bool {
        !overflow && self.folderID == folderID && root == Self.rootDigest(stamp)
            && identities.count <= Self.limit && identities.allSatisfy { $0.count == SHA256.Digest.byteCount }
    }

    func contains(_ name: String, _ file: Snapshot) -> Bool {
        identities.contains(Self.digest(name, file))
    }

    private static func rootDigest(_ stamp: FolderStamp) -> Data {
        let key = "folder:\(stamp.inode):\(stamp.seconds):\(stamp.nanos)"
        return Data(SHA256.hash(data: Data(key.utf8)))
    }

    private static func digest(_ name: String, _ file: Snapshot) -> Data {
        // Match Snapshot.sameFile and Swift's canonical Unicode equivalence.
        // A new inode counts as a new arrival, an in-place edit does not.
        let key = "file:\(file.identity.inode):\(file.birth[0]):\(file.birth[1]):\(name.precomposedStringWithCanonicalMapping)"
        return Data(SHA256.hash(data: Data(key.utf8)))
    }
}
