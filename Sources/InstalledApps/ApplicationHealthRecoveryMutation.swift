import CryptoKit
import Darwin
import FileSafety
import Foundation

extension ApplicationDataIdentity {
    /// During a normal app quit, its database directory or preference file
    /// may change size and timestamps. The original inode and containing
    /// directory cannot change while retaining this review's authority.
    func matchesHealthSourceLocation(_ current: Self) -> Bool {
        file == current.file && parent == current.parent &&
            mode == current.mode && owner == current.owner && group == current.group &&
            parentMode == current.parentMode && parentOwner == current.parentOwner &&
            parentGroup == current.parentGroup && (isDirectory || links == 1 && current.links == 1)
    }
}

/// Health restoration is narrower than general Trash or folder Undo: one
/// exact reviewed bundle-ID data item, from one approved Trash root to one
/// missing authorized home Library child, through a same-volume rename.
package struct ApplicationHealthRecoveryMutation: Sendable {
    private let trashDirectory: @Sendable (URL) throws -> URL

    package init(trashDirectory: @escaping @Sendable (URL) throws -> URL = ApplicationTrashMutation.systemTrash) {
        self.trashDirectory = trashDirectory
    }

    /// Call only after the selected application and related processes are
    /// quiescent. Capture full current metadata for the final confirmation.
    package func prepare(_ candidate: ApplicationHealthRecoveryCandidate, operationID: UUID = UUID(),
                         userProtectedDirectories: [String] = []) throws -> ApplicationHealthRecoveryPlan {
        try Task.checkCancellation()
        let target = try ApplicationHealthRecoveryTarget(candidate.target, bundleIdentity: candidate.targetIdentity,
            infoIdentity: candidate.targetInfoIdentity, executableIdentity: candidate.targetExecutableIdentity)
        let draft = ApplicationHealthRecoveryPlan(id: operationID, candidateID: candidate.id, scanID: candidate.scanID, target: target, kind: candidate.kind,
            sourceURL: candidate.sourceURL, sourceIdentity: candidate.sourceIdentity, trashRoot: candidate.trashRoot,
            trashRootIdentity: candidate.trashRootIdentity, destinationURL: candidate.destinationURL,
            destinationParentIdentity: candidate.destinationParentIdentity, library: candidate.library, libraryIdentity: candidate.libraryIdentity,
            evidence: candidate.evidence, observedAt: candidate.observedAt, directoryFingerprint: nil)
        guard draft.isValidLocationAndEvidence else { throw ApplicationHealthRecoveryError.changed }
        let endpoints = try pinnedEndpoints(draft, userProtectedDirectories: userProtectedDirectories)
        guard let source = try endpoints.source.read(), candidate.sourceIdentity.matchesHealthSourceLocation(source),
              source.isDirectory == candidate.kind.isDirectory else { throw ApplicationHealthRecoveryError.changed }
        guard try endpoints.destination.vacant() else { throw ApplicationHealthRecoveryError.conflict }
        try verifyTarget(target)
        let fingerprint = source.isDirectory ? try HealthRecoveryTree.inspect(candidate.sourceURL, expecting: source) : nil
        let plan = draft.withSource(source, fingerprint: fingerprint)
        guard plan.isValid, try endpoints.source.read() == source else { throw ApplicationHealthRecoveryError.changed }
        guard try endpoints.destination.vacant() else { throw ApplicationHealthRecoveryError.conflict }
        try verifyLibraryAndTrash(plan)
        try verifyTarget(target)
        return plan
    }

    package func perform(_ plan: ApplicationHealthRecoveryPlan,
                         userProtectedDirectories: [String] = []) throws -> ApplicationHealthRecoveryReceipt {
        guard plan.isValid else { throw ApplicationHealthRecoveryError.invalidRecord }
        let endpoints = try pinnedEndpoints(plan, userProtectedDirectories: userProtectedDirectories)
        guard try endpoints.source.read() == plan.sourceIdentity else { throw ApplicationHealthRecoveryError.changed }
        guard try endpoints.destination.vacant() else { throw ApplicationHealthRecoveryError.conflict }
        try verifyTree(at: plan.sourceURL, identity: plan.sourceIdentity, plan: plan, cancellable: true)
        try verifyLibraryAndTrash(plan)
        try checkProtected(plan, userProtectedDirectories: userProtectedDirectories)
        try verifyTarget(plan.target)
        try Task.checkCancellation()
        let observed: ApplicationDataIdentity
        do {
            observed = try ApplicationTrashMutation.renameExclusive(from: endpoints.source, to: endpoints.destination,
                                                                     expecting: plan.sourceIdentity)
        } catch ApplicationTrashError.conflict {
            throw ApplicationHealthRecoveryError.conflict
        } catch ApplicationTrashError.changed {
            throw ApplicationHealthRecoveryError.changed
        } catch ApplicationTrashError.requiresReview {
            throw ApplicationHealthRecoveryError.needsReview
        }
        do { return try restoredReceipt(plan, observed: observed) }
        catch { throw ApplicationHealthRecoveryError.needsReview }
    }

    /// Observation uses only the recorded authorized endpoints and the
    /// restored exact item's metadata. It never lists Trash or retries a move.
    package func observe(_ plan: ApplicationHealthRecoveryPlan) throws -> ApplicationHealthRecoveryReceipt? {
        guard plan.isValid else { throw ApplicationHealthRecoveryError.invalidRecord }
        try verifyLibraryAndTrash(plan)
        let source = try Endpoint(plan.sourceURL)
        let destination = try Endpoint(plan.destinationURL)
        try source.parent.verifyDirectory(plan.trashRootIdentity)
        try destination.parent.verifyDirectory(plan.destinationParentIdentity)
        if let current = try source.read(), plan.sourceIdentity.matchesHealthSourceLocation(current) {
            // The same original object is still in Trash. Even a newly
            // occupied destination cannot establish a completed rename.
            return nil
        }
        if try source.vacant(), let restored = try destination.read(), plan.sourceIdentity.matchesAfterRename(restored) {
            return try restoredReceipt(plan, observed: restored)
        }
        throw ApplicationHealthRecoveryError.needsReview
    }

    private func restoredReceipt(_ plan: ApplicationHealthRecoveryPlan,
                                 observed: ApplicationDataIdentity) throws -> ApplicationHealthRecoveryReceipt {
        let receipt = ApplicationHealthRecoveryReceipt(planID: plan.id, sourceURL: plan.sourceURL,
            destinationURL: plan.destinationURL, sourceIdentity: plan.sourceIdentity,
            restoredIdentity: observed, directoryFingerprint: plan.directoryFingerprint)
        guard receipt.matches(plan), ApplicationDataIdentity.read(at: plan.destinationURL) == observed else {
            throw ApplicationHealthRecoveryError.needsReview
        }
        try verifyTree(at: plan.destinationURL, identity: observed, plan: plan, cancellable: false)
        try verifyLibraryAndTrash(plan)
        return receipt
    }

    private func pinnedEndpoints(_ plan: ApplicationHealthRecoveryPlan, userProtectedDirectories: [String]) throws
        -> (source: Endpoint, destination: Endpoint) {
        try verifyLibraryAndTrash(plan)
        try checkProtected(plan, userProtectedDirectories: userProtectedDirectories)
        guard plan.sourceIdentity.owner == geteuid(), plan.trashRootIdentity.owner == geteuid(),
              plan.libraryIdentity.owner == geteuid(), plan.destinationParentIdentity.owner == geteuid() else {
            throw ApplicationHealthRecoveryError.protected("Only exact user-owned application data can be restored.")
        }
        let source = try Endpoint(plan.sourceURL)
        let destination = try Endpoint(plan.destinationURL)
        try source.parent.verifyDirectory(plan.trashRootIdentity)
        try destination.parent.verifyDirectory(plan.destinationParentIdentity)
        return (source, destination)
    }

    private func verifyLibraryAndTrash(_ plan: ApplicationHealthRecoveryPlan) throws {
        guard let library = ApplicationDataIdentity.read(at: plan.library),
              plan.libraryIdentity.matchesDirectoryLocation(library),
              let parent = ApplicationDataIdentity.read(at: plan.destinationURL.deletingLastPathComponent()),
              plan.destinationParentIdentity.matchesDirectoryLocation(parent),
              parent.parent == library.file,
              let trash = try? SmartDeleteTrashRoot.approve(plan.trashRoot, resolver: trashDirectory),
              plan.trashRootIdentity.matchesDirectoryLocation(trash.identity),
              let resolved = try? trashDirectory(plan.destinationURL.deletingLastPathComponent()),
              SmartDeleteTrashRoot.sameLocation(resolved, plan.trashRoot),
              trash.identity.file.device == parent.file.device else {
            throw ApplicationHealthRecoveryError.changed
        }
        let libraryPin = try DirectoryPin(plan.library)
        try libraryPin.verifyDirectory(plan.libraryIdentity)
    }

    private func checkProtected(_ plan: ApplicationHealthRecoveryPlan, userProtectedDirectories: [String]) throws {
        guard ApplicationPathProtection.kind(of: plan.library.path) == .applicationData,
              ApplicationPathProtection.kind(of: plan.destinationURL.path) == .applicationData else {
            throw ApplicationHealthRecoveryError.protected("Only the exact standard application support or preferences location can be restored.")
        }
        if let reason = ApplicationPathProtection.repositoryReason(in: plan.destinationURL.deletingLastPathComponent().path) {
            throw ApplicationHealthRecoveryError.protected(reason)
        }
        if [plan.sourceURL, plan.destinationURL].contains(where: {
            ApplicationPathProtection.overlapsUserProtectedDirectory($0.path, protectedDirectories: userProtectedDirectories)
        }) {
            throw ApplicationHealthRecoveryError.protected("A user-designated protected directory prevents this restoration.")
        }
    }

    private func verifyTarget(_ target: ApplicationHealthRecoveryTarget) throws {
        guard targetStampsMatch(target),
              let metadata = ApplicationBundleMetadata(at: target.url), metadata.identity == target.identity,
              metadata.metadataComplete, metadata.bundleID == target.bundleID, metadata.version == target.version,
              metadata.build == target.build, metadata.executableURL == target.executableURL,
              targetStampsMatch(target) else { throw ApplicationHealthRecoveryError.changed }
    }

    private func targetStampsMatch(_ target: ApplicationHealthRecoveryTarget) -> Bool {
        ApplicationDataIdentity.read(at: target.url) == target.bundleIdentity &&
            ApplicationDataIdentity.read(at: target.url.appending(path: "Contents/Info.plist")) == target.infoIdentity &&
            ApplicationDataIdentity.read(at: target.executableURL) == target.executableIdentity
    }

    private func verifyTree(at url: URL, identity: ApplicationDataIdentity, plan: ApplicationHealthRecoveryPlan,
                            cancellable: Bool) throws {
        if let expected = plan.directoryFingerprint {
            guard try HealthRecoveryTree.inspect(url, expecting: identity, cancellable: cancellable) == expected else {
                throw ApplicationHealthRecoveryError.changed
            }
        } else if identity.isDirectory || identity.links != 1 {
            throw ApplicationHealthRecoveryError.changed
        }
    }
}

/// The whole reviewed directory moves as one object, including any related
/// database, WAL and SHM files. Fingerprint metadata only, relative to its
/// root; never follow a link, read a file's contents, or enter a mounted tree.
private struct HealthRecoveryTree {
    private struct Entry: Codable {
        let path: String
        let identity: ApplicationDataIdentity
    }

    private static let protectedNames: Set<String> = ["credentials", "keychains", "group containers", "backups.backupdb", "mobilesync"]
    let device: Int32
    let cancellable: Bool
    private var entries: [Entry] = []

    static func inspect(_ url: URL, expecting expected: ApplicationDataIdentity, cancellable: Bool = true) throws -> String {
        if cancellable { try Task.checkCancellation() }
        guard expected.isDirectory, expected.owner == geteuid() else { throw ApplicationHealthRecoveryError.changed }
        let endpoint = try Endpoint(url)
        guard try endpoint.read() == expected else { throw ApplicationHealthRecoveryError.changed }
        let fd = openat(endpoint.parent.fd, endpoint.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ApplicationHealthRecoveryError.changed }
        var traversal = HealthRecoveryTree(device: expected.file.device, cancellable: cancellable)
        let parentMetadata: stat
        do { parentMetadata = try endpoint.parent.metadata() }
        catch { close(fd); throw error }
        try traversal.walk(fd, expecting: expected, parent: parentMetadata, path: [], depth: 0)
        guard try endpoint.read() == expected else { throw ApplicationHealthRecoveryError.changed }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var digest = SHA256()
        for entry in traversal.entries.sorted(by: { $0.path < $1.path }) {
            if cancellable { try Task.checkCancellation() }
            digest.update(data: try encoder.encode(entry))
            digest.update(data: Data([0]))
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Owns fd on every return path.
    private mutating func walk(_ fd: Int32, expecting expected: ApplicationDataIdentity, parent: stat,
                               path: [String], depth: Int) throws {
        var before = stat()
        guard depth <= 64, fstat(fd, &before) == 0,
              ApplicationDataIdentity(metadata: before, parent: parent) == expected,
              let stream = fdopendir(fd) else {
            close(fd)
            throw ApplicationHealthRecoveryError.changed
        }
        defer { closedir(stream) }
        while true {
            if cancellable { try Task.checkCancellation() }
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw ApplicationHealthRecoveryError.changed }
                break
            }
            let length = Int(entry.pointee.d_namlen)
            guard let name = withUnsafeBytes(of: &entry.pointee.d_name, {
                String(bytes: $0.prefix(length), encoding: .utf8)
            }) else { throw ApplicationHealthRecoveryError.changed }
            if name == "." || name == ".." { continue }
            guard entries.count < 100_000, ApplicationTrashMutation.validName(name) else {
                throw ApplicationHealthRecoveryError.unavailable("This support directory exceeds the safe recovery inspection limit.")
            }
            let childPath = path + [name]
            let relative = childPath.joined(separator: "/")
            if let kind = ApplicationPathProtection.kind(of: relative), kind != .applicationData {
                throw ApplicationHealthRecoveryError.protected("The support directory contains another protected package, repository or credentials location.")
            }
            guard !Self.protectedNames.contains(name.lowercased()) else {
                throw ApplicationHealthRecoveryError.protected("The support directory contains potentially shared or protected data.")
            }
            var item = stat()
            guard fstatat(fd, name, &item, AT_SYMLINK_NOFOLLOW) == 0, item.st_ino == entry.pointee.d_ino,
                  item.st_dev == device, item.st_uid == geteuid() else { throw ApplicationHealthRecoveryError.changed }
            let type = item.st_mode & S_IFMT
            guard type == S_IFDIR || type == S_IFREG && item.st_nlink == 1 else {
                throw ApplicationHealthRecoveryError.protected("A redirected, linked or unsupported item requires manual recovery.")
            }
            let identity = ApplicationDataIdentity(metadata: item, parent: before)
            entries.append(Entry(path: relative, identity: identity))
            if type == S_IFDIR {
                guard depth < 64 else {
                    throw ApplicationHealthRecoveryError.unavailable("This support directory exceeds the safe recovery inspection depth.")
                }
                let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { throw ApplicationHealthRecoveryError.changed }
                try walk(child, expecting: identity, parent: before, path: childPath, depth: depth + 1)
            }
        }
        var after = stat()
        guard fstat(fd, &after) == 0, ApplicationDataIdentity(metadata: after, parent: parent) == expected else {
            throw ApplicationHealthRecoveryError.changed
        }
    }
}
