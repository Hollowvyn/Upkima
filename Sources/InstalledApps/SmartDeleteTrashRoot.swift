import Darwin
import Foundation

package enum SmartDeleteMonitorError: LocalizedError, Equatable, Sendable {
    case approvalRequired, invalidTrashRoot, unavailable, incomplete

    package var errorDescription: String? {
        switch self {
        case .approvalRequired: "Choose and approve a volume’s Trash directory before enabling SmartDelete."
        case .invalidTrashRoot: "This directory is not the accessible Trash for its volume, or it has changed. Approve it again."
        case .unavailable: "macOS couldn’t start application and Trash monitoring. Try enabling SmartDelete again."
        case .incomplete: "SmartDelete couldn’t verify all relevant application or approved Trash locations. Existing proposals are suspended."
        }
    }
}

/// A user's approved URL must resolve to the supported volume Trash, not just
/// a folder with a matching name. Keep the exact directory's lease while the
/// session runs and recheck it before observing any direct child metadata.
package struct SmartDeleteTrashRoot: Sendable {
    package let url: URL
    package let identity: ApplicationDataIdentity

    package static func sameLocation(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let left = ApplicationDataIdentity.physicalComponents(of: lhs),
              let right = ApplicationDataIdentity.physicalComponents(of: rhs) else { return false }
        return left == right
    }

    package static func approve(_ url: URL,
                                resolver: @Sendable (URL) throws -> URL = ApplicationTrashMutation.systemTrash) throws -> Self {
        guard let components = ApplicationDataIdentity.physicalComponents(of: url),
              components.contains(where: { [".trash", ".trashes"].contains($0.lowercased()) }),
              let resolved = try? resolver(url), sameLocation(url, resolved),
              let identity = ApplicationDataIdentity.read(at: url), identity.isDirectory, identity.owner == geteuid() else {
            throw SmartDeleteMonitorError.invalidTrashRoot
        }
        return Self(url: url, identity: identity)
    }

    func isCurrent() -> Bool {
        guard let current = ApplicationDataIdentity.read(at: url) else { return false }
        return identity.matchesDirectoryLocation(current)
    }

    /// Inspect direct `.app` entries of tracked identities. A non-app folder
    /// may contain a formerly nested application only if its own exact prior
    /// ancestor identity matches; probe the known suffix without enumerating
    /// the folder. Unrelated Trash directories are never opened.
    func observe(trackedIdentities: Set<ApplicationFileIdentity>, nestedHints: [SmartDeleteNestedTrashHint] = []) throws -> [SmartDeleteTrashCopy] {
        guard let current = ApplicationDataIdentity.read(at: url), identity.matchesDirectoryLocation(current),
              let components = ApplicationDataIdentity.physicalComponents(of: url) else {
            throw SmartDeleteMonitorError.invalidTrashRoot
        }
        let path = "/" + components.joined(separator: "/")
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw SmartDeleteMonitorError.invalidTrashRoot }
        var directory = stat()
        guard fstat(fd, &directory) == 0, ApplicationFileIdentity(metadata: directory) == identity.file,
              directory.st_mode == identity.mode, directory.st_uid == identity.owner, directory.st_gid == identity.group,
              let stream = fdopendir(fd) else {
            close(fd)
            throw SmartDeleteMonitorError.invalidTrashRoot
        }
        defer { closedir(stream) }
        var copies: [SmartDeleteTrashCopy] = []
        let hintsByInode = Dictionary(grouping: nestedHints.filter { $0.ancestorIdentity.device == identity.file.device },
                                      by: { $0.ancestorIdentity.inode })
        var visited = 0
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw SmartDeleteMonitorError.incomplete }
                break
            }
            visited += 1
            // Never drain an unbounded directory during a background review.
            guard visited <= 100_000 else { throw SmartDeleteMonitorError.incomplete }
            let length = Int(entry.pointee.d_namlen)
            guard let name = withUnsafeBytes(of: &entry.pointee.d_name, { String(bytes: $0.prefix(length), encoding: .utf8) }),
                  name != ".", name != ".." else { continue }
            let isApp = name.lowercased().hasSuffix(".app")
            let hints = hintsByInode[UInt64(entry.pointee.d_ino)] ?? []
            guard isApp || !hints.isEmpty else { continue }
            var metadata = stat()
            guard fstatat(fd, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else { throw SmartDeleteMonitorError.incomplete }
            guard metadata.st_mode & S_IFMT == S_IFDIR else { continue }
            let copyIdentity = ApplicationFileIdentity(metadata: metadata)
            let child = url.appendingPathComponent(name, isDirectory: true)
            if isApp {
                guard trackedIdentities.contains(copyIdentity) else { continue }
                copies.append(try inspect(child, expecting: copyIdentity))
            } else {
                for hint in hints where hint.ancestorIdentity == copyIdentity && trackedIdentities.contains(hint.applicationIdentity) {
                    let endpoint = hint.suffix.reduce(child) { $0.appendingPathComponent($1, isDirectory: true) }
                    switch ApplicationDataIdentity.probe(endpoint) {
                    case .found(let stamp) where stamp.file == hint.applicationIdentity:
                        copies.append(try inspect(endpoint, expecting: hint.applicationIdentity))
                    case .unsafe:
                        throw SmartDeleteMonitorError.incomplete
                    default:
                        // A matching prior container is not proof that the app
                        // itself still exists at its reviewed relative path.
                        continue
                    }
                }
            }
        }
        guard let current = ApplicationDataIdentity.read(at: url), identity.matchesDirectoryLocation(current) else {
            throw SmartDeleteMonitorError.invalidTrashRoot
        }
        return copies
    }

    private func inspect(_ child: URL, expecting expected: ApplicationFileIdentity) throws -> SmartDeleteTrashCopy {
        guard expected.device == identity.file.device,
              let copy = SmartDeleteTrashCopy.inspect(url: child, root: url, rootIdentity: identity), copy.identity == expected else {
            throw SmartDeleteMonitorError.incomplete
        }
        return copy
    }
}

/// Evidence captured when the application was actually installed beneath an
/// observed application root. Finder may rename a trashed parent on collision;
/// its filesystem identity and the known relative suffix remain the proof.
struct SmartDeleteNestedTrashHint: Equatable, Sendable {
    let ancestorIdentity: ApplicationFileIdentity
    let suffix: [String]
    let applicationIdentity: ApplicationFileIdentity

    static func capture(_ app: InstalledApplication, roots: [URL]) -> [Self] {
        guard app.location == .applicationRoot, let appIdentity = app.identity,
              ApplicationDataIdentity.read(at: app.url)?.file == appIdentity,
              let components = ApplicationDataIdentity.physicalComponents(of: app.url),
              let root = roots.compactMap(ApplicationDataIdentity.physicalComponents(of:))
                .filter({ components.starts(with: $0) && $0.count < components.count })
                .max(by: { $0.count < $1.count }), components.count > root.count + 1 else { return [] }
        var hints: [Self] = []
        for offset in (root.count + 1)..<components.count {
            let ancestor = URL(fileURLWithPath: "/" + components.prefix(offset).joined(separator: "/"), isDirectory: true)
            guard !ancestor.lastPathComponent.lowercased().hasSuffix(".app"),
                  let stamp = ApplicationDataIdentity.read(at: ancestor), stamp.isDirectory,
                  stamp.file.device == appIdentity.device else { continue }
            hints.append(Self(ancestorIdentity: stamp.file, suffix: Array(components.dropFirst(offset)), applicationIdentity: appIdentity))
        }
        return hints
    }
}
