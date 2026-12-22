import Darwin
import Foundation

/// Coordinate Finder/login launches with the brief interval when the helper owns the app.
/// The kernel drops the lock even if either process crashes. Keep the inode between runs.
public final class UpdateLock {
    private let descriptor: Int32

    public init?(directory: URL = .temporaryDirectory, bundleIdentifier: String = "local.FolderRules.app") {
        let path = directory.appending(component: "\(bundleIdentifier).update.lock").path
        let fd = open(path, O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_RDWR, 0o600)
        // The 1.4 app holds a shared lock here. Take the exclusive lock for
        // both binaries so an older process cannot straddle store migration.
        guard fd >= 0 else { return nil }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return nil
        }
        descriptor = fd
    }

    public func unlock() {
        if descriptor >= 0 { flock(descriptor, LOCK_UN) }
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }
}
