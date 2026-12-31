import CryptoKit
import Darwin
import FileSafety
import Foundation

enum ApplicationBackupPaths {
    static func workspace(parent: URL, id: UUID) -> URL {
        parent.appending(component: ".upkima-\(id.uuidString)-staging", directoryHint: .isDirectory)
    }

    static func archive(root: ApplicationBackupRoot, id: UUID) -> URL {
        root.url.appending(component: "ApplicationBackup-\(id.uuidString)", directoryHint: .isDirectory)
    }

    static func trashName(_ id: UUID) -> String { "Upkima Backup-\(id.uuidString)" }

    static func looseTrashName(_ id: UUID) -> String { "Upkima Migrated-\(id.uuidString).app" }
}

/// Effects are limited to an exact managed archive directory or a verified
/// extracted app. Every publication and removal is a same-volume exclusive
/// rename from descriptor-pinned endpoints. Source apps are never mutated.
package struct ApplicationBackupMutation: Sendable {
    private let trashDirectory: @Sendable (URL) throws -> URL
    private static let maximumManifestBytes = 16 * 1024 * 1024

    package init(trashDirectory: @escaping @Sendable (URL) throws -> URL = ApplicationTrashMutation.systemTrash) {
        self.trashDirectory = trashDirectory
    }

    package func approveRoot(_ url: URL) throws -> ApplicationBackupRoot {
        guard let canonical = canonicalMetadataURL(url), let stamp = ApplicationDataIdentity.read(at: canonical),
              stamp.isDirectory, stamp.owner == geteuid(), stamp.mode & S_IWUSR != 0,
              canonical.path != "/", !Self.insideTrash(canonical),
              (try? canonical.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true else {
            throw ApplicationBackupError.unavailable("Choose an accessible, local, user-owned application backup directory.")
        }
        let root = ApplicationBackupRoot(url: canonical, identity: stamp)
        try validateRoot(root)
        return root
    }

    /// The existing configured home Library is verified by the service. Only
    /// these exact children are created, without following directory aliases.
    package func makeDefaultRoot(library: URL, userProtectedDirectories: [String] = []) throws -> ApplicationBackupRoot {
        guard let canonical = canonicalMetadataURL(library),
              canonical.lastPathComponent.caseInsensitiveCompare("Library") == .orderedSame,
              ApplicationPathProtection.kind(of: canonical.path) == .applicationData,
              let identity = ApplicationDataIdentity.read(at: canonical), identity.isDirectory,
              identity.owner == geteuid(), !Self.insideTrash(canonical) else {
            throw ApplicationBackupError.protected("The configured home Library could not be verified.")
        }
        let names = ["Backups", "Upkima", "Applications"]
        let destination = names.reduce(canonical) { $0.appending(component: $1, directoryHint: .isDirectory) }
        try Self.checkProtection(destination, userProtectedDirectories)
        let root = try makeDirectories(names, parent: ApplicationBackupRoot(url: canonical, identity: identity))
        return try approveRoot(root.url)
    }

    /// A dedicated subtree protects existing user documents in the chosen
    /// parent from being treated as Upkima-managed archives.
    package func makeCustomRoot(parent: URL, userProtectedDirectories: [String] = []) throws -> ApplicationBackupRoot {
        let approved = try approveRoot(parent)
        let names = ["Upkima Backups", "Applications"]
        let destination = names.reduce(approved.url) { $0.appending(component: $1, directoryHint: .isDirectory) }
        try Self.checkProtection(destination, userProtectedDirectories)
        let root = try makeDirectories(names, parent: approved)
        return try approveRoot(root.url)
    }

    private func makeDirectories(_ names: [String], parent: ApplicationBackupRoot) throws -> ApplicationBackupRoot {
        var current = parent
        for name in names {
            if let reason = ApplicationPathProtection.repositoryReason(in: current.url.path) {
                throw ApplicationBackupError.protected(reason)
            }
            let pin = try DirectoryPin(current.url)
            try pin.verifyDirectory(current.identity)
            if try pin.vacant(name) {
                guard mkdirat(pin.fd, name, 0o700) == 0 else {
                    throw ApplicationTrashMutation.posixError("Couldn’t create the application backup directory")
                }
            }
            let url = current.url.appending(component: name, directoryHint: .isDirectory)
            let endpoint = try Endpoint(url)
            try endpoint.parent.verifyDirectory(current.identity)
            guard let stamp = try endpoint.read(), stamp.isDirectory, stamp.owner == geteuid(),
                  stamp.file.device == current.identity.file.device else { throw ApplicationBackupError.changed }
            try pin.verifyCurrentLocation()
            current = ApplicationBackupRoot(url: url, identity: stamp)
        }
        return current
    }

    package func validateRoot(_ root: ApplicationBackupRoot) throws {
        guard root.isValid, root.identity.owner == geteuid(), root.identity.mode & S_IWUSR != 0,
              canonicalMetadataURL(root.url)?.path == root.url.path,
              !Self.insideTrash(root.url),
              (try? root.url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true,
              let current = ApplicationDataIdentity.read(at: root.url),
              root.identity.matchesDirectoryLocation(current) else { throw ApplicationBackupError.changed }
        let kind = ApplicationPathProtection.kind(of: root.url.path)
        guard kind == nil || kind == .applicationBackup else {
            throw ApplicationBackupError.protected("Choose a backup directory outside protected application data and system locations.")
        }
        let pinned = try DirectoryPin(root.url)
        try pinned.verifyDirectory(root.identity)
        if let reason = ApplicationPathProtection.repositoryReason(in: root.url.path) {
            throw ApplicationBackupError.protected(reason)
        }
        try pinned.verifyCurrentLocation()
    }

    package func prepareCreate(source: ApplicationBackupSource, root: ApplicationBackupRoot,
                               id: UUID = UUID(), userProtectedDirectories: [String] = []) throws -> ApplicationBackupCreatePlan {
        guard source.isValid, source.isCurrent(),
              ApplicationPathProtection.userProtectionReason(for: root.url.path, userProtectedDirectories: [source.originalURL.path]) == nil else {
            throw ApplicationBackupError.changed
        }
        try validateRoot(root)
        try Self.checkProtection(root.url, userProtectedDirectories)
        let workspace = ApplicationBackupPaths.workspace(parent: root.url, id: id)
        let destination = ApplicationBackupPaths.archive(root: root, id: id)
        let pin = try DirectoryPin(root.url)
        try pin.verifyDirectory(root.identity)
        guard try pin.vacant(workspace.lastPathComponent), try pin.vacant(destination.lastPathComponent) else {
            throw ApplicationBackupError.conflict
        }
        return ApplicationBackupCreatePlan(id: id, source: source, root: root, workspaceURL: workspace, destinationURL: destination)
    }

    package func makeCreateWorkspace(_ plan: ApplicationBackupCreatePlan,
                                     userProtectedDirectories: [String] = []) throws -> ApplicationBackupWorkspace {
        guard ApplicationBackupPlan.create(plan).isValid, plan.source.isCurrent() else { throw ApplicationBackupError.changed }
        try validateRoot(plan.root)
        try Self.checkProtection(plan.workspaceURL, userProtectedDirectories)
        return try makeWorkspace(plan.workspaceURL, parentURL: plan.root.url, parent: plan.root.identity)
    }

    package func verifyCreateStage(_ plan: ApplicationBackupCreatePlan, workspace: ApplicationBackupWorkspace,
                                   archive: StagedApplicationArchive) throws -> ApplicationBackupVerifiedCreate {
        guard ApplicationBackupPlan.create(plan).isValid, workspace.url == plan.workspaceURL,
              plan.source.isCurrent(), archive.sourceURL.path == plan.source.originalURL.path,
              archive.sourceIdentity == plan.source.identity,
              archive.url.deletingLastPathComponent().path == workspace.url.path,
              archive.url.pathExtension.lowercased() == "zip", !archive.identity.isDirectory,
              archive.identity.links == 1, archive.identity.size == archive.integrity.archiveBytes else {
            throw ApplicationBackupError.changed
        }
        try validateRoot(plan.root)
        let initial = try verifyWorkspace(workspace, parent: plan.root.identity)
        try verifyContents(workspace.url, directory: initial, names: [archive.url.lastPathComponent])
        guard ApplicationDataIdentity.read(at: archive.url) == archive.identity else { throw ApplicationBackupError.changed }

        let manifest = ApplicationBackupManifest(operationID: plan.id, source: plan.source, createdAt: Date(), integrity: archive.integrity)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(manifest)
        guard bytes.count <= Self.maximumManifestBytes else {
            throw ApplicationBackupError.unavailable("The archive manifest exceeds the supported size.")
        }
        let pin = try DirectoryPin(workspace.url)
        try pin.verifyDirectory(initial)
        let manifestName = "manifest.json"
        guard try pin.vacant(manifestName) else { throw ApplicationBackupError.conflict }
        let fd = openat(pin.fd, manifestName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ApplicationTrashMutation.posixError("Couldn’t write the archive manifest") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        try handle.write(contentsOf: bytes)
        try handle.synchronize()
        try handle.close()
        try pin.verifyCurrentLocation()
        let manifestURL = workspace.url.appending(component: manifestName)
        guard let stamp = ApplicationDataIdentity.read(at: manifestURL), !stamp.isDirectory,
              let directory = ApplicationDataIdentity.read(at: workspace.url),
              initial.matchesDirectoryLocation(directory), plan.source.isCurrent() else { throw ApplicationBackupError.changed }

        let verified = ApplicationBackupVerifiedCreate(plan: plan,
            workspace: ApplicationBackupWorkspace(url: workspace.url, identity: directory),
            archive: archive, manifest: manifest, manifestIdentity: stamp, manifestSHA256: Self.digest(bytes))
        try validateCreateStage(verified)
        return verified
    }

    package func publishCreate(_ verified: ApplicationBackupVerifiedCreate,
                               userProtectedDirectories: [String] = []) throws -> ApplicationBackupEntry {
        let plan = verified.plan
        try Self.checkProtection(plan.destinationURL, userProtectedDirectories)
        try validateCreateStage(verified)
        guard plan.source.isCurrent() else { throw ApplicationBackupError.changed }
        let staging = try Endpoint(verified.workspace.url)
        let final = try Endpoint(plan.destinationURL)
        try staging.parent.verifyDirectory(plan.root.identity)
        try final.parent.verifyDirectory(plan.root.identity)
        let observed = try ApplicationTrashMutation.renameExclusive(from: staging, to: final, expecting: verified.workspace.identity)
        do { return try observedEntry(verified, directory: observed) }
        catch { throw ApplicationBackupError.needsReview }
    }

    private func validateCreateStage(_ verified: ApplicationBackupVerifiedCreate) throws {
        let plan = verified.plan
        var pending = ApplicationBackupPending(plan: .create(plan))
        pending.verified = .create(verified)
        guard pending.isValid else { throw ApplicationBackupError.invalidRecord }
        try validateRoot(plan.root)
        let current = try verifyWorkspace(verified.workspace, parent: plan.root.identity)
        guard current == verified.workspace.identity else { throw ApplicationBackupError.changed }
        try validateArtifact(directoryURL: verified.workspace.url, directoryIdentity: current,
                             archiveName: verified.archive.url.lastPathComponent, archiveIdentity: verified.archive.identity,
                             manifestIdentity: verified.manifestIdentity, manifest: verified.manifest, digest: verified.manifestSHA256)
    }

    private func observedEntry(_ verified: ApplicationBackupVerifiedCreate, directory: ApplicationDataIdentity) throws -> ApplicationBackupEntry {
        let destination = verified.plan.destinationURL
        let entry = ApplicationBackupEntry(manifest: verified.manifest, root: verified.plan.root,
            directoryURL: destination, directoryIdentity: directory,
            archiveURL: destination.appending(component: verified.archive.url.lastPathComponent),
            archiveIdentity: verified.archive.identity, manifestURL: destination.appending(component: "manifest.json"),
            manifestIdentity: verified.manifestIdentity, manifestSHA256: verified.manifestSHA256)
        try validateEntry(entry)
        return entry
    }

    /// Verify exact saved addresses, identities and authenticated manifest.
    /// The codec independently streams the archive digest and verifies its
    /// extracted bundle before any restore.
    package func validateEntry(_ entry: ApplicationBackupEntry) throws {
        guard entry.isValid, !entry.isRemoved else { throw ApplicationBackupError.changed }
        try validateRoot(entry.root)
        try validateArtifact(directoryURL: entry.directoryURL, directoryIdentity: entry.directoryIdentity,
                             archiveName: entry.archiveURL.lastPathComponent, archiveIdentity: entry.archiveIdentity,
                             manifestIdentity: entry.manifestIdentity, manifest: entry.manifest, digest: entry.manifestSHA256)
        try validateRoot(entry.root)
    }

    package func prepareRestore(entry: ApplicationBackupEntry, destination: URL, id: UUID = UUID(),
                                userProtectedDirectories: [String] = []) throws -> ApplicationBackupRestorePlan {
        try validateEntry(entry)
        guard destination.lastPathComponent == entry.manifest.source.originalURL.lastPathComponent else {
            throw ApplicationBackupError.changed
        }
        try Self.checkRestoreLocation(destination, userProtectedDirectories)
        let parent = destination.deletingLastPathComponent()
        guard let stamp = ApplicationDataIdentity.read(at: parent), stamp.isDirectory else { throw ApplicationBackupError.changed }
        let workspace = ApplicationBackupPaths.workspace(parent: parent, id: id)
        let pin = try DirectoryPin(parent)
        try pin.verifyDirectory(stamp)
        guard try pin.vacant(destination.lastPathComponent), try pin.vacant(workspace.lastPathComponent) else {
            throw ApplicationBackupError.conflict
        }
        return ApplicationBackupRestorePlan(id: id, entry: entry, destinationURL: destination,
                                            destinationParentIdentity: stamp, workspaceURL: workspace)
    }

    package func makeRestoreWorkspace(_ plan: ApplicationBackupRestorePlan,
                                      userProtectedDirectories: [String] = []) throws -> ApplicationBackupWorkspace {
        guard ApplicationBackupPlan.restore(plan).isValid else { throw ApplicationBackupError.invalidRecord }
        try validateEntry(plan.entry)
        try Self.checkRestoreLocation(plan.destinationURL, userProtectedDirectories)
        return try makeWorkspace(plan.workspaceURL, parentURL: plan.destinationURL.deletingLastPathComponent(),
                                 parent: plan.destinationParentIdentity)
    }

    package func verifyRestoreStage(_ plan: ApplicationBackupRestorePlan, workspace: ApplicationBackupWorkspace,
                                    extracted: ExtractedApplicationArchive) throws -> ApplicationBackupVerifiedRestore {
        guard ApplicationBackupPlan.restore(plan).isValid, workspace.url == plan.workspaceURL,
              extracted.url.deletingLastPathComponent().path == workspace.url.path,
              extracted.url.lastPathComponent == plan.destinationURL.lastPathComponent,
              extracted.integrity == plan.entry.manifest.integrity,
              extracted.identity.isDirectory,
              ApplicationDataIdentity.read(at: extracted.url) == extracted.identity else { throw ApplicationBackupError.changed }
        let current = try verifyWorkspace(workspace, parent: plan.destinationParentIdentity)
        try verifyContents(workspace.url, directory: current, names: [extracted.url.lastPathComponent])
        let verified = ApplicationBackupVerifiedRestore(plan: plan,
            workspace: ApplicationBackupWorkspace(url: workspace.url, identity: current), extracted: extracted)
        try validateRestoreStage(verified)
        return verified
    }

    package func publishRestore(_ verified: ApplicationBackupVerifiedRestore,
                                userProtectedDirectories: [String] = []) throws -> ApplicationBackupRestoreReceipt {
        let plan = verified.plan
        try Self.checkRestoreLocation(plan.destinationURL, userProtectedDirectories)
        try validateRestoreStage(verified)
        let source = try Endpoint(verified.extracted.url)
        let destination = try Endpoint(plan.destinationURL)
        try source.parent.verifyDirectory(verified.workspace.identity)
        try destination.parent.verifyDirectory(plan.destinationParentIdentity)
        let restored = try ApplicationTrashMutation.renameExclusive(from: source, to: destination, expecting: verified.extracted.identity)
        guard ApplicationDataIdentity.read(at: plan.destinationURL) == restored else { throw ApplicationBackupError.needsReview }
        let receipt = ApplicationBackupRestoreReceipt(planID: plan.id, entryID: plan.entry.id,
                                                      destinationURL: plan.destinationURL, restoredIdentity: restored)
        // This directory was created exclusively for this operation. Remove
        // it only if it is still the exact private, empty directory.
        try? retireEmptyWorkspace(verified.workspace)
        return receipt
    }

    private func validateRestoreStage(_ verified: ApplicationBackupVerifiedRestore) throws {
        let plan = verified.plan
        var pending = ApplicationBackupPending(plan: .restore(plan))
        pending.verified = .restore(verified)
        guard pending.isValid else { throw ApplicationBackupError.invalidRecord }
        try validateEntry(plan.entry)
        let current = try verifyWorkspace(verified.workspace, parent: plan.destinationParentIdentity)
        guard current == verified.workspace.identity,
              ApplicationDataIdentity.read(at: verified.extracted.url) == verified.extracted.identity else {
            throw ApplicationBackupError.changed
        }
        try verifyContents(verified.workspace.url, directory: current, names: [verified.extracted.url.lastPathComponent])
    }

    package func prepareRemoval(entry: ApplicationBackupEntry, id: UUID = UUID(),
                                userProtectedDirectories: [String] = []) throws -> ApplicationBackupRemovalPlan {
        try validateEntry(entry)
        try Self.checkProtection(entry.directoryURL, userProtectedDirectories)
        let trash = try trashDirectory(entry.directoryURL)
        guard Self.insideTrash(trash), let stamp = ApplicationDataIdentity.read(at: trash), stamp.isDirectory,
              stamp.owner == geteuid(), stamp.file.device == entry.directoryIdentity.file.device else {
            throw ApplicationBackupError.unavailable("The archive’s same-volume macOS Trash directory could not be verified.")
        }
        let destination = trash.appending(component: ApplicationBackupPaths.trashName(id), directoryHint: .isDirectory)
        try Self.checkProtection(destination, userProtectedDirectories)
        let pin = try DirectoryPin(trash)
        try pin.verifyDirectory(stamp)
        guard try pin.vacant(destination.lastPathComponent) else { throw ApplicationBackupError.conflict }
        return ApplicationBackupRemovalPlan(id: id, entry: entry, trashURL: destination, trashDirectoryIdentity: stamp)
    }

    package func removeArchive(_ plan: ApplicationBackupRemovalPlan,
                               userProtectedDirectories: [String] = []) throws -> ApplicationBackupRemovalReceipt {
        guard ApplicationBackupPlan.removal(plan).isValid else { throw ApplicationBackupError.invalidRecord }
        try validateEntry(plan.entry)
        try Self.checkProtection(plan.entry.directoryURL, userProtectedDirectories)
        try Self.checkProtection(plan.trashURL, userProtectedDirectories)
        let resolved = try trashDirectory(plan.entry.directoryURL)
        guard ApplicationDataIdentity.physicalComponents(of: resolved) ==
                ApplicationDataIdentity.physicalComponents(of: plan.trashURL.deletingLastPathComponent()),
              Self.insideTrash(resolved) else { throw ApplicationBackupError.changed }
        let original = try Endpoint(plan.entry.directoryURL)
        let destination = try Endpoint(plan.trashURL)
        try original.parent.verifyDirectory(plan.entry.root.identity)
        try destination.parent.verifyDirectory(plan.trashDirectoryIdentity)
        let observed = try ApplicationTrashMutation.renameExclusive(from: original, to: destination,
                                                                     expecting: plan.entry.directoryIdentity)
        do { return try removalReceipt(plan, observed: observed) }
        catch { throw ApplicationBackupError.needsReview }
    }

    private func removalReceipt(_ plan: ApplicationBackupRemovalPlan, observed: ApplicationDataIdentity) throws -> ApplicationBackupRemovalReceipt {
        try validateArtifact(directoryURL: plan.trashURL, directoryIdentity: observed,
                             archiveName: plan.entry.archiveURL.lastPathComponent, archiveIdentity: plan.entry.archiveIdentity,
                             manifestIdentity: plan.entry.manifestIdentity, manifest: plan.entry.manifest,
                             digest: plan.entry.manifestSHA256)
        return ApplicationBackupRemovalReceipt(planID: plan.id, entryID: plan.entry.id, trashURL: plan.trashURL,
                                              trashedIdentity: observed)
    }

    /// Migration is a separate, explicitly reviewed effect. Even an exact
    /// verified archive grants no general authority to remove its source.
    package func prepareLooseRemoval(entry: ApplicationBackupEntry, id: UUID = UUID(),
                                     userProtectedDirectories: [String] = []) throws -> ApplicationBackupLooseRemovalPlan {
        try validateLooseSource(entry, userProtectedDirectories: userProtectedDirectories)
        let source = entry.manifest.source
        let trash = try trashDirectory(source.originalURL)
        guard Self.insideTrash(trash), let stamp = ApplicationDataIdentity.read(at: trash),
              stamp.isDirectory, stamp.owner == geteuid(), stamp.file.device == source.identity.file.device else {
            throw ApplicationBackupError.unavailable("The loose application's same-volume Trash directory could not be verified.")
        }
        let destination = trash.appending(component: ApplicationBackupPaths.looseTrashName(id), directoryHint: .isDirectory)
        try Self.checkProtection(destination, userProtectedDirectories)
        let pin = try DirectoryPin(trash)
        try pin.verifyDirectory(stamp)
        guard try pin.vacant(destination.lastPathComponent) else { throw ApplicationBackupError.conflict }
        return ApplicationBackupLooseRemovalPlan(id: id, entry: entry, trashURL: destination, trashDirectoryIdentity: stamp)
    }

    package func removeLooseSource(_ plan: ApplicationBackupLooseRemovalPlan,
                                   userProtectedDirectories: [String] = []) throws -> ApplicationBackupLooseRemovalReceipt {
        guard ApplicationBackupPlan.sourceRemoval(plan).isValid else { throw ApplicationBackupError.invalidRecord }
        try validateLooseSource(plan.entry, userProtectedDirectories: userProtectedDirectories)
        try Self.checkProtection(plan.trashURL, userProtectedDirectories)
        let source = plan.entry.manifest.source
        let resolved = try trashDirectory(source.originalURL)
        guard Self.insideTrash(resolved), ApplicationDataIdentity.physicalComponents(of: resolved) ==
                ApplicationDataIdentity.physicalComponents(of: plan.trashURL.deletingLastPathComponent()) else {
            throw ApplicationBackupError.changed
        }
        let original = try Endpoint(source.originalURL)
        let destination = try Endpoint(plan.trashURL)
        try original.parent.verifyOriginalParent(source.identity)
        try destination.parent.verifyDirectory(plan.trashDirectoryIdentity)
        let observed = try ApplicationTrashMutation.renameExclusive(from: original, to: destination, expecting: source.identity)
        do { return try looseRemovalReceipt(plan, observed: observed) }
        catch { throw ApplicationBackupError.needsReview }
    }

    private func validateLooseSource(_ entry: ApplicationBackupEntry, userProtectedDirectories: [String]) throws {
        try validateEntry(entry)
        let source = entry.manifest.source
        let kind = ApplicationPathProtection.kind(of: source.originalURL.path)
        let parentKind = ApplicationPathProtection.kind(of: source.originalURL.deletingLastPathComponent().path)
        guard entry.isVerified, source.isHistoricalBackup, !source.hasManagedClaims, source.location == .additional,
              source.identity.owner == geteuid(), source.identity.file.device == source.identity.parent.device,
              source.isCurrent(), !Self.insideTrash(source.originalURL),
              kind == .applicationBundle || kind == .applicationBackup,
              parentKind == nil || parentKind == .applicationBackup,
              !ApplicationPathProtection.overlapsUserProtectedDirectory(source.originalURL.path, protectedDirectories: [entry.directoryURL.path])
        else { throw ApplicationBackupError.protected("Only the exact reviewed standalone historical application can be moved to Trash.") }
        if let reason = ApplicationPathProtection.repositoryReason(in: source.originalURL.deletingLastPathComponent().path) {
            throw ApplicationBackupError.protected(reason)
        }
        try Self.checkProtection(source.originalURL, userProtectedDirectories)
    }

    private func looseRemovalReceipt(_ plan: ApplicationBackupLooseRemovalPlan,
                                     observed: ApplicationDataIdentity) throws -> ApplicationBackupLooseRemovalReceipt {
        let source = plan.entry.manifest.source
        guard source.identity.matchesAfterRename(observed),
              let root = ApplicationDataIdentity.physicalComponents(of: source.originalURL),
              let executable = ApplicationDataIdentity.physicalComponents(of: source.executableURL),
              executable.starts(with: root), executable.count > root.count else { throw ApplicationBackupError.needsReview }
        let relocatedExecutable = executable.dropFirst(root.count).reduce(plan.trashURL) { $0.appending(component: $1) }
        guard ApplicationDataIdentity.read(at: plan.trashURL.appending(path: "Contents/Info.plist")) == source.infoIdentity,
              ApplicationDataIdentity.read(at: relocatedExecutable) == source.executableIdentity else {
            throw ApplicationBackupError.needsReview
        }
        try validateEntry(plan.entry)
        return ApplicationBackupLooseRemovalReceipt(planID: plan.id, entryID: plan.entry.id,
            originalURL: source.originalURL, trashURL: plan.trashURL, originalIdentity: source.identity,
            trashedIdentity: observed, trashDirectoryIdentity: plan.trashDirectoryIdentity)
    }

    /// Only observe exact endpoints recorded by the durable intent. Never
    /// replay a publication, restore, removal or staging cleanup here.
    package func observe(_ pending: ApplicationBackupPending) throws -> ApplicationBackupEffectReceipt? {
        guard pending.isValid else { throw ApplicationBackupError.invalidRecord }
        switch pending.plan {
        case .create(let plan):
            try validateRoot(plan.root)
            let workspace = try Endpoint(plan.workspaceURL)
            let destination = try Endpoint(plan.destinationURL)
            try workspace.parent.verifyDirectory(plan.root.identity)
            try destination.parent.verifyDirectory(plan.root.identity)
            if try workspace.vacant(), try destination.vacant() { return nil }
            if case .create(let verified) = pending.verified, try workspace.vacant(),
               let observed = try destination.read(), verified.workspace.identity.matchesAfterRename(observed) {
                return try .created(observedEntry(verified, directory: observed))
            }
        case .restore(let plan):
            let workspace = try Endpoint(plan.workspaceURL)
            let destination = try Endpoint(plan.destinationURL)
            try workspace.parent.verifyDirectory(plan.destinationParentIdentity)
            try destination.parent.verifyDirectory(plan.destinationParentIdentity)
            if try workspace.vacant(), try destination.vacant() { return nil }
            if case .restore(let verified) = pending.verified,
               let observed = try destination.read(), verified.extracted.identity.matchesAfterRename(observed) {
                if let stamp = try workspace.read() {
                    guard verified.workspace.identity.matchesDirectoryLocation(stamp) else { throw ApplicationBackupError.needsReview }
                    try verifyContents(workspace.url, directory: stamp, names: [])
                }
                return .restored(ApplicationBackupRestoreReceipt(planID: plan.id, entryID: plan.entry.id,
                    destinationURL: plan.destinationURL, restoredIdentity: observed))
            }
        case .removal(let plan):
            try validateRoot(plan.entry.root)
            let original = try Endpoint(plan.entry.directoryURL)
            let trash = try Endpoint(plan.trashURL)
            try original.parent.verifyDirectory(plan.entry.root.identity)
            try trash.parent.verifyDirectory(plan.trashDirectoryIdentity)
            if try original.read() == plan.entry.directoryIdentity {
                try validateEntry(plan.entry)
                return nil
            }
            if try original.vacant(), let observed = try trash.read(),
               plan.entry.directoryIdentity.matchesAfterRename(observed) {
                return try .removed(removalReceipt(plan, observed: observed))
            }
        case .sourceRemoval(let plan):
            let source = plan.entry.manifest.source
            let original = try Endpoint(source.originalURL)
            let trash = try Endpoint(plan.trashURL)
            try original.parent.verifyOriginalParent(source.identity)
            try trash.parent.verifyDirectory(plan.trashDirectoryIdentity)
            if try original.read() == source.identity, source.isCurrent() { return nil }
            if try original.vacant(), let observed = try trash.read(), source.identity.matchesAfterRename(observed) {
                return try .sourceRemoved(looseRemovalReceipt(plan, observed: observed))
            }
        }
        throw ApplicationBackupError.needsReview
    }

    private func makeWorkspace(_ url: URL, parentURL: URL, parent: ApplicationDataIdentity) throws -> ApplicationBackupWorkspace {
        guard url.deletingLastPathComponent().path == parentURL.path else { throw ApplicationBackupError.changed }
        let pinned = try DirectoryPin(parentURL)
        try pinned.verifyDirectory(parent)
        let name = url.lastPathComponent
        guard try pinned.vacant(name) else { throw ApplicationBackupError.conflict }
        guard mkdirat(pinned.fd, name, 0o700) == 0 else {
            throw ApplicationTrashMutation.posixError("Couldn’t create the private archive workspace")
        }
        try pinned.verifyCurrentLocation()
        guard let stamp = ApplicationDataIdentity.read(at: url), stamp.isDirectory,
              stamp.parent == parent.file, stamp.file.device == parent.file.device,
              stamp.owner == geteuid(), stamp.mode & 0o077 == 0 else { throw ApplicationBackupError.needsReview }
        return ApplicationBackupWorkspace(url: url, identity: stamp)
    }

    private func verifyWorkspace(_ workspace: ApplicationBackupWorkspace, parent: ApplicationDataIdentity) throws -> ApplicationDataIdentity {
        let endpoint = try Endpoint(workspace.url)
        try endpoint.parent.verifyDirectory(parent)
        guard let stamp = try endpoint.read(), workspace.identity.matchesDirectoryLocation(stamp),
              stamp.owner == geteuid(), stamp.mode & 0o077 == 0 else { throw ApplicationBackupError.changed }
        return stamp
    }

    private func retireEmptyWorkspace(_ workspace: ApplicationBackupWorkspace) throws {
        let endpoint = try Endpoint(workspace.url)
        guard let current = try endpoint.read(), workspace.identity.matchesDirectoryLocation(current),
              current.owner == geteuid(), current.mode & 0o077 == 0 else { throw ApplicationBackupError.changed }
        try verifyContents(workspace.url, directory: current, names: [])
        try endpoint.parent.verifyCurrentLocation()
        guard try endpoint.read() == current else { throw ApplicationBackupError.changed }
        guard unlinkat(endpoint.parent.fd, endpoint.name, AT_REMOVEDIR) == 0 else {
            throw ApplicationTrashMutation.posixError("Couldn’t retire the empty archive workspace")
        }
    }

    private func validateArtifact(directoryURL: URL, directoryIdentity: ApplicationDataIdentity,
                                  archiveName: String, archiveIdentity: ApplicationDataIdentity,
                                  manifestIdentity: ApplicationDataIdentity, manifest: ApplicationBackupManifest,
                                  digest: String) throws {
        guard ApplicationTrashMutation.validName(archiveName), archiveName != "manifest.json",
              ApplicationDataIdentity.read(at: directoryURL) == directoryIdentity,
              archiveIdentity.parent == directoryIdentity.file, archiveIdentity.links == 1,
              manifestIdentity.parent == directoryIdentity.file, manifestIdentity.links == 1 else {
            throw ApplicationBackupError.changed
        }
        try verifyContents(directoryURL, directory: directoryIdentity, names: [archiveName, "manifest.json"])
        let archive = try Endpoint(directoryURL.appending(component: archiveName))
        let manifestFile = try Endpoint(directoryURL.appending(component: "manifest.json"))
        try archive.parent.verifyDirectory(directoryIdentity)
        try manifestFile.parent.verifyDirectory(directoryIdentity)
        guard try archive.read() == archiveIdentity, try manifestFile.read() == manifestIdentity else {
            throw ApplicationBackupError.changed
        }
        let bytes = try readManifest(manifestFile, expecting: manifestIdentity)
        guard Self.digest(bytes) == digest,
              (try? JSONDecoder().decode(ApplicationBackupManifest.self, from: bytes)) == manifest,
              try archive.read() == archiveIdentity, try manifestFile.read() == manifestIdentity,
              ApplicationDataIdentity.read(at: directoryURL) == directoryIdentity else { throw ApplicationBackupError.changed }
    }

    /// The workspace and published archive directory contain only their
    /// expected entries. List names through a pinned directory stream.
    private func verifyContents(_ url: URL, directory: ApplicationDataIdentity, names: Set<String>) throws {
        let pin = try DirectoryPin(url)
        try pin.verifyDirectory(directory)
        let fd = dup(pin.fd)
        guard fd >= 0 else { throw ApplicationBackupError.changed }
        guard let stream = fdopendir(fd) else { close(fd); throw ApplicationBackupError.changed }
        defer { closedir(stream) }
        var found = Set<String>()
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw ApplicationBackupError.changed }
                break
            }
            let length = Int(entry.pointee.d_namlen)
            guard let name = withUnsafeBytes(of: &entry.pointee.d_name, {
                String(bytes: $0.prefix(length), encoding: .utf8)
            }) else { throw ApplicationBackupError.changed }
            if name == "." || name == ".." { continue }
            guard names.contains(name), found.insert(name).inserted else { throw ApplicationBackupError.changed }
        }
        guard found == names else { throw ApplicationBackupError.changed }
        try pin.verifyCurrentLocation()
    }

    private func readManifest(_ file: Endpoint, expecting expected: ApplicationDataIdentity) throws -> Data {
        guard expected.size >= 0, expected.size <= Self.maximumManifestBytes else { throw ApplicationBackupError.changed }
        let fd = openat(file.parent.fd, file.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ApplicationBackupError.changed }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0,
              ApplicationDataIdentity(metadata: metadata, parent: try file.parent.metadata()) == expected,
              let bytes = try handle.read(upToCount: Self.maximumManifestBytes + 1),
              bytes.count == expected.size, try file.read() == expected else { throw ApplicationBackupError.changed }
        return bytes
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func insideTrash(_ url: URL) -> Bool {
        url.pathComponents.contains { [".trash", ".trashes"].contains($0.lowercased()) }
    }

    private static func checkProtection(_ url: URL, _ protectedDirectories: [String]) throws {
        if ApplicationPathProtection.overlapsUserProtectedDirectory(url.path, protectedDirectories: protectedDirectories) {
            throw ApplicationBackupError.protected("This backup operation overlaps a user-designated protected directory.")
        }
    }

    private static func checkRestoreLocation(_ url: URL, _ protectedDirectories: [String]) throws {
        guard url.isFileURL, !insideTrash(url), url.pathExtension.lowercased() == "app",
              ApplicationPathProtection.kind(of: url.path) == .applicationBundle,
              ApplicationPathProtection.kind(of: url.deletingLastPathComponent().path) == nil else {
            throw ApplicationBackupError.protected("Choose an ordinary application installation path outside protected locations.")
        }
        if let reason = ApplicationPathProtection.repositoryReason(in: url.deletingLastPathComponent().path) {
            throw ApplicationBackupError.protected(reason)
        }
        try checkProtection(url, protectedDirectories)
    }
}
