import Darwin
import Foundation

/// Reopen by path for every scan so replacing a folder cannot silently
/// redirect the watch to a different directory.
struct WatchRoot: Sendable {
    let stamp: FolderStamp
    private let path: String
    private let identity: Identity

    init(folder: WatchedFolder) throws {
        path = folder.path
        let chosen = try Directory(path, expected: folder.selection)
        stamp = chosen.stamp
        identity = chosen.identity
    }

    private func open() throws -> Directory {
        let dir = try Directory(path, expected: stamp)
        guard dir.identity == identity else { throw WatchFailure.inaccessible }
        return dir
    }

    func current(_ name: String, includeBusy: Bool = false) throws -> Snapshot? {
        try open().readyFile(name, includeBusy: includeBusy)
    }

    func verifies(_ plan: Plan) throws -> Bool {
        let dir = try open()
        guard plan.root == dir.identity,
              try dir.readyFile(plan.source.lastPathComponent) == plan.original else { return false }
        for (name, expected) in plan.retained {
            if try dir.readyFile(name) != expected { return false }
        }
        return true
    }

    struct Inventory: Sendable {
        let request: ScanRequest
        let present: Set<String>
        let ready: [String: Snapshot]
    }

    func snapshot() throws -> [String: Snapshot] {
        try inventory().ready
    }

    /// A fresh new-files-only watch has no eligibility decisions to make.
    /// Keep only origins, avoiding a parallel inventory of full snapshots.
    func initialOrigins() throws -> [String: FileOrigin] {
        let dir = try open()
        let children = try dir.list()
        var origins = [String: FileOrigin](minimumCapacity: children.count)
        for name in children {
            try Task.checkCancellation()
            if let file = try dir.readyFile(name) { origins[name] = FileOrigin(file) }
        }
        _ = try open()
        return origins
    }

    func inventory(_ request: ScanRequest = .full, skipping protected: [String: FileOrigin] = [:]) throws -> Inventory {
        let dir = try open()
        if case .items(let names) = request {
            var files: [String: Snapshot] = [:]
            var present = Set<String>()
            for name in names {
                try Task.checkCancellation()
                // Never turn an event path into an unchecked relative lookup.
                guard !name.isEmpty, !name.contains("/"), !name.utf8.contains(0),
                      name != ".", name != ".." else { return try inventory() }
                if let file = try dir.readyFile(name) {
                    guard dir.hasExactName(name) else { return try inventory() }
                    files[name] = file
                    present.insert(name)
                } else if try !dir.vacant(name) {
                    present.insert(name)
                }
            }
            _ = try open()
            return Inventory(request: request, present: present, ready: files)
        }
        let children = try dir.list()
        var files: [String: Snapshot] = [:]
        files.reserveCapacity(max(0, children.count - protected.count))
        for name in children {
            try Task.checkCancellation()
            // No rule can act on this identity or use it for ranking. Recheck
            // its existence on every pass, but skip the five transfer probes.
            if let origin = protected[name], dir.stillContains(name, origin: origin) { continue }
            if let file = try dir.readyFile(name) {
                files[name] = file
            }
        }
        _ = try open()
        return Inventory(request: .full, present: Set(children), ready: files)
    }
}

private extension Directory {
    func stillContains(_ name: String, origin: FileOrigin) -> Bool {
        var metadata = stat()
        guard fstatat(fd, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0,
              metadata.st_mode & S_IFMT == S_IFREG else { return false }
        return metadata.st_ino == origin.inode && FileTimestamp(metadata.st_birthtimespec) == origin.birth
    }

    /// A differently cased path could resolve to a protected file. Confirm
    /// its directory spelling without opening the file or following a link.
    /// On unsupported volumes fall back to the normal directory listing.
    func hasExactName(_ name: String) -> Bool {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_NAME)
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Int(MAXPATHLEN) + 16) { bytes in
            guard getattrlistat(fd, name, &attributes, bytes.baseAddress, bytes.count, UInt(FSOPT_NOFOLLOW)) == 0
            else { return false }
            let data = UnsafeRawBufferPointer(bytes)
            let length = Int(data.loadUnaligned(as: UInt32.self))
            let header = MemoryLayout<UInt32>.size
            guard length >= header + MemoryLayout<attrreference_t>.size, length <= bytes.count else { return false }
            let ref = data.loadUnaligned(fromByteOffset: header, as: attrreference_t.self)
            let start = header + Int(ref.attr_dataoffset)
            let end = start + Int(ref.attr_length)
            guard start >= header + MemoryLayout<attrreference_t>.size, end > start,
                  end <= length, bytes[end - 1] == 0 else { return false }
            return String(bytes: bytes[start..<(end - 1)], encoding: .utf8) == name
        }
    }
}

extension Snapshot {
    func sameFile(as other: Snapshot) -> Bool {
        FileOrigin(self) == FileOrigin(other)
    }

    func unchanged(as other: Snapshot) -> Bool {
        sameFile(as: other) && size == other.size && modified == other.modified && changed == other.changed
    }
}

public struct WatchExclusion: Codable, Sendable, Equatable {
    public let folderID: UUID
    public let filename: String
    public let restored: Bool
    let fingerprint: Snapshot

    init(folderID: UUID, filename: String, restored: Bool, fingerprint: Snapshot) {
        self.folderID = folderID
        self.filename = filename
        self.restored = restored
        self.fingerprint = fingerprint
    }

    public static func capture(_ folder: WatchedFolder, filename: String,
                               restored: Bool = true) throws -> WatchExclusion? {
        let root = try WatchRoot(folder: folder)
        guard let file = try root.current(filename, includeBusy: true) else { return nil }
        return Self(folderID: folder.id, filename: filename, restored: restored, fingerprint: file)
    }

    public func isCurrent(in folder: WatchedFolder) throws -> Bool {
        guard folder.id == folderID else { return false }
        return try WatchRoot(folder: folder).current(filename, includeBusy: true).map(matches) ?? false
    }

    func matches(_ item: Snapshot) -> Bool {
        // Edits to an undone file preserve the user's choice. Edits to a
        // failed file allow a retry as soon as the new version settles.
        restored ? item.sameFile(as: fingerprint) : item.unchanged(as: fingerprint)
    }
}
