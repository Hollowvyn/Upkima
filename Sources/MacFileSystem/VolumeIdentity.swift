import Darwin
import Foundation
import RuleCore

extension Directory {
    /// Verify the volume containing the descriptor itself. A normal directory
    /// left beneath /Volumes must never stand in for an absent mount.
    static func volumeID(_ fd: Int32, path: String) throws -> String? {
        guard path.hasPrefix("/Volumes/") else { return nil }
        var info = statfs()
        guard fstatfs(fd, &info) == 0 else { throw fileError("Cannot verify the selected volume") }
        let mount = withUnsafeBytes(of: &info.f_mntonname) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
        guard mount.hasPrefix("/Volumes/"), path == mount || path.hasPrefix(mount + "/") else {
            throw RuleError("Reconnect the original volume before selecting this folder.")
        }
        let location = URL(filePath: mount, directoryHint: .isDirectory)
        let values = try location.resourceValues(forKeys: [.volumeUUIDStringKey])
        var check = stat()
        guard lstat(mount, &check) == 0, matchesDevice(fd, check.st_dev) else {
            throw RuleError("The selected volume changed while opening the folder.")
        }
        return values.volumeUUIDString
    }

    private static func matchesDevice(_ fd: Int32, _ device: dev_t) -> Bool {
        var item = stat()
        return fstat(fd, &item) == 0 && item.st_dev == device
    }
}

extension WatchedFolder {
    package var volumeMount: String? {
        guard selection?.volumeID != nil, path.hasPrefix("/Volumes/"),
              let name = path.split(separator: "/").dropFirst().first else { return nil }
        return "/Volumes/" + name
    }

    package var volumeIsOffline: Bool {
        guard let mount = volumeMount else { return false }
        var root = stat(), parent = stat()
        guard lstat(mount, &root) == 0 else { return errno == ENOENT || errno == ENXIO }
        return lstat("/Volumes", &parent) == 0 && root.st_dev == parent.st_dev
    }
}
