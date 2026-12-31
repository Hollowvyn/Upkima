import Darwin
import FileSafety
import Foundation
import RuleCore

/// Trash is an authorized destination and undo source only. Do not probe
/// repository markers inside Trash or change its privacy model.
func ruleLocationProtectionReason(_ path: String, asWatched: Bool = false,
                                  userProtectedDirectories: [String] = []) -> String? {
    let components = path.split(separator: "/")
    if let trash = components.firstIndex(where: { [".trash", ".trashes"].contains($0.lowercased()) }) {
        if asWatched { return "Choose a source outside macOS Trash." }
        if let reason = ApplicationPathProtection.reason(for: path, userProtectedDirectories: userProtectedDirectories) {
            return reason
        }
        let parent = "/" + components[..<trash].joined(separator: "/")
        return ApplicationPathProtection.repositoryReason(in: parent)
    }
    return ApplicationPathProtection.reason(for: path, userProtectedDirectories: userProtectedDirectories)
        ?? ApplicationPathProtection.repositoryReason(in: path)
}

extension Directory {
    /// Recheck the actual pinned directory rather than trusting a preview's
    /// path after a rename or move. F_GETPATH is metadata-only.
    func currentPath() throws -> String {
        var bytes = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let result: Int32 = bytes.withUnsafeMutableBytes { buffer in
            guard let address = buffer.baseAddress else { return -1 }
            return fcntl(fd, F_GETPATH, address)
        }
        guard result == 0, let end = bytes.firstIndex(of: 0), end > 0,
              let path = String(bytes: bytes[..<end], encoding: .utf8) else {
            throw RuleError("Couldn’t verify the folder’s current location. Select it again.")
        }
        var metadata = stat()
        guard lstat(path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR, Identity(metadata) == identity else {
            throw RuleError("The folder’s location changed. Select it again.")
        }
        return path
    }

    func ruleProtectionReason(asWatched: Bool = false, userProtectedDirectories: [String] = []) throws -> String? {
        ruleLocationProtectionReason(try currentPath(), asWatched: asWatched, userProtectedDirectories: userProtectedDirectories)
    }

    func requireRuleEndpoint(_ name: String, asWatched: Bool = false, userProtectedDirectories: [String] = []) throws {
        let path = try currentPath()
        if let reason = ruleLocationProtectionReason(path, asWatched: asWatched, userProtectedDirectories: userProtectedDirectories)
            ?? ApplicationPathProtection.reason(for: name)
            ?? ApplicationPathProtection.userProtectionReason(for: path + "/" + name, userProtectedDirectories: userProtectedDirectories) {
            throw RuleError(reason)
        }
    }

    /// Preview may explain why a visible app bundle is protected without
    /// descending into it. Hidden files and symlinks remain excluded.
    func visibleForProtectionReview(_ name: String) throws -> Bool {
        guard Engine.safeName(name) else { return false }
        var item = stat()
        guard fstatat(fd, name, &item, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return false }
            throw fileError("Can’t inspect a file in this folder")
        }
        let kind = item.st_mode & S_IFMT
        return (kind == S_IFREG || kind == S_IFDIR) && item.st_flags & UInt32(UF_HIDDEN) == 0
    }
}
