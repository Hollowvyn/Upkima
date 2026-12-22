import CryptoKit
import Foundation

/// An in-place edit does not revoke baseline or undo protection. Store only
/// the two identity fields used across launches, once per protected name.
package struct FileOrigin: Sendable, Equatable {
    package let inode: ino_t
    package let birth: FileTimestamp

    package init(_ file: Snapshot) {
        inode = file.identity.inode
        birth = file.birth
    }
}

/// A complete set of identities safe to skip after a clean quit. Never use a
/// partial set, as a missing entry authorizes processing a new arrival.
public struct WatchBaseline: Codable, Sendable, Equatable {
    public static let limit = 10_000
    public let folderID: UUID
    public let overflow: Bool
    private let identities: Set<Data>
    private let root: Data

    package init(folderID: UUID, stamp: FolderStamp, observed: [String: Snapshot]) {
        self.init(folderID: folderID, stamp: stamp, protected: observed.mapValues(FileOrigin.init))
    }

    package init(folderID: UUID, stamp: FolderStamp, protected: [String: FileOrigin]) {
        self.folderID = folderID
        root = Self.digest(stamp)
        overflow = protected.count > Self.limit
        identities = overflow ? [] : Set(protected.lazy.map(Self.digest))
    }

    package func applies(to folderID: UUID, stamp: FolderStamp) -> Bool {
        !overflow && self.folderID == folderID && root == Self.digest(stamp)
            && identities.count <= Self.limit && identities.allSatisfy { $0.count == SHA256.Digest.byteCount }
    }

    package func contains(_ name: String, _ file: Snapshot) -> Bool {
        identities.contains(Self.digest(name, FileOrigin(file)))
    }

    // Storage v1 uses decimal inode and birth time fields. The volume's
    // device number can change between launches. A rename counts as new.
    private static func digest(_ stamp: FolderStamp) -> Data {
        let record = "folder:\(stamp.inode):\(stamp.seconds):\(stamp.nanos)"
        return Data(SHA256.hash(data: Data(record.utf8)))
    }

    private static func digest(_ name: String, _ file: FileOrigin) -> Data {
        let born = "\(file.birth.seconds):\(file.birth.nanoseconds)"
        let record = "file:\(file.inode):\(born):\(name.precomposedStringWithCanonicalMapping)"
        return Data(SHA256.hash(data: Data(record.utf8)))
    }
}
