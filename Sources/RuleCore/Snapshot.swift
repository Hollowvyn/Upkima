import Darwin
import Foundation

struct Identity: Codable, Equatable, Sendable {
    let device: dev_t
    let inode: ino_t

    init(_ item: stat) {
        device = item.st_dev
        inode = item.st_ino
    }
}

/// Keep filesystem precision for identity and ranking. The store already
/// encodes each timestamp as [seconds, nanoseconds] in receipts and exclusions.
struct FileTimestamp: Codable, Comparable, Sendable {
    let seconds: Int
    let nanoseconds: Int

    init(_ time: timespec) {
        seconds = time.tv_sec
        nanoseconds = time.tv_nsec
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.seconds, lhs.nanoseconds) < (rhs.seconds, rhs.nanoseconds)
    }

    init(from decoder: any Decoder) throws {
        var pair = try decoder.unkeyedContainer()
        seconds = try pair.decode(Int.self)
        nanoseconds = try pair.decode(Int.self)
        guard pair.isAtEnd else {
            throw DecodingError.dataCorruptedError(in: pair, debugDescription: "Expected a timestamp pair.")
        }
    }

    func encode(to encoder: any Encoder) throws {
        var pair = encoder.unkeyedContainer()
        try pair.encode(seconds)
        try pair.encode(nanoseconds)
    }
}

package struct Snapshot: Codable, Equatable, Sendable {
    let identity: Identity
    let size: off_t
    let birth, modified, changed: FileTimestamp

    init(_ item: stat) {
        identity = Identity(item)
        size = item.st_size
        birth = FileTimestamp(item.st_birthtimespec)
        modified = FileTimestamp(item.st_mtimespec)
        changed = FileTimestamp(item.st_ctimespec)
    }

    var modificationDate: Date {
        Date(timeIntervalSince1970: Double(modified.seconds) + Double(modified.nanoseconds) / 1_000_000_000)
    }
}
