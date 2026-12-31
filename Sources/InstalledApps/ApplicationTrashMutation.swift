import Darwin
import FileSafety
import Foundation

/// Immutable addresses and exact identities are persisted before a rename.
/// The resulting identity is added only after inspecting the committed move.
package struct ApplicationTrashReceipt: Codable, Equatable, Sendable {
    package let originalURL: URL
    package let trashURL: URL
    package let originalIdentity: ApplicationDataIdentity
    package let trashDirectoryIdentity: ApplicationDataIdentity
    package let category: ApplicationDataCategory
    package let directoryFingerprint: String?
    package fileprivate(set) var resultingIdentity: ApplicationDataIdentity?

    package var canRestore: Bool { resultingIdentity != nil }
}

package enum ApplicationTrashError: LocalizedError, Equatable, Sendable {
    case unauthorized
    case protected(String)
    case changed
    case unavailable(String)
    case conflict
    case differentVolume
    case requiresReview

    package var errorDescription: String? {
        switch self {
        case .unauthorized: "This item is not authorized for Trash removal."
        case .protected(let reason): reason
        case .changed: "The item or its containing directory changed. Review again."
        case .unavailable(let reason): reason
        case .conflict: "An item already exists at the destination. Nothing was overwritten."
        case .differentVolume: "The item's Trash directory must be on the same volume."
        case .requiresReview: "The move could not be verified. Inspect the original and Trash locations before continuing."
        }
    }
}

/// The only live Trash effect for reviewed application copies and data. Both
/// containing directories stay pinned for an exclusive, same-volume rename.
package struct ApplicationTrashMutation: Sendable {
    private let trashDirectory: @Sendable (URL) throws -> URL

    package init(trashDirectory: @escaping @Sendable (URL) throws -> URL = ApplicationTrashMutation.systemTrash) {
        self.trashDirectory = trashDirectory
    }

    package static func systemTrash(for item: URL) throws -> URL {
        try FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: item, create: false)
    }

    package func resolvedTrash(for item: URL) throws -> URL { try trashDirectory(item) }

    /// Read-only preparation; select one exact free name, using a unique
    /// fallback for an existing Trash item without listing Trash contents.
    package func prepare(_ candidate: ApplicationDataCandidate, userProtectedDirectories: [String] = []) throws -> ApplicationTrashReceipt {
        guard candidate.canSelect, candidate.reversible, let identity = candidate.identity,
              candidate.category == .applicationBundle ? identity.isDirectory : identity.owner == geteuid(),
              Self.opaqueBundle(candidate.category) || !identity.isDirectory || candidate.directoryFingerprint != nil else {
            throw ApplicationTrashError.unauthorized
        }
        guard identity.file.device == identity.parent.device else { throw ApplicationTrashError.differentVolume }
        if Self.opaqueBundle(candidate.category), !identity.isDirectory { throw ApplicationTrashError.unauthorized }
        try Self.checkOriginalLocation(candidate.url, category: candidate.category, userProtectedDirectories: userProtectedDirectories)
        let original = try Endpoint(candidate.url)
        guard try original.read() == identity else { throw ApplicationTrashError.changed }
        try Self.checkTree(at: candidate.url, identity: identity, fingerprint: candidate.directoryFingerprint)

        let directory = try trashDirectory(candidate.url)
        guard Self.insideTrash(directory), let trashIdentity = ApplicationDataIdentity.read(at: directory),
              trashIdentity.isDirectory, trashIdentity.owner == geteuid() else {
            throw ApplicationTrashError.unavailable("The volume's Trash directory could not be verified.")
        }
        guard trashIdentity.file.device == identity.file.device else { throw ApplicationTrashError.differentVolume }
        let trash = try DirectoryPin(directory)
        try trash.verifyDirectory(trashIdentity)
        let name = candidate.url.lastPathComponent
        let target: String
        if try trash.vacant(name) {
            target = name
        } else {
            let suffix = candidate.url.pathExtension
            let stem = candidate.url.deletingPathExtension().lastPathComponent
            let alternative = stem + " (Upkima \(UUID().uuidString))" + (suffix.isEmpty ? "" : "." + suffix)
            let finalSuffix = Self.opaqueBundle(candidate.category) && !suffix.isEmpty ? "." + suffix : ""
            target = Self.validName(alternative) ? alternative : "Upkima-\(UUID().uuidString)" + finalSuffix
            guard try trash.vacant(target) else { throw ApplicationTrashError.conflict }
        }
        let destination = directory.appendingPathComponent(target, isDirectory: identity.isDirectory)
        try Self.checkUserProtection(destination, userProtectedDirectories: userProtectedDirectories)
        return ApplicationTrashReceipt(originalURL: candidate.url, trashURL: destination, originalIdentity: identity,
                                       trashDirectoryIdentity: trashIdentity, category: candidate.category,
                                       directoryFingerprint: candidate.directoryFingerprint, resultingIdentity: nil)
    }

    package func perform(_ prepared: ApplicationTrashReceipt, userProtectedDirectories: [String] = []) throws -> ApplicationTrashReceipt {
        guard prepared.resultingIdentity == nil else { throw ApplicationTrashError.unauthorized }
        try validate(prepared, userProtectedDirectories: userProtectedDirectories)
        let (original, trash) = try endpoints(prepared)
        try Self.checkTree(at: original.url, identity: prepared.originalIdentity, fingerprint: prepared.directoryFingerprint)
        try Self.checkOriginalLocation(original.url, category: prepared.category, userProtectedDirectories: userProtectedDirectories)
        try trash.parent.verifyDirectory(prepared.trashDirectoryIdentity)
        let observed = try rename(from: original, to: trash, expecting: prepared.originalIdentity)
        do { try Self.checkTree(at: trash.url, identity: observed, fingerprint: prepared.directoryFingerprint) }
        catch { throw ApplicationTrashError.requiresReview }
        var result = prepared
        result.resultingIdentity = observed
        return result
    }

    /// Recovery only observes both recorded endpoints. A prepared operation
    /// is never replayed, even when the original item remains intact.
    package func reconcile(_ prepared: ApplicationTrashReceipt) throws -> ApplicationTrashReceipt? {
        guard prepared.resultingIdentity == nil else { throw ApplicationTrashError.unauthorized }
        let (original, trash) = try endpoints(prepared)
        // If the exact original remains, even a newly occupied destination
        // cannot establish a completed rename. Require a new review to retry.
        if try original.read() == prepared.originalIdentity { return nil }
        if let current = try trash.read(), prepared.originalIdentity.matchesAfterRename(current),
           try original.vacant() {
            try Self.checkTree(at: trash.url, identity: current, fingerprint: prepared.directoryFingerprint)
            var result = prepared
            result.resultingIdentity = current
            return result
        }
        throw ApplicationTrashError.requiresReview
    }

    package func restore(_ completed: ApplicationTrashReceipt, userProtectedDirectories: [String] = []) throws -> ApplicationDataIdentity {
        guard let expected = completed.resultingIdentity else { throw ApplicationTrashError.unauthorized }
        try validate(completed, userProtectedDirectories: userProtectedDirectories)
        let (original, trash) = try endpoints(completed)
        try Self.checkTree(at: trash.url, identity: expected, fingerprint: completed.directoryFingerprint)
        try Self.checkOriginalLocation(original.url, category: completed.category, userProtectedDirectories: userProtectedDirectories)
        try trash.parent.verifyDirectory(completed.trashDirectoryIdentity)
        let restored = try rename(from: trash, to: original, expecting: expected)
        do { try Self.checkTree(at: original.url, identity: restored, fingerprint: completed.directoryFingerprint) }
        catch { throw ApplicationTrashError.requiresReview }
        return restored
    }

    package func reconcileRestore(_ completed: ApplicationTrashReceipt) throws -> ApplicationDataIdentity? {
        guard let expected = completed.resultingIdentity else { throw ApplicationTrashError.unauthorized }
        let (original, trash) = try endpoints(completed)
        if try trash.read() == expected { return nil }
        if let current = try original.read(), expected.matchesAfterRename(current), try trash.vacant() {
            try Self.checkTree(at: original.url, identity: current, fingerprint: completed.directoryFingerprint)
            return current
        }
        throw ApplicationTrashError.requiresReview
    }

    private func validate(_ receipt: ApplicationTrashReceipt, userProtectedDirectories: [String]) throws {
        try Self.checkOriginalLocation(receipt.originalURL, category: receipt.category, userProtectedDirectories: userProtectedDirectories)
        try Self.checkUserProtection(receipt.trashURL, userProtectedDirectories: userProtectedDirectories)
        // Do not trust an arbitrary decoded URL as a Trash grant. Confirm the
        // supported volume-specific resolution again before each mutation.
        let resolved = try trashDirectory(receipt.originalURL.deletingLastPathComponent())
        guard let expected = ApplicationDataIdentity.physicalComponents(of: receipt.trashURL.deletingLastPathComponent()),
              ApplicationDataIdentity.physicalComponents(of: resolved) == expected else {
            throw ApplicationTrashError.changed
        }
    }

    private func endpoints(_ receipt: ApplicationTrashReceipt) throws -> (original: Endpoint, trash: Endpoint) {
        guard !Self.insideTrash(receipt.originalURL), Self.insideTrash(receipt.trashURL.deletingLastPathComponent()),
              receipt.originalIdentity.file.device == receipt.originalIdentity.parent.device,
              receipt.originalIdentity.file.device == receipt.trashDirectoryIdentity.file.device else {
            throw ApplicationTrashError.unauthorized
        }
        let original = try Endpoint(receipt.originalURL)
        let trash = try Endpoint(receipt.trashURL)
        try original.parent.verifyOriginalParent(receipt.originalIdentity)
        try trash.parent.verifyDirectory(receipt.trashDirectoryIdentity)
        return (original, trash)
    }

    private func rename(from: Endpoint, to: Endpoint, expecting expected: ApplicationDataIdentity) throws -> ApplicationDataIdentity {
        // Path and exact metadata checks are repeated at the mutation boundary
        // with the same directory descriptors used by renameatx_np.
        try from.parent.verifyCurrentLocation()
        try to.parent.verifyCurrentLocation()
        guard try from.read() == expected else { throw ApplicationTrashError.changed }
        guard try to.vacant() else { throw ApplicationTrashError.conflict }
        let flags = UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)
        guard renameatx_np(from.parent.fd, from.name, to.parent.fd, to.name, flags) == 0 else {
            if errno == EEXIST { throw ApplicationTrashError.conflict }
            if errno == EXDEV { throw ApplicationTrashError.differentVolume }
            throw Self.posixError("Couldn’t move the reviewed item")
        }
        guard let observed = try? to.read(), expected.matchesAfterRename(observed),
              (try? from.vacant()) == true else { throw ApplicationTrashError.requiresReview }
        // If a parent moved concurrently, the recorded paths are no longer
        // reliable. Leave the journal prepared for observation and review.
        do {
            try from.parent.verifyCurrentLocation()
            try to.parent.verifyCurrentLocation()
        } catch { throw ApplicationTrashError.requiresReview }
        return observed
    }

    private static func checkTree(at url: URL, identity: ApplicationDataIdentity, fingerprint: String?) throws {
        if let fingerprint {
            let tree = try ApplicationDataTree.inspect(url, root: identity)
            guard tree.protectionReason == nil, tree.fingerprint == fingerprint else { throw ApplicationTrashError.changed }
        } else if !identity.isDirectory, identity.links != 1 {
            throw ApplicationTrashError.changed
        }
    }

    private static func insideTrash(_ url: URL) -> Bool {
        url.pathComponents.contains { [".trash", ".trashes"].contains($0.lowercased()) }
    }

    private static func checkOriginalLocation(_ url: URL, category: ApplicationDataCategory, userProtectedDirectories: [String]) throws {
        guard url.isFileURL, !insideTrash(url) else { throw ApplicationTrashError.unauthorized }
        let allowed: ApplicationPathProtection.Kind
        switch category {
        case .applicationBundle:
            allowed = .applicationBundle
            let parentKind = ApplicationPathProtection.kind(of: url.deletingLastPathComponent().path)
            guard parentKind == nil else { throw ApplicationTrashError.unauthorized }
        case .componentBundle:
            allowed = .applicationComponent
            let parent = url.deletingLastPathComponent()
            let expected: String
            switch url.pathExtension.lowercased() {
            case "wdgt": expected = "widgets"
            case "prefpane": expected = "preferencepanes"
            default: throw ApplicationTrashError.unauthorized
            }
            guard parent.lastPathComponent.lowercased() == expected,
                  parent.deletingLastPathComponent().lastPathComponent.lowercased() == "library" else {
                throw ApplicationTrashError.unauthorized
            }
        default: allowed = .applicationData
        }
        guard ApplicationPathProtection.kind(of: url.path) == allowed else { throw ApplicationTrashError.unauthorized }
        if let reason = ApplicationPathProtection.repositoryReason(in: url.deletingLastPathComponent().path) {
            throw ApplicationTrashError.protected(reason)
        }
        try checkUserProtection(url, userProtectedDirectories: userProtectedDirectories)
    }

    private static func checkUserProtection(_ url: URL, userProtectedDirectories: [String]) throws {
        if ApplicationPathProtection.overlapsUserProtectedDirectory(url.path, protectedDirectories: userProtectedDirectories) {
            throw ApplicationTrashError.protected("This item is inside or contains a user-designated protected directory.")
        }
    }

    private static func opaqueBundle(_ category: ApplicationDataCategory) -> Bool {
        category == .applicationBundle || category == .componentBundle
    }

    fileprivate static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0) && name.utf8.count <= 255
    }

    fileprivate static func posixError(_ operation: String) -> ApplicationTrashError {
        let detail = NSError(domain: NSPOSIXErrorDomain, code: Int(errno)).localizedDescription
        return .unavailable("\(operation). \(detail)")
    }
}

private extension ApplicationDataIdentity {
    /// Rename updates ctime and containing directory identity. The object,
    /// permissions, ownership, file size and last modification must agree.
    func matchesAfterRename(_ other: Self) -> Bool {
        file == other.file && mode == other.mode && owner == other.owner && group == other.group &&
            links == other.links && size == other.size && modifiedSeconds == other.modifiedSeconds &&
            modifiedNanoseconds == other.modifiedNanoseconds
    }
}

private final class DirectoryPin {
    let fd: Int32
    let url: URL
    private let identity: ApplicationFileIdentity
    private let mode: UInt16
    private let owner: UInt32
    private let group: UInt32

    init(_ url: URL) throws {
        guard let components = ApplicationDataIdentity.physicalComponents(of: url) else {
            throw ApplicationTrashError.changed
        }
        var current = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard current >= 0 else { throw ApplicationTrashMutation.posixError("Couldn’t open the containing directory") }
        for component in components {
            let next = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 {
                let error = ApplicationTrashMutation.posixError("Couldn’t open the containing directory")
                close(current)
                throw error
            }
            close(current)
            current = next
        }
        var metadata = stat()
        guard fstat(current, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR else {
            close(current)
            throw ApplicationTrashError.changed
        }
        fd = current
        self.url = url
        identity = ApplicationFileIdentity(metadata: metadata)
        mode = metadata.st_mode
        owner = metadata.st_uid
        group = metadata.st_gid
    }

    deinit { close(fd) }

    func metadata() throws -> stat {
        var item = stat()
        guard fstat(fd, &item) == 0, ApplicationFileIdentity(metadata: item) == identity,
              item.st_mode == mode, item.st_uid == owner, item.st_gid == group else { throw ApplicationTrashError.changed }
        return item
    }

    func verifyCurrentLocation() throws {
        _ = try metadata()
        let current = try DirectoryPin(url)
        guard current.identity == identity, current.mode == mode, current.owner == owner, current.group == group else {
            throw ApplicationTrashError.changed
        }
    }

    func verifyOriginalParent(_ original: ApplicationDataIdentity) throws {
        try verifyCurrentLocation()
        guard identity == original.parent, mode == original.parentMode, owner == original.parentOwner, group == original.parentGroup else {
            throw ApplicationTrashError.changed
        }
    }

    func verifyDirectory(_ expected: ApplicationDataIdentity) throws {
        try verifyCurrentLocation()
        guard identity == expected.file, let observed = ApplicationDataIdentity.read(at: url),
              expected.matchesDirectoryLocation(observed) else { throw ApplicationTrashError.changed }
    }

    func vacant(_ name: String) throws -> Bool {
        guard ApplicationTrashMutation.validName(name) else { throw ApplicationTrashError.changed }
        var item = stat()
        if fstatat(fd, name, &item, AT_SYMLINK_NOFOLLOW) == 0 { return false }
        guard errno == ENOENT else { throw ApplicationTrashMutation.posixError("Couldn’t check the destination name") }
        return true
    }
}

private struct Endpoint {
    let url: URL
    let name: String
    let parent: DirectoryPin

    init(_ url: URL) throws {
        guard ApplicationTrashMutation.validName(url.lastPathComponent),
              ApplicationDataIdentity.physicalComponents(of: url) != nil else { throw ApplicationTrashError.changed }
        self.url = url
        name = url.lastPathComponent
        parent = try DirectoryPin(url.deletingLastPathComponent())
    }

    func vacant() throws -> Bool { try parent.vacant(name) }

    func read() throws -> ApplicationDataIdentity? {
        let directory = try parent.metadata()
        var item = stat()
        guard fstatat(parent.fd, name, &item, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return nil }
            throw ApplicationTrashMutation.posixError("Couldn’t inspect the reviewed item")
        }
        let kind = item.st_mode & S_IFMT
        guard kind == S_IFREG || kind == S_IFDIR else { throw ApplicationTrashError.changed }
        return ApplicationDataIdentity(metadata: item, parent: directory)
    }
}
