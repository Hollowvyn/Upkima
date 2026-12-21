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
        let present: Set<String>
        let ready: [String: Snapshot]
    }

    func snapshot() throws -> [String: Snapshot] {
        try inventory().ready
    }

    func inventory() throws -> Inventory {
        let dir = try open()
        let children = try dir.list()
        var files: [String: Snapshot] = [:]
        files.reserveCapacity(children.count)
        for name in children {
            try Task.checkCancellation()
            if let file = try dir.readyFile(name) {
                files[name] = file
            }
        }
        _ = try open()
        return Inventory(present: Set(children), ready: files)
    }
}

extension Snapshot {
    func sameFile(as other: Snapshot) -> Bool {
        identity.inode == other.identity.inode && birth == other.birth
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
