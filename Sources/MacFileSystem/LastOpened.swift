import Darwin
import Foundation
import RuleCore

extension Directory {
    /// Read only the macOS last-used timestamp on the regular file already inspected.
    /// A POSIX access time can be advanced by a scanner and is never a substitute.
    func lastOpened(_ name: String, expected: Snapshot) -> Date? {
        let handle = openat(fd, name, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard handle >= 0 else { return nil }
        defer { close(handle) }
        var info = stat()
        guard fstat(handle, &info) == 0, info.st_mode & S_IFMT == S_IFREG, Snapshot(info) == expected else { return nil }
        var value = timespec()
        let length = MemoryLayout<timespec>.size
        guard fgetxattr(handle, "com.apple.lastuseddate#PS", &value, length, 0, 0) == length,
              value.tv_sec > 0, (0..<1_000_000_000).contains(value.tv_nsec),
              fstat(handle, &info) == 0, Snapshot(info) == expected else { return nil }
        return Date(timeIntervalSince1970: Double(value.tv_sec) + Double(value.tv_nsec) / 1_000_000_000)
    }
}
