import CryptoKit
import Darwin
import Foundation

package struct ApplicationBundleFingerprint: Codable, Equatable, Sendable {
    package let schema: Int
    package let digest: String
    package let entryCount: Int
    package let regularBytes: Int64
    package let attributeBytes: Int64

    package init(schema: Int = 1, digest: String, entryCount: Int, regularBytes: Int64, attributeBytes: Int64) {
        self.schema = schema
        self.digest = digest
        self.entryCount = entryCount
        self.regularBytes = regularBytes
        self.attributeBytes = attributeBytes
    }
}

/// ZIP tools can transform quarantine values. Keep the exact original values
/// in the verified manifest and restore them on private extracted objects.
package struct ArchiveQuarantineAttribute: Codable, Equatable, Sendable {
    package let pathComponents: [String]
    package let value: Data

    package init(pathComponents: [String], value: Data) {
        self.pathComponents = pathComponents
        self.value = value
    }
}

package enum ApplicationArchiveError: LocalizedError, Equatable, Sendable {
    case invalidSource
    case workspaceChanged
    case changedSource
    case unsupportedEntry
    case limitExceeded
    case metadataUnavailable
    case archiveFailed
    case integrityMismatch
    case timeout
    case ioFailure

    package var errorDescription: String? {
        switch self {
        case .invalidSource: "The selected application bundle could not be verified."
        case .workspaceChanged: "The private archive workspace is unavailable, changed, or contains another item."
        case .changedSource: "The application changed during backup. Review it again before retrying."
        case .unsupportedEntry: "The bundle contains an unsupported file type, hard link, path, or mounted filesystem."
        case .limitExceeded: "The archive exceeded the supported verification size or entry limit."
        case .metadataUnavailable: "Required file permissions or metadata could not be preserved and verified."
        case .archiveFailed: "The macOS archive tool could not complete the operation."
        case .integrityMismatch: "The archive or extracted application did not match its verified integrity information."
        case .timeout: "The archive operation reached its time limit."
        case .ioFailure: "An archive file could not be read or written."
        }
    }
}

struct ApplicationArchiveLimits: Sendable {
    let entries: Int
    let bytes: Int64
    let attributes: Int64 = 2 * 1_024 * 1_024 * 1_024
    let quarantine: Int = 16 * 1_024 * 1_024
    let depth = 128
    let chunk = 1_048_576
    var archiveBytes: Int64 { bytes + attributes + 1_073_741_824 }
}

struct ArchiveTreeResult {
    let fingerprint: ApplicationBundleFingerprint
    let quarantine: [ArchiveQuarantineAttribute]
}

/// These descriptors are used only inside the selected bundle or a newly
/// created private staging directory. Never resolve a nested link as a path.
struct ArchiveDirectoryEntry {
    let name: String
    let inode: UInt64
}

enum ArchiveFilesystem {
    static func safeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255 &&
            !name.utf8.contains(where: { $0 == 47 || $0 < 32 || $0 == 127 })
    }

    static func openPinned(_ url: URL, expecting expected: ApplicationDataIdentity,
                           directory: Bool, contentsMayChange: Bool = false) throws -> Int32 {
        guard let components = ApplicationDataIdentity.physicalComponents(of: url),
              let current = ApplicationDataIdentity.read(at: url),
              current.isDirectory == directory,
              contentsMayChange ? expected.matchesDirectoryLocation(current) : expected == current else {
            throw ApplicationArchiveError.workspaceChanged
        }
        let flags = O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | (directory ? O_DIRECTORY : O_NONBLOCK)
        let fd = open("/" + components.joined(separator: "/"), flags)
        guard fd >= 0 else { throw ApplicationArchiveError.ioFailure }
        var observed = stat()
        guard fstat(fd, &observed) == 0, ApplicationFileIdentity(metadata: observed) == expected.file,
              observed.st_mode == expected.mode, observed.st_uid == expected.owner, observed.st_gid == expected.group,
              contentsMayChange || (observed.st_size == expected.size &&
                  observed.st_mtimespec.tv_sec == expected.modifiedSeconds && observed.st_mtimespec.tv_nsec == expected.modifiedNanoseconds &&
                  observed.st_ctimespec.tv_sec == expected.changedSeconds && observed.st_ctimespec.tv_nsec == expected.changedNanoseconds) else {
            close(fd)
            throw ApplicationArchiveError.workspaceChanged
        }
        return fd
    }

    static func entries(_ fd: Int32, limit: Int) throws -> [ArchiveDirectoryEntry] {
        let reader = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard reader >= 0 else { throw ApplicationArchiveError.ioFailure }
        guard let stream = fdopendir(reader) else { close(reader); throw ApplicationArchiveError.ioFailure }
        defer { closedir(stream) }
        var result: [ArchiveDirectoryEntry] = []
        var names = Set<String>()
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw ApplicationArchiveError.ioFailure }
                break
            }
            let length = Int(entry.pointee.d_namlen)
            guard let name = withUnsafeBytes(of: &entry.pointee.d_name, { String(bytes: $0.prefix(length), encoding: .utf8) }) else {
                throw ApplicationArchiveError.unsupportedEntry
            }
            if name == "." || name == ".." { continue }
            guard safeName(name), names.insert(name).inserted else { throw ApplicationArchiveError.unsupportedEntry }
            guard result.count < limit else { throw ApplicationArchiveError.limitExceeded }
            result.append(ArchiveDirectoryEntry(name: name, inode: entry.pointee.d_ino))
        }
        return result.sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
    }

    static func unchanged(_ first: stat, _ second: stat) -> Bool {
        ApplicationFileIdentity(metadata: first) == ApplicationFileIdentity(metadata: second) &&
            first.st_mode == second.st_mode && first.st_uid == second.st_uid && first.st_gid == second.st_gid &&
            first.st_nlink == second.st_nlink && first.st_size == second.st_size && first.st_flags == second.st_flags &&
            first.st_mtimespec.tv_sec == second.st_mtimespec.tv_sec && first.st_mtimespec.tv_nsec == second.st_mtimespec.tv_nsec &&
            first.st_ctimespec.tv_sec == second.st_ctimespec.tv_sec && first.st_ctimespec.tv_nsec == second.st_ctimespec.tv_nsec
    }

    static func makeDirectory(_ parent: Int32, _ name: String) throws -> Int32 {
        guard safeName(name), mkdirat(parent, name, 0o700) == 0 else { throw ApplicationArchiveError.workspaceChanged }
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ApplicationArchiveError.ioFailure }
        return fd
    }

    static func writeAll(_ fd: Int32, buffer: UnsafeRawBufferPointer) throws {
        var offset = 0
        while offset < buffer.count {
            try Task.checkCancellation()
            guard let base = buffer.baseAddress else { throw ApplicationArchiveError.ioFailure }
            let count = write(fd, base.advanced(by: offset), buffer.count - offset)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw ApplicationArchiveError.ioFailure }
            offset += count
        }
    }

    static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }
}

/// A portable fingerprint covers the exact relative tree, file data, modes,
/// ownership, ACLs and extended attributes. Filesystem-generated inode provenance
/// and compression storage are not portable metadata; quarantine is preserved
/// separately and included in the fingerprint. Live stat stamps detect changes
/// during reads independently of the archive's portable representation.
struct ApplicationArchiveTree {
    let limits: ApplicationArchiveLimits
    private var digest = SHA256()
    private var count = 0
    private var regularBytes: Int64 = 0
    private var attributeBytes: Int64 = 0
    private var quarantineBytes = 0
    private var quarantine: [ArchiveQuarantineAttribute] = []
    private var device: Int32 = 0

    init(limits: ApplicationArchiveLimits) { self.limits = limits }

    /// If a destination is supplied, build an exact private clone while the
    /// original bytes are fingerprinted. ditto never reads the live source path.
    mutating func inspect(bundle: URL, identity: ApplicationDataIdentity, destination: Int32? = nil) throws -> ArchiveTreeResult {
        guard bundle.pathExtension.lowercased() == "app", identity.isDirectory else { throw ApplicationArchiveError.invalidSource }
        let fd = try ArchiveFilesystem.openPinned(bundle, expecting: identity, directory: true)
        defer { close(fd) }
        var root = stat()
        guard fstat(fd, &root) == 0 else { throw ApplicationArchiveError.ioFailure }
        device = root.st_dev
        field(Data("Upkima application tree v1".utf8))
        try directory(fd, metadata: root, path: [], destination: destination)
        guard ApplicationDataIdentity.read(at: bundle) == identity else { throw ApplicationArchiveError.changedSource }
        let fingerprint = ApplicationBundleFingerprint(schema: 1, digest: ArchiveFilesystem.hex(digest.finalize()),
            entryCount: count, regularBytes: regularBytes, attributeBytes: attributeBytes)
        return ArchiveTreeResult(fingerprint: fingerprint, quarantine: quarantine)
    }

    private mutating func directory(_ fd: Int32, metadata: stat, path: [String], destination: Int32?) throws {
        guard path.count <= limits.depth else { throw ApplicationArchiveError.limitExceeded }
        try beginEntry(path, metadata: metadata, kind: 1)
        try attributes(fd, path: path)
        let entries = try ArchiveFilesystem.entries(fd, limit: limits.entries - count)
        for entry in entries {
            try Task.checkCancellation()
            let name = entry.name
            var item = stat()
            guard fstatat(fd, name, &item, AT_SYMLINK_NOFOLLOW) == 0,
                  item.st_ino == entry.inode else { throw ApplicationArchiveError.changedSource }
            guard item.st_dev == device else { throw ApplicationArchiveError.unsupportedEntry }
            let childPath = path + [name]
            switch item.st_mode & S_IFMT {
            case S_IFDIR:
                let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { throw ApplicationArchiveError.changedSource }
                defer { close(child) }
                var opened = stat()
                guard fstat(child, &opened) == 0, ArchiveFilesystem.unchanged(item, opened) else { throw ApplicationArchiveError.changedSource }
                let copied = try destination.map { try ArchiveFilesystem.makeDirectory($0, name) }
                defer { if let copied { close(copied) } }
                try directory(child, metadata: opened, path: childPath, destination: copied)
            case S_IFREG:
                try file(parent: fd, name: name, metadata: item, path: childPath, destination: destination)
            case S_IFLNK:
                try link(parent: fd, name: name, metadata: item, path: childPath, destination: destination)
            default:
                throw ApplicationArchiveError.unsupportedEntry
            }
        }
        var final = stat()
        guard fstat(fd, &final) == 0, ArchiveFilesystem.unchanged(metadata, final) else { throw ApplicationArchiveError.changedSource }
        if let destination, fcopyfile(fd, destination, nil, copyfile_flags_t(COPYFILE_METADATA)) != 0 {
            throw ApplicationArchiveError.metadataUnavailable
        }
    }

    private mutating func file(parent: Int32, name: String, metadata: stat, path: [String], destination: Int32?) throws {
        // ZIP is a portable archive, not a live hard-link relationship. Avoid
        // silently turning a shared inode or privileged executable into a copy.
        guard metadata.st_nlink == 1, metadata.st_mode & (S_ISUID | S_ISGID) == 0 else { throw ApplicationArchiveError.unsupportedEntry }
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ApplicationArchiveError.changedSource }
        defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, ArchiveFilesystem.unchanged(metadata, opened), metadata.st_size >= 0 else {
            throw ApplicationArchiveError.changedSource
        }
        try beginEntry(path, metadata: metadata, kind: 2)
        regularBytes = try adding(regularBytes, metadata.st_size, limit: limits.bytes)
        number(UInt64(metadata.st_size))
        var copyFD: Int32?
        if let destination {
            // APFS clones of the already-open file avoid an unnecessary full
            // staging copy. The cross-volume fallback streams the same bytes.
            if fclonefileat(fd, destination, name, UInt32(CLONE_ACL)) != 0 {
                let output = openat(destination, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard output >= 0 else { throw ApplicationArchiveError.ioFailure }
                copyFD = output
            }
        }
        defer { if let copyFD { close(copyFD) } }
        var buffer = Data(count: limits.chunk)
        var readBytes: Int64 = 0
        while true {
            try Task.checkCancellation()
            let length = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if length < 0 && errno == EINTR { continue }
            guard length >= 0 else { throw ApplicationArchiveError.ioFailure }
            if length == 0 { break }
            readBytes = try adding(readBytes, Int64(length), limit: metadata.st_size)
            try buffer.withUnsafeBytes { bytes in
                let chunk = UnsafeRawBufferPointer(rebasing: bytes.prefix(length))
                digest.update(bufferPointer: chunk)
                if let copyFD { try ArchiveFilesystem.writeAll(copyFD, buffer: chunk) }
            }
        }
        guard readBytes == metadata.st_size else { throw ApplicationArchiveError.changedSource }
        try attributes(fd, path: path)
        var final = stat()
        guard fstat(fd, &final) == 0, ArchiveFilesystem.unchanged(metadata, final) else { throw ApplicationArchiveError.changedSource }
        if let copyFD, fcopyfile(fd, copyFD, nil, copyfile_flags_t(COPYFILE_METADATA)) != 0 {
            throw ApplicationArchiveError.metadataUnavailable
        }
    }

    private mutating func link(parent: Int32, name: String, metadata: stat, path: [String], destination: Int32?) throws {
        try beginEntry(path, metadata: metadata, kind: 3)
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = buffer.withUnsafeMutableBufferPointer { readlinkat(parent, name, $0.baseAddress, $0.count - 1) }
        guard length > 0, length < buffer.count - 1 else { throw ApplicationArchiveError.unsupportedEntry }
        field(Data(buffer.prefix(length).map { UInt8(bitPattern: $0) }))
        var final = stat()
        guard fstatat(parent, name, &final, AT_SYMLINK_NOFOLLOW) == 0, ArchiveFilesystem.unchanged(metadata, final) else {
            throw ApplicationArchiveError.changedSource
        }
        if let destination {
            guard buffer.withUnsafeBufferPointer({ symlinkat($0.baseAddress, destination, name) }) == 0 else {
                throw ApplicationArchiveError.ioFailure
            }
        }
    }

    private mutating func beginEntry(_ path: [String], metadata: stat, kind: UInt64) throws {
        try Task.checkCancellation()
        count += 1
        guard count <= limits.entries, path.joined(separator: "/").utf8.count <= 4_096 else { throw ApplicationArchiveError.limitExceeded }
        number(kind)
        number(UInt64(path.count))
        for component in path { field(Data(component.utf8)) }
        number(UInt64(metadata.st_mode & 0o7777))
        number(UInt64(metadata.st_uid))
        number(UInt64(metadata.st_gid))
    }

    private mutating func attributes(_ fd: Int32, path: [String]) throws {
        let length = flistxattr(fd, nil, 0, 0)
        guard length >= 0 || errno == ENOTSUP else { throw ApplicationArchiveError.metadataUnavailable }
        guard length <= 1_048_576 else { throw ApplicationArchiveError.limitExceeded }
        var names: [String] = []
        if length > 0 {
            var buffer = [CChar](repeating: 0, count: length)
            let observed = buffer.withUnsafeMutableBufferPointer { flistxattr(fd, $0.baseAddress, $0.count, 0) }
            guard observed == length, buffer.last == 0 else { throw ApplicationArchiveError.changedSource }
            for bytes in buffer.split(separator: 0) {
                guard let name = String(bytes: bytes.map { UInt8(bitPattern: $0) }, encoding: .utf8) else {
                    throw ApplicationArchiveError.metadataUnavailable
                }
                // Gatekeeper regenerates its filesystem provenance for new
                // objects. Unlike quarantine it is not replayable file data.
                if name != "com.apple.provenance" { names.append(name) }
            }
        }
        names.sort()
        number(UInt64(names.count))
        for name in names {
            try Task.checkCancellation()
            let byteCount = fgetxattr(fd, name, nil, 0, 0, 0)
            guard byteCount >= 0 else { throw ApplicationArchiveError.changedSource }
            attributeBytes = try adding(attributeBytes, Int64(byteCount), limit: limits.attributes)
            field(Data(name.utf8))
            number(UInt64(byteCount))
            if name == "com.apple.ResourceFork", byteCount > limits.chunk {
                var offset = 0
                while offset < byteCount {
                    try Task.checkCancellation()
                    let amount = min(limits.chunk, byteCount - offset)
                    guard offset <= Int(UInt32.max) else { throw ApplicationArchiveError.limitExceeded }
                    var contents = Data(count: amount)
                    let read = contents.withUnsafeMutableBytes { fgetxattr(fd, name, $0.baseAddress, amount, UInt32(offset), 0) }
                    guard read == amount else { throw ApplicationArchiveError.changedSource }
                    digest.update(data: contents)
                    offset += amount
                }
            } else {
                guard byteCount <= 64 * 1_024 * 1_024 else { throw ApplicationArchiveError.limitExceeded }
                var contents = Data(count: byteCount)
                if byteCount > 0 {
                    let read = contents.withUnsafeMutableBytes { fgetxattr(fd, name, $0.baseAddress, byteCount, 0, 0) }
                    guard read == byteCount else { throw ApplicationArchiveError.changedSource }
                }
                digest.update(data: contents)
                if name == "com.apple.quarantine" {
                    quarantineBytes += contents.count + path.joined(separator: "/").utf8.count
                    guard quarantineBytes <= limits.quarantine else { throw ApplicationArchiveError.limitExceeded }
                    quarantine.append(ArchiveQuarantineAttribute(pathComponents: path, value: contents))
                }
            }
        }
        // Access control lists are distinct from POSIX mode and xattr data.
        errno = 0
        if let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) {
            defer { acl_free(UnsafeMutableRawPointer(acl)) }
            var length: ssize_t = 0
            guard let text = acl_to_text(acl, &length) else { throw ApplicationArchiveError.metadataUnavailable }
            defer { acl_free(text) }
            guard length >= 0, length <= 1_048_576 else { throw ApplicationArchiveError.metadataUnavailable }
            field(Data(bytes: text, count: length))
        } else {
            guard errno == ENOENT || errno == ENOTSUP || errno == 0 else { throw ApplicationArchiveError.metadataUnavailable }
            field(Data())
        }
    }

    private func adding(_ old: Int64, _ value: Int64, limit: Int64) throws -> Int64 {
        let (sum, overflow) = old.addingReportingOverflow(value)
        guard value >= 0, !overflow, sum <= limit else { throw ApplicationArchiveError.limitExceeded }
        return sum
    }

    private mutating func number(_ value: UInt64) {
        var encoded = value.bigEndian
        withUnsafeBytes(of: &encoded) { digest.update(bufferPointer: $0) }
    }

    private mutating func field(_ value: Data) {
        number(UInt64(value.count))
        digest.update(data: value)
    }
}
