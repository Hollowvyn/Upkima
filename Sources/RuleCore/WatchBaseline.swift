import CryptoKit
import Foundation

/// A complete set of identities safe to skip after a clean quit. Never use a
/// partial set, as a missing entry authorizes processing a new arrival.
public struct WatchBaseline: Codable, Sendable, Equatable {
    public static let limit = 10_000
    public let folderID: UUID
    public let overflow: Bool
    private let identities: Set<Data>
    private let root: Data

    init(folderID: UUID, stamp: FolderStamp, observed: [String: Snapshot]) {
        self.folderID = folderID
        root = Self.digest(stamp)
        overflow = observed.count > Self.limit
        identities = overflow ? [] : Set(observed.map(Self.digest))
    }

    func applies(to folderID: UUID, stamp: FolderStamp) -> Bool {
        !overflow && self.folderID == folderID && root == Self.digest(stamp)
            && identities.count <= Self.limit && identities.allSatisfy { $0.count == SHA256.Digest.byteCount }
    }

    func contains(_ name: String, _ file: Snapshot) -> Bool {
        identities.contains(Self.digest(name, file))
    }

    // Storage v1 uses decimal inode and birth time fields. The volume's
    // device number can change between launches. A rename counts as new.
    private static func digest(_ stamp: FolderStamp) -> Data {
        let record = "folder:\(stamp.inode):\(stamp.seconds):\(stamp.nanos)"
        return Data(SHA256.hash(data: Data(record.utf8)))
    }

    private static func digest(_ name: String, _ file: Snapshot) -> Data {
        let born = file.birth.map(String.init).joined(separator: ":")
        let record = "file:\(file.identity.inode):\(born):\(name.precomposedStringWithCanonicalMapping)"
        return Data(SHA256.hash(data: Data(record.utf8)))
    }
}
