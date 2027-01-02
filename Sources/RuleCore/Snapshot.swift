import Foundation

package struct Identity: Codable, Equatable, Sendable {
    package let device: Int32
    package let inode: UInt64

    package init(device: Int32, inode: UInt64) {
        self.device = device
        self.inode = inode
    }
}

/// Keep filesystem precision for identity and ranking. The store already
/// encodes each timestamp as [seconds, nanoseconds] in receipts and exclusions.
package struct FileTimestamp: Codable, Comparable, Sendable {
    package let seconds: Int
    package let nanoseconds: Int

    package init(seconds: Int, nanoseconds: Int) {
        self.seconds = seconds
        self.nanoseconds = nanoseconds
    }

    package static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.seconds, lhs.nanoseconds) < (rhs.seconds, rhs.nanoseconds)
    }

    package init(from decoder: any Decoder) throws {
        var pair = try decoder.unkeyedContainer()
        seconds = try pair.decode(Int.self)
        nanoseconds = try pair.decode(Int.self)
        guard pair.isAtEnd else {
            throw DecodingError.dataCorruptedError(in: pair, debugDescription: "Expected a timestamp pair.")
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var pair = encoder.unkeyedContainer()
        try pair.encode(seconds)
        try pair.encode(nanoseconds)
    }
}

package struct Snapshot: Codable, Equatable, Sendable {
    package let identity: Identity
    package let size: Int64
    package let birth, modified, changed: FileTimestamp
    /// Filesystem Date Added, queried only for rules using arrival or capture clocks.
    package var arrivalDate: Date?
    /// Last-opened metadata is transient. Never include it in a receipt, queue or checkpoint.
    package var lastOpened: Date?

    private enum CodingKeys: String, CodingKey {
        case identity, size, birth, modified, changed, arrivalDate
    }

    package init(identity: Identity, size: Int64, birth: FileTimestamp, modified: FileTimestamp, changed: FileTimestamp) {
        self.identity = identity
        self.size = size
        self.birth = birth
        self.modified = modified
        self.changed = changed
    }

    // Date Added is evaluation evidence, not part of the existing persisted
    // move fingerprint. A live time-sensitive preview verifies it again.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.identity == rhs.identity && lhs.size == rhs.size && lhs.birth == rhs.birth &&
        lhs.modified == rhs.modified && lhs.changed == rhs.changed
    }

    package var creationDate: Date {
        Date(timeIntervalSince1970: Double(birth.seconds) + Double(birth.nanoseconds) / 1_000_000_000)
    }

    package var modificationDate: Date {
        Date(timeIntervalSince1970: Double(modified.seconds) + Double(modified.nanoseconds) / 1_000_000_000)
    }
}

extension Snapshot {
    package func sameFile(as other: Snapshot) -> Bool {
        FileOrigin(self) == FileOrigin(other)
    }

    package func unchanged(as other: Snapshot) -> Bool {
        sameFile(as: other) && size == other.size && modified == other.modified && changed == other.changed
    }

    /// Renaming can advance ctime. All preflight checks use full equality.
    package func matchesAcrossRename(_ other: Snapshot) -> Bool {
        identity == other.identity && birth == other.birth && size == other.size && modified == other.modified
    }
}
