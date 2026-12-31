import Darwin
import Foundation

/// An on-demand logical size estimate for a single reviewed bundle. It never
/// reads file contents, follows links or estimates how much APFS will reclaim.
package enum ApplicationBundleSize {
    package static func estimate(_ app: InstalledApplication, entryLimit: Int = 100_000) async throws -> Int64? {
        try Task.checkCancellation()
        // Directory enumeration is synchronous filesystem I/O. Keep it off
        // the UI actor and explicitly forward cancellation to the worker.
        let worker = Task.detached(priority: .utility) {
            try inspect(app, entryLimit: entryLimit)
        }
        return try await withTaskCancellationHandler {
            let result = try await worker.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            worker.cancel()
        }
    }

    private static func inspect(_ app: InstalledApplication, entryLimit: Int) throws -> Int64? {
        try Task.checkCancellation()
        guard entryLimit > 0, app.metadataComplete, app.location != .runningOutsideRoots,
              app.url.pathExtension.lowercased() == "app",
              let expected = app.identity,
              let root = ApplicationDataIdentity.read(at: app.url), root.isDirectory, root.file == expected,
              let components = ApplicationDataIdentity.physicalComponents(of: app.url) else { return nil }
        let fd = open("/" + components.joined(separator: "/"), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, ApplicationFileIdentity(metadata: metadata) == expected else {
            close(fd)
            return nil
        }

        var traversal = Traversal(device: expected.device, entryLimit: min(entryLimit, 100_000))
        guard try traversal.walk(fd, expecting: metadata, depth: 0),
              ApplicationDataIdentity.read(at: app.url) == root else { return nil }
        try Task.checkCancellation()
        return traversal.bytes
    }

    private struct Traversal {
        let device: Int32
        let entryLimit: Int
        var bytes: Int64 = 0
        private var visited = 0
        private var hardLinks: Set<ApplicationFileIdentity> = []

        init(device: Int32, entryLimit: Int) {
            self.device = device
            self.entryLimit = entryLimit
        }

        /// Takes ownership of fd, including when the directory cannot be read.
        mutating func walk(_ fd: Int32, expecting expected: stat, depth: Int) throws -> Bool {
            var before = stat()
            guard depth <= 64, fstat(fd, &before) == 0,
                  before.st_mode & S_IFMT == S_IFDIR, before.st_dev == device,
                  sameDirectory(before, expected), let stream = fdopendir(fd) else {
                close(fd)
                return false
            }
            defer { closedir(stream) }

            while true {
                try Task.checkCancellation()
                errno = 0
                guard let entry = readdir(stream) else {
                    guard errno == 0 else { return false }
                    break
                }
                let length = Int(entry.pointee.d_namlen)
                guard let name = withUnsafeBytes(of: &entry.pointee.d_name, {
                    String(bytes: $0.prefix(length), encoding: .utf8)
                }) else { return false }
                if name == "." || name == ".." { continue }
                visited += 1
                guard visited <= entryLimit else { return false }

                var item = stat()
                guard fstatat(fd, name, &item, AT_SYMLINK_NOFOLLOW) == 0,
                      item.st_dev == device, item.st_ino == entry.pointee.d_ino else { return false }
                switch item.st_mode & S_IFMT {
                case S_IFLNK:
                    // Frameworks commonly contain relative symbolic links.
                    // Only real regular files reached within this bundle count.
                    continue
                case S_IFDIR:
                    let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard child >= 0, try walk(child, expecting: item, depth: depth + 1) else { return false }
                case S_IFREG:
                    if item.st_nlink > 1, !hardLinks.insert(ApplicationFileIdentity(metadata: item)).inserted {
                        continue
                    }
                    let (total, overflow) = bytes.addingReportingOverflow(item.st_size)
                    guard item.st_size >= 0, !overflow else { return false }
                    bytes = total
                default:
                    return false
                }
            }

            var after = stat()
            return fstat(fd, &after) == 0 && sameDirectory(before, after)
        }

        private func sameDirectory(_ lhs: stat, _ rhs: stat) -> Bool {
            ApplicationFileIdentity(metadata: lhs) == ApplicationFileIdentity(metadata: rhs) &&
                lhs.st_mode == rhs.st_mode && lhs.st_uid == rhs.st_uid && lhs.st_gid == rhs.st_gid &&
                lhs.st_size == rhs.st_size && lhs.st_nlink == rhs.st_nlink &&
                lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec &&
                lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec && lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
        }
    }
}
