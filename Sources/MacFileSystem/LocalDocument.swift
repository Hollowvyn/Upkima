import Darwin
import Foundation
import RuleCore

/// Providers only see a pinned, eligible source after local consent and cheap filters.
typealias DocumentReader = (Directory, String, Snapshot) -> String?

func readLocalText(_ parent: Directory, _ name: String, _ expected: Snapshot) -> String? {
    var info = stat()
    func eligible() -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 &&
        info.st_flags & UInt32(SF_DATALESS | UF_HIDDEN) == 0 && Snapshot(info) == expected
    }
    var volume = statfs()
    guard fstatfs(parent.fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
          Engine.safeName(name), DocumentMatch.formats.contains((name as NSString).pathExtension.lowercased()),
          (1...DocumentMatch.limit).contains(expected.size),
          fstatat(parent.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, eligible() else { return nil }
    let handle = openat(parent.fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard handle >= 0 else { return nil }
    defer { close(handle) }
    guard fstat(handle, &info) == 0, eligible() else { return nil }
    var bytes = [UInt8](repeating: 0, count: Int(expected.size))
    let count = bytes.withUnsafeMutableBytes { read(handle, $0.baseAddress, $0.count) }
    guard count == bytes.count, !bytes.contains(0), fstat(handle, &info) == 0, eligible(),
          (try? parent.readyFile(name)) == expected else { return nil }
    return String(bytes: bytes, encoding: .utf8)
}
