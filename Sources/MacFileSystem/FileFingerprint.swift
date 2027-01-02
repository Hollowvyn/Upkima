import Darwin
import Foundation
import RuleCore

/// Reopen by path for every scan so replacing a folder cannot silently
/// redirect the watch to a different directory.
package struct WatchRoot: Sendable {
    let stamp: FolderStamp
    private var folder: WatchedFolder
    mutating func updateRules(_ rules: [Rule]) { folder.rules = rules }
    private let path: String
    private let identity: Identity
    private let userProtectedDirectories: @Sendable () throws -> [String]

    package init(folder: WatchedFolder, userProtectedDirectories: @escaping @Sendable () throws -> [String] = { [] }) throws {
        self.folder = folder
        path = folder.path
        let chosen = try Directory(path, expected: folder.selection)
        stamp = chosen.stamp
        identity = chosen.identity
        self.userProtectedDirectories = userProtectedDirectories
    }

    private func open() throws -> Directory {
        let dir = try Directory(path, expected: stamp)
        guard dir.identity == identity else { throw WatchFailure.inaccessible }
        return dir
    }

    func current(_ name: String, includeBusy: Bool = false) throws -> Snapshot? {
        var parent = try open()
        let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let leaf = parts.last, parts.count <= 11 else { return nil }
        var url = URL(filePath: path)
        for child in parts.dropLast() {
            url.append(component: child)
            parent = try parent.visibleChild(child, at: url)
        }
        return try parent.readyFile(leaf, includeBusy: includeBusy)
    }

    func verifies(_ plan: Plan) throws -> Bool {
        let root = try open()
        let dir = try plan.nested?.verifiedDirectory() ?? root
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
        let markers: Set<String>
    }

    private func transferMarker(_ name: String) -> Bool {
        let suffix = (name as NSString).pathExtension.lowercased()
        return !suffix.isEmpty && SystemFileFilter.transferMarkers.contains("." + suffix)
    }

    package func snapshot() throws -> [String: Snapshot] {
        try inventory().ready
    }

    /// A fresh new-files-only watch has no eligibility decisions to make.
    /// Keep only origins, avoiding a parallel inventory of full snapshots.
    func initialOrigins() throws -> [String: FileOrigin] {
        if folder.recursionDepth != nil {
            return try inventory().ready.mapValues(FileOrigin.init)
        }
        let dir = try open()
        if let reason = try dir.ruleProtectionReason(asWatched: true, userProtectedDirectories: userProtectedDirectories()) {
            throw RuleError(reason)
        }
        let children = try dir.list()
        var origins = [String: FileOrigin](minimumCapacity: children.count)
        for name in children {
            try Task.checkCancellation()
            if let file = try dir.readyFile(name) { origins[name] = FileOrigin(file) }
        }
        _ = try open()
        return origins
    }

    func inventory(_ request: ScanRequest = .full, skipping protected: [String: FileOrigin] = [:], readArrival: Bool = false, readOpened: Bool = false) throws -> Inventory {
        let dir = try open()
        if let reason = try dir.ruleProtectionReason(asWatched: true, userProtectedDirectories: userProtectedDirectories()) {
            throw RuleError(reason)
        }
        if folder.recursionDepth != nil {
            var top = folder
            top.recursionDepth = nil
            let exclusions = try userProtectedDirectories()
            let first = try WatchRoot(folder: top, userProtectedDirectories: { exclusions })
                .inventory(readArrival: readArrival, readOpened: readOpened)
            var present = first.present
            var ready = first.ready
            var markers = first.markers
            try folder.walkChildren(protected: exclusions) { child, node in
                let inventory = try WatchRoot(folder: child, userProtectedDirectories: { exclusions })
                    .inventory(readArrival: readArrival, readOpened: readOpened)
                present.formUnion(inventory.present.map { node.prefix + $0 })
                for (key, value) in inventory.ready { ready[node.prefix + key] = value }
                markers.formUnion(inventory.markers.map { node.prefix + $0 })
            }
            _ = try open()
            return Inventory(request: .full, present: present, ready: ready, markers: markers)
        }
        if case .items(let names) = request {
            var files: [String: Snapshot] = [:]
            var present = Set<String>()
            for name in names {
                try Task.checkCancellation()
                // Never turn an event path into an unchecked relative lookup.
                guard !name.isEmpty, !name.contains("/"), !name.utf8.contains(0),
                      name != ".", name != ".." else { return try inventory(readArrival: readArrival, readOpened: readOpened) }
                if let file = try dir.readyFile(name, readArrival: readArrival, readOpened: readOpened) {
                    guard dir.hasExactName(name) else { return try inventory(readArrival: readArrival, readOpened: readOpened) }
                    files[name] = file
                    present.insert(name)
                } else if try !dir.vacant(name) {
                    present.insert(name)
                }
            }
            _ = try open()
            return Inventory(request: request, present: present, ready: files,
                             markers: Set(present.filter { files[$0] == nil && transferMarker($0) }))
        }
        let children = try dir.list()
        var files: [String: Snapshot] = [:]
        var markers = Set<String>()
        files.reserveCapacity(max(0, children.count - protected.count))
        for name in children {
            try Task.checkCancellation()
            // No rule can act on this identity or use it for ranking. Recheck
            // its existence on every pass, but skip the five transfer probes.
            if let origin = protected[name], dir.stillContains(name, origin: origin) { continue }
            if let file = try dir.readyFile(name, readArrival: readArrival, readOpened: readOpened) {
                files[name] = file
            } else if transferMarker(name) { markers.insert(name) }
        }
        _ = try open()
        return Inventory(request: .full, present: Set(children), ready: files, markers: markers)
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

extension WatchExclusion {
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
}
