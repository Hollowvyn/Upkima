import CryptoKit
import Darwin
import FileSafety
import Foundation

/// A review is tied to the exact object and its containing directory. A copy,
/// replacement, permission change or redirected ancestor cannot inherit it.
package struct ApplicationDataIdentity: Codable, Equatable, Hashable, Sendable {
    package let file: ApplicationFileIdentity
    package let parent: ApplicationFileIdentity
    package let mode: UInt16
    package let owner: UInt32
    package let group: UInt32
    package let links: UInt64
    package let size: Int64
    package let modifiedSeconds: Int
    package let modifiedNanoseconds: Int
    package let changedSeconds: Int
    package let changedNanoseconds: Int
    package let parentMode: UInt16
    package let parentOwner: UInt32
    package let parentGroup: UInt32

    package var isDirectory: Bool { mode & S_IFMT == S_IFDIR }

    private init(metadata: stat, parent: stat) {
        file = ApplicationFileIdentity(metadata: metadata)
        self.parent = ApplicationFileIdentity(metadata: parent)
        mode = metadata.st_mode
        owner = metadata.st_uid
        group = metadata.st_gid
        links = UInt64(metadata.st_nlink)
        size = metadata.st_size
        modifiedSeconds = metadata.st_mtimespec.tv_sec
        modifiedNanoseconds = metadata.st_mtimespec.tv_nsec
        changedSeconds = metadata.st_ctimespec.tv_sec
        changedNanoseconds = metadata.st_ctimespec.tv_nsec
        parentMode = parent.st_mode
        parentOwner = parent.st_uid
        parentGroup = parent.st_gid
    }

    enum Probe {
        case found(ApplicationDataIdentity)
        case missing
        case unsafe(String)
    }

    /// Resolve every component from a directory descriptor without following
    /// symbolic links. An absent object and an inaccessible path are different
    /// evidence, particularly when deciding that an app has been removed.
    static func probe(_ url: URL) -> Probe {
        guard let components = physicalComponents(of: url), let leaf = components.last else {
            return .unsafe("The path is invalid or redirected.")
        }
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return .unsafe("The containing directory could not be opened.") }
        defer { close(fd) }
        for component in components.dropLast() {
            let next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else {
                return errno == ENOENT ? .missing : .unsafe("An ancestor is inaccessible or redirected.")
            }
            close(fd)
            fd = next
        }
        var parent = stat()
        guard fstat(fd, &parent) == 0 else { return .unsafe("The containing directory changed.") }
        var metadata = stat()
        guard fstatat(fd, leaf, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
            return errno == ENOENT ? .missing : .unsafe("The item could not be inspected.")
        }
        let kind = metadata.st_mode & S_IFMT
        guard kind == S_IFREG || kind == S_IFDIR else {
            return .unsafe("The item is a symbolic link or unsupported file type.")
        }
        return .found(Self(metadata: metadata, parent: parent))
    }

    /// Foundation can spell the same macOS system directory as /var or
    /// /private/var. Only these root-owned OS aliases are normalized. Other
    /// symbolic links remain forbidden during descriptor traversal.
    static func physicalComponents(of url: URL) -> [String]? {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0) else { return nil }
        var components = url.path.split(separator: "/").map(String.init)
        guard let first = components.first,
              components.allSatisfy({ $0 != "." && $0 != ".." }) else { return nil }
        if ["var", "tmp", "etc"].contains(first) {
            let alias = "/" + first
            var link = stat()
            guard lstat(alias, &link) == 0 else { return nil }
            if link.st_mode & S_IFMT == S_IFLNK {
                let physical = "/private/" + first
                var target = stat()
                var resolved = stat()
                guard link.st_uid == 0, lstat(physical, &target) == 0, target.st_uid == 0,
                      target.st_mode & S_IFMT == S_IFDIR, stat(alias, &resolved) == 0,
                      ApplicationFileIdentity(metadata: target) == ApplicationFileIdentity(metadata: resolved) else { return nil }
                components.insert("private", at: 0)
            }
        }
        return components
    }

    package func matchesDirectoryLocation(_ other: Self) -> Bool {
        isDirectory && other.isDirectory && file == other.file && parent == other.parent &&
            mode == other.mode && owner == other.owner && group == other.group &&
            parentMode == other.parentMode && parentOwner == other.parentOwner && parentGroup == other.parentGroup
    }

    package static func read(at url: URL) -> Self? {
        if case let .found(identity) = probe(url) { return identity }
        return nil
    }
}

/// Review directory metadata only when evaluating a candidate with evidence of
/// exclusive ownership. This detects changed descendants without reading file
/// contents or traversing unrelated application data.
struct ApplicationDataTree {
    let fingerprint: String?
    let protectionReason: String?

    static func inspect(_ url: URL, root: ApplicationDataIdentity) throws -> Self {
        guard root.isDirectory else {
            if root.links > 1 { return Self(fingerprint: nil, protectionReason: "The file has other hard links.") }
            return Self(fingerprint: nil, protectionReason: nil)
        }
        var unreadable = false
        guard let rootComponents = ApplicationDataIdentity.physicalComponents(of: url),
              let entries = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
                                                            options: [], errorHandler: { _, _ in
            unreadable = true
            return false
        }) else {
            return Self(fingerprint: nil, protectionReason: "The directory could not be inspected safely.")
        }
        var fingerprints: [(String, ApplicationDataIdentity)] = []
        for case let child as URL in entries {
            try Task.checkCancellation()
            // The enumeration is bounded to keep a review responsive and fail
            // closed if the selected directory cannot be reviewed in one pass.
            guard fingerprints.count < 100_000 else {
                return Self(fingerprint: nil, protectionReason: "This directory is too large to review safely in one pass.")
            }
            guard let identity = ApplicationDataIdentity.read(at: child) else {
                return Self(fingerprint: nil, protectionReason: "A nested item is inaccessible, redirected, or changed.")
            }
            if !identity.isDirectory && identity.links > 1 {
                return Self(fingerprint: nil, protectionReason: "A nested file has other hard links.")
            }
            if containsProtectedData(child, isDirectory: identity.isDirectory) {
                return Self(fingerprint: nil, protectionReason: "The directory contains documents, source files, credentials or other protected data.")
            }
            guard let childComponents = ApplicationDataIdentity.physicalComponents(of: child),
                  childComponents.starts(with: rootComponents), childComponents.count > rootComponents.count else {
                return Self(fingerprint: nil, protectionReason: "A nested item left the reviewed directory.")
            }
            let relative = childComponents.dropFirst(rootComponents.count).joined(separator: "/")
            fingerprints.append((relative, identity))
        }
        guard !unreadable, ApplicationDataIdentity.read(at: url) == root else {
            return Self(fingerprint: nil, protectionReason: "The directory changed while it was being reviewed.")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var digest = SHA256()
        for (name, identity) in fingerprints.sorted(by: { $0.0 < $1.0 }) {
            try Task.checkCancellation()
            digest.update(data: Data(name.utf8))
            digest.update(data: Data([0]))
            digest.update(data: try encoder.encode(identity))
            digest.update(data: Data([0]))
        }
        return Self(fingerprint: digest.finalize().map { String(format: "%02x", $0) }.joined(), protectionReason: nil)
    }

    private static func containsProtectedData(_ url: URL, isDirectory: Bool) -> Bool {
        if let kind = ApplicationPathProtection.kind(of: url.path), kind != .applicationData { return true }
        let name = url.lastPathComponent.lowercased()
        if [".git", ".hg", ".svn", ".ssh", "keychains", "credentials", "documents", "projects", "repositories", "backups", "mobilesync"].contains(name) {
            return true
        }
        if isDirectory { return url.pathExtension.lowercased() == "app" }
        // Ownership of a directory does not establish ownership of documents
        // or source files stored inside it. Preserve these for manual review.
        let extensions: Set<String> = [
            "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key",
            "rtf", "md", "txt", "csv", "odt", "ods", "odp", "epub", "psd", "ai", "blend",
            "als", "logicx", "band", "wav", "aif", "aiff", "flac", "mp3", "mp4", "mov",
            "jpg", "jpeg", "png", "heic", "tiff", "svg", "swift", "kt", "kts", "java", "py", "js", "ts", "tsx", "jsx",
            "go", "rs", "c", "cpp", "h", "rb", "sh", "pem", "p12", "keychain", "keychain-db"
        ]
        return extensions.contains(url.pathExtension.lowercased())
    }
}
