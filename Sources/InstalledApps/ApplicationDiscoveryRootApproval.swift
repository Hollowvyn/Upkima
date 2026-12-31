import Darwin
import FileSafety
import Foundation

/// Explicit discovery access for one directory, tied to its filesystem
/// identity and containing directory. Persisted URL hints alone grant no access.
package struct ApplicationDiscoveryRootApproval: Codable, Equatable, Identifiable, Sendable {
    package let url: URL
    package let identity: ApplicationDataIdentity
    package var id: String { url.path }

    package init(url: URL, identity: ApplicationDataIdentity) {
        self.url = url
        self.identity = identity
    }
}

package enum ApplicationDiscoveryRootError: LocalizedError {
    case unsafeLocation
    case unavailable

    package var errorDescription: String? {
        switch self {
        case .unsafeLocation: "Choose a specific application-copy directory outside Trash, protected folders and application packages."
        case .unavailable: "The discovery directory could not be verified or read."
        }
    }
}

struct ApplicationDiscoveryRootPolicy: Sendable {
    let home: URL
    let standardRoots: [URL]
    let fixtureScope: URL?
    let live: Bool

    /// An isolated inventory must never gain access to host directories through
    /// the production folder approval path. The fixture's own home or immediate
    /// parent is sufficient for synthetic additional-location workflows.
    static func fixtureScope(home: URL, roots: [URL]) -> URL? {
        guard let home = canonicalMetadataURL(home), !roots.isEmpty else { return nil }
        for scope in [home, home.deletingLastPathComponent()] {
            guard scope.pathComponents.count > 2, let scopePath = components(scope),
                  roots.allSatisfy({ url in
                      guard let root = components(url) else { return false }
                      return root.starts(with: scopePath)
                  }) else { continue }
            return scope
        }
        return nil
    }

    private static func components(_ url: URL) -> [String]? {
        ApplicationDataIdentity.physicalComponents(of: url)
    }

    /// Compare prohibited locations across case/Unicode spellings and the
    /// macOS /var, /tmp and /etc aliases. This is a denial-only normalization;
    /// an actual grant still needs exact no-follow filesystem identity.
    private static func comparisonComponents(_ path: [String]) -> [String] {
        var lowered = path.map { $0.precomposedStringWithCanonicalMapping.lowercased() }
        if let first = lowered.first, ["var", "tmp", "etc"].contains(first) {
            lowered.insert("private", at: 0)
        }
        return lowered
    }

    /// Scope checks are lexical. Applying saved approvals does not resolve or
    /// open rejected locations, and legacy hints never reach enumeration.
    func allows(_ url: URL) -> Bool {
        guard let path = Self.components(url), !path.isEmpty else { return false }
        let lowered = Self.comparisonComponents(path)
        // Data-volume firmlinks can spell the actual home or Applications
        // beneath /System/Volumes/Data without a symbolic link. Require the
        // ordinary location spelling for a new explicit grant.
        guard !lowered.starts(with: ["system", "volumes", "data"]) else { return false }
        if !live {
            guard let fixtureScope, let scope = Self.components(fixtureScope),
                  path.starts(with: scope), path.count > scope.count else { return false }
        }
        if let homePath = Self.components(home).map(Self.comparisonComponents),
           lowered == homePath || homePath.starts(with: lowered) { return false }
        if standardRoots.contains(where: { root in
            guard let standard = Self.components(root).map(Self.comparisonComponents) else { return false }
            return lowered.starts(with: standard) || standard.starts(with: lowered)
        }) { return false }
        if lowered.contains(where: { $0.hasPrefix(".") || $0 == "backups.backupdb" }) { return false }
        if lowered.count <= 2, let first = lowered.first, ["users", "volumes", "private"].contains(first) { return false }
        if path.contains(where: { component in
            let kind = ApplicationPathProtection.kind(of: component)
            return kind == .applicationBundle || kind == .applicationComponent || kind == .credentials ||
                kind == .repository || kind == .deviceBackup
        }) { return false }
        let kind = ApplicationPathProtection.kind(of: url.path)
        if let homePath = Self.components(home), path.starts(with: homePath) {
            let local = path.dropFirst(homePath.count).map { $0.precomposedStringWithCanonicalMapping.lowercased() }
            if kind == .applicationBackup {
                // One selected loose-backup directory can be inventoried
                // without widening the grant to the Library or backup root.
                return local.starts(with: ["library", "backups"]) && local.count > 2
            }
            let derivedData = ["library", "developer", "xcode", "deriveddata"]
            if kind == nil, local.starts(with: derivedData) {
                let products = Array(local.dropFirst(derivedData.count))
                // A selected project's one build configuration (or a narrower
                // directory within it) may be inventoried as development
                // copies. Do not scan DerivedData or all build products.
                return products.count >= 4 && products[1] == "build" && products[2] == "products"
            }
        }
        guard !lowered.contains("library") else { return false }
        return kind == nil
    }

    func approve(_ selected: URL) throws -> ApplicationDiscoveryRootApproval {
        guard allows(selected) else { throw ApplicationDiscoveryRootError.unsafeLocation }
        guard let url = canonicalMetadataURL(selected), allows(url),
              let stamp = ApplicationDataIdentity.read(at: url), stamp.isDirectory,
              FileManager.default.isReadableFile(atPath: url.path) else { throw ApplicationDiscoveryRootError.unavailable }
        return ApplicationDiscoveryRootApproval(url: url, identity: stamp)
    }
}

/// Traverse an explicitly approved directory using pinned directory descriptors.
/// Never follow a symlink, cross to another mounted volume, read ordinary file
/// contents, or enter application/component packages and protected subtrees.
struct ApprovedApplicationDirectoryScan {
    struct Copy {
        let url: URL
        let identity: ApplicationFileIdentity
        let parent: ApplicationFileIdentity
    }

    let approval: ApplicationDiscoveryRootApproval
    private(set) var complete = true
    private var visited = 0
    private let entryLimit = 25_000
    private let depthLimit = 32

    init(approval: ApplicationDiscoveryRootApproval) { self.approval = approval }

    mutating func copies() throws -> [Copy] {
        guard let root = ApplicationDataIdentity.read(at: approval.url),
              approval.identity.matchesDirectoryLocation(root),
              let components = ApplicationDataIdentity.physicalComponents(of: approval.url) else {
            complete = false
            return []
        }
        let fd = open("/" + components.joined(separator: "/"), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { complete = false; return [] }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, ApplicationFileIdentity(metadata: metadata) == root.file,
              metadata.st_mode == root.mode, metadata.st_uid == root.owner, metadata.st_gid == root.group else {
            close(fd)
            complete = false
            return []
        }
        var result: [Copy] = []
        try walk(fd: fd, url: approval.url, identity: root.file, depth: 0, copies: &result)
        if !isCurrent { complete = false }
        return result
    }

    var isCurrent: Bool {
        ApplicationDataIdentity.read(at: approval.url).map { approval.identity.matchesDirectoryLocation($0) } == true
    }

    private mutating func walk(fd: Int32, url: URL, identity: ApplicationFileIdentity, depth: Int,
                               copies: inout [Copy]) throws {
        guard let stream = fdopendir(fd) else { close(fd); complete = false; return }
        defer { closedir(stream) }
        guard isCurrent else { complete = false; return }
        let backupScope = ApplicationPathProtection.kind(of: approval.url.path) == .applicationBackup
        while visited < entryLimit {
            try Task.checkCancellation()
            if visited % 128 == 0 && !isCurrent { complete = false; return }
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { complete = false }
                return
            }
            visited += 1
            let length = Int(entry.pointee.d_namlen)
            guard let name = withUnsafeBytes(of: &entry.pointee.d_name, { String(bytes: $0.prefix(length), encoding: .utf8) }) else {
                complete = false
                continue
            }
            guard ApplicationBundleMetadata.safeComponent(name), !name.hasPrefix(".") else { continue }
            let child = url.appendingPathComponent(name)
            let extensionName = child.pathExtension.lowercased()
            let kind = ApplicationPathProtection.kind(of: child.path)
            let leafKind = ApplicationPathProtection.kind(of: name)
            guard kind == nil || (extensionName == "app" && kind == .applicationBundle) ||
                (backupScope && kind == .applicationBackup),
                  leafKind == nil || leafKind == .applicationBundle,
                  name.caseInsensitiveCompare("Library") != .orderedSame else { continue }
            var metadata = stat()
            guard fstatat(fd, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else { complete = false; continue }
            let type = metadata.st_mode & S_IFMT
            if type == S_IFLNK {
                // The target is beyond the selected directory-entry authority.
                // An app alias or directory link cannot establish absence.
                complete = false
                continue
            }
            guard type == S_IFDIR else { continue }
            let file = ApplicationFileIdentity(metadata: metadata)
            guard file.device == approval.identity.file.device else { complete = false; continue }
            if extensionName == "app" {
                guard isCurrent else { complete = false; return }
                copies.append(Copy(url: child, identity: file, parent: identity))
                continue
            }
            // Other document packages are opaque. Only ordinary directories
            // and the explicit application bundles can be inventoried.
            guard !["xcodeproj", "xcworkspace", "xcarchive", "playground", "photoslibrary", "photolibrary", "pages", "numbers", "key", "rtfd", "sparsebundle", "pkg", "mpkg", "band", "logicx", "imovielibrary", "fcpbundle"].contains(extensionName) else { continue }
            guard depth < depthLimit else { complete = false; continue }
            let nested = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard nested >= 0 else { complete = false; continue }
            var current = stat()
            guard fstat(nested, &current) == 0, ApplicationFileIdentity(metadata: current) == file else {
                close(nested)
                complete = false
                continue
            }
            try walk(fd: nested, url: child, identity: file, depth: depth + 1, copies: &copies)
        }
        complete = false
    }
}
