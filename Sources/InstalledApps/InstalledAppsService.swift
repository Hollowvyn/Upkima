import AppKit
import Darwin
import FileSafety
import Foundation
import HomebrewUpdate

private struct DiscoveryRoot: Equatable, Sendable {
    let url: URL
    let location: ApplicationLocation
    var optional = false
    var approval: ApplicationDiscoveryRootApproval? = nil
}

private struct ApprovedDrop: Equatable, Sendable {
    let url: URL
    let identity: ApplicationFileIdentity
    let parentIdentity: ApplicationFileIdentity
}

/// A single local inventory can be used by different features without sharing
/// their filters, review selections, schedules or network requests.
package actor InstalledAppsService {
    package typealias RunningApplications = @Sendable () async -> [RunningApplicationFact]
    package typealias VerifyOwnership = @Sendable (URL, String, URL, String) -> Bool
    package typealias ComponentReceiptCheck = @Sendable ([URL]) async throws -> ComponentReceiptStatus
    package typealias DuplicateVolumeProbe = @Sendable (InstalledApplication) -> DuplicateVolumeEvidence

    private let roots: [DiscoveryRoot]
    private let prefixes: [URL]
    private let supportHome: URL
    private let runningApplications: RunningApplications
    private let owns: VerifyOwnership
    private let includeSystemComponentRoots: Bool
    private let componentReceiptCheck: ComponentReceiptCheck
    private let duplicateVolumeProbe: DuplicateVolumeProbe
    private let discoveryRootPolicy: ApplicationDiscoveryRootPolicy
    private var additionalRoots: [DiscoveryRoot] = []
    private var unapprovedDiscoveryHints: [URL] = []
    private var approvedDrops: [String: ApprovedDrop] = [:]
    private var generation = 0
    private var last: InstalledAppsSnapshot?
    private var pending: Pending?

    private struct Pending: Sendable {
        let id: UUID
        let generation: Int
        let task: Task<InstalledAppsSnapshot, any Error>
        var waiters: Set<UUID>
    }

    package init() {
        roots = [
            DiscoveryRoot(url: URL(fileURLWithPath: "/Applications"), location: .applicationRoot),
            DiscoveryRoot(url: URL.homeDirectory.appendingPathComponent("Applications"), location: .applicationRoot, optional: true),
            DiscoveryRoot(url: URL(fileURLWithPath: "/System/Applications"), location: .system)
        ]
        prefixes = [URL(fileURLWithPath: "/opt/homebrew"), URL(fileURLWithPath: "/usr/local")]
        supportHome = URL.homeDirectory
        runningApplications = Self.liveRunningApplications
        owns = CaskTarget.owns
        includeSystemComponentRoots = true
        componentReceiptCheck = ComponentPackageReceiptInspector.check
        duplicateVolumeProbe = DuplicateVolumeInspector.inspect
        discoveryRootPolicy = ApplicationDiscoveryRootPolicy(home: supportHome, standardRoots: roots.map(\.url),
                                                             fixtureScope: nil, live: true)
    }

    /// Explicit roots and process facts let tests and the isolated debug app
    /// exercise inventory without scanning the user's applications or Library.
    package init(roots: [URL], prefixes: [URL] = [], supportHome: URL = URL.homeDirectory,
                 runningApplications: @escaping RunningApplications = { [] },
                 owns: @escaping VerifyOwnership = CaskTarget.owns,
                 componentReceiptCheck: @escaping ComponentReceiptCheck = ComponentPackageReceiptInspector.check,
                 duplicateVolumeProbe: DuplicateVolumeProbe? = nil) {
        self.roots = roots.map { DiscoveryRoot(url: $0, location: .applicationRoot) }
        self.prefixes = prefixes
        self.supportHome = supportHome
        self.runningApplications = runningApplications
        self.owns = owns
        includeSystemComponentRoots = false
        self.componentReceiptCheck = componentReceiptCheck
        self.duplicateVolumeProbe = duplicateVolumeProbe ?? DuplicateVolumeInspector.inspect
        discoveryRootPolicy = ApplicationDiscoveryRootPolicy(home: supportHome, standardRoots: roots,
            fixtureScope: ApplicationDiscoveryRootPolicy.fixtureScope(home: supportHome, roots: roots), live: false)
    }

    package func componentDirectories() -> [InstalledComponentDirectory] {
        ComponentDirectories.allowed(home: supportHome, includeSystem: includeSystemComponentRoots)
    }

    /// Verify the configured user Library and exact approved component root.
    /// Shared/system roots can be inspected but never gain this mutation grant.
    package func authorizedComponentRoot(_ url: URL, format: InstalledComponentFormat,
                                         approvedRoots: [URL]) -> ApplicationDataIdentity? {
        let allowed = componentDirectories()
        guard let directory = ComponentDirectories.matching(url, in: allowed),
              directory.location == .userStandalone, directory.formats.contains(format),
              format.supportsStandaloneRemoval,
              approvedRoots.contains(where: { ComponentDirectories.matching($0, in: allowed)?.id == directory.id }),
              authorizedSupportLibrary(supportHome.appendingPathComponent("Library")) != nil else { return nil }
        return ComponentInventoryScanner.directoryIdentity(directory, home: canonicalMetadataURL(supportHome) ?? supportHome)
    }

    package func refreshComponents(approvedRoots: [URL]) async throws -> InstalledComponentsSnapshot {
        let apps = try await freshSnapshot()
        let scanner = ComponentInventoryScanner(apps: apps, home: canonicalMetadataURL(supportHome) ?? supportHome,
                                                allowed: componentDirectories())
        let task = Task.detached(priority: .utility) { try scanner.scan(approvedRoots: approvedRoots) }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Revalidate only the selected standalone entry, its approved directory,
    /// current app/host inventory and targeted package receipt evidence.
    /// No other component directory is enumerated at this boundary.
    package func revalidateComponent(_ reviewed: InstalledComponent, approvedRoots: [URL]) async throws -> InstalledComponent? {
        let allowed = componentDirectories()
        let home = canonicalMetadataURL(supportHome) ?? supportHome
        guard let descriptor = ComponentDirectories.matching(reviewed.root, in: allowed),
              let approved = authorizedComponentRoot(reviewed.root, format: reviewed.format, approvedRoots: approvedRoots),
              reviewed.rootIdentity?.matchesDirectoryLocation(approved) == true,
              reviewed.url.deletingLastPathComponent().path == descriptor.url.path else { return nil }
        let initial = try await freshSnapshot()
        let scanner = ComponentInventoryScanner(apps: initial, home: home, allowed: allowed)
        guard let first = scanner.inspect(reviewed.url, directory: descriptor, rootIdentity: approved),
              reviewed.matchesExactCopy(first.component) else { return nil }
        guard first.component.canReviewRemoval else { return first.component }
        let status: ComponentReceiptStatus
        do { status = try await componentReceiptCheck(first.receiptPaths) }
        catch is CancellationError { throw CancellationError() }
        catch { status = .unavailable }
        try Task.checkCancellation()

        // A package lookup or external updater can take time. Re-read the
        // shared inventory and exact component/root before exposing approval.
        let latest = try await freshSnapshot()
        guard let currentRoot = authorizedComponentRoot(reviewed.root, format: reviewed.format, approvedRoots: approvedRoots),
              approved.matchesDirectoryLocation(currentRoot) else { return nil }
        let fresh = ComponentInventoryScanner(apps: latest, home: home, allowed: allowed)
        guard let current = fresh.inspect(reviewed.url, directory: descriptor, rootIdentity: currentRoot),
              first.component.matchesExactCopy(current.component), first.receiptPaths == current.receiptPaths else { return nil }
        return current.component.checkingReceipt(status)
    }

    /// Before a reviewed component restoration, verify its critical metadata
    /// in Trash and check whether the original addresses have since acquired a
    /// managed installation claim. Restoration never overwrites a destination.
    package func componentRestoreOwnership(
        trashURL: URL, originalURL: URL, format: InstalledComponentFormat, approvedRoots: [URL],
        expectedMetadataFingerprint: String
    ) async throws -> ComponentReceiptStatus {
        let parent = originalURL.deletingLastPathComponent()
        guard format.supportsStandaloneRemoval, originalURL.pathExtension.lowercased() == format.fileExtension,
              canonicalMetadataURL(originalURL)?.path == originalURL.path,
              let approved = authorizedComponentRoot(parent, format: format, approvedRoots: approvedRoots),
              let trash = canonicalMetadataURL(trashURL), trash.pathExtension.lowercased() == format.fileExtension,
              trash.pathComponents.contains(where: { [".trash", ".trashes"].contains($0.lowercased()) }),
              let trashIdentity = ApplicationDataIdentity.read(at: trash), trashIdentity.isDirectory else { return .unavailable }
        let metadata = ComponentBundleFacts(url: trash, format: format)
        guard metadata.complete, metadata.fingerprint == expectedMetadataFingerprint else { return .unavailable }

        var addresses = [URL]()
        for path in metadata.receiptPaths {
            if path.path == trash.path {
                addresses.append(originalURL)
            } else {
                guard path.path.hasPrefix(trash.path + "/") else { return .unavailable }
                addresses.append(originalURL.appendingPathComponent(String(path.path.dropFirst(trash.path.count + 1))))
            }
        }
        let allowed = componentDirectories()
        let home = canonicalMetadataURL(supportHome) ?? supportHome
        let first = try await freshSnapshot()
        guard !first.incomplete, first.componentClaimsComplete else { return .unavailable }
        let before = ComponentInventoryScanner(apps: first, home: home, allowed: allowed)
        if before.hasManagedClaim(originalURL) { return .claimed }
        let status: ComponentReceiptStatus
        do { status = try await componentReceiptCheck(addresses) }
        catch is CancellationError { throw CancellationError() }
        catch { return .unavailable }
        try Task.checkCancellation()
        guard status == .unclaimed else { return status }

        let latest = try await freshSnapshot()
        guard !latest.incomplete, latest.componentClaimsComplete,
              let current = authorizedComponentRoot(parent, format: format, approvedRoots: approvedRoots),
              approved.matchesDirectoryLocation(current),
              ApplicationDataIdentity.read(at: trash) == trashIdentity,
              ComponentBundleFacts(url: trash, format: format).fingerprint == expectedMetadataFingerprint else { return .unavailable }
        let after = ComponentInventoryScanner(apps: latest, home: home, allowed: allowed)
        return after.hasManagedClaim(originalURL) ? .claimed : .unclaimed
    }

    /// An app inventory establishes usage in its configured home only. An
    /// unrelated or backup home's Library cannot inherit that evidence from
    /// a directory picker, even when both contain the same bundle-ID paths.
    package func authorizedSupportLibrary(_ selected: URL) -> URL? {
        let expected = supportHome.appendingPathComponent("Library", isDirectory: true)
        guard selected.isFileURL,
              ApplicationPathProtection.userProtectionReason(for: selected.path, userProtectedDirectories: [expected.path]) != nil,
              ApplicationPathProtection.userProtectionReason(for: expected.path, userProtectedDirectories: [selected.path]) != nil,
              let configured = ApplicationDataIdentity.read(at: expected),
              let chosen = ApplicationDataIdentity.read(at: selected),
              configured.matchesDirectoryLocation(chosen) else { return nil }
        return expected
    }

    package func cachedSnapshot() -> InstalledAppsSnapshot? { last }

    /// SmartDelete watches conventional application directories only. A
    /// duplicate discovery grant or exact app drop grants no continuous watch.
    package func observationRoots() -> [URL] {
        var seen = Set<String>()
        return roots.compactMap { root in
            guard root.location != .system, let url = canonicalMetadataURL(root.url),
                  let identity = ApplicationDataIdentity.read(at: url), identity.isDirectory,
                  seen.insert(url.path).inserted else { return nil }
            return url
        }
    }

    /// Process facts can change independently of the disk inventory. Obtain
    /// fresh running evidence again just before a reviewed operation commits.
    package func currentRunningApplications() async -> [RunningApplicationFact] {
        await runningApplications()
    }

    /// Capture a new explicit directory grant. Persist and apply this grant
    /// separately so a failed preference write cannot silently expand discovery.
    package func approveDiscoveryRoot(_ url: URL) throws -> ApplicationDiscoveryRootApproval {
        try discoveryRootPolicy.approve(url)
    }

    /// URL-only hints from older settings are incomplete evidence until the
    /// user approves or removes them. Do not open or enumerate these hints.
    package func applyDiscoveryApprovals(_ approvals: [ApplicationDiscoveryRootApproval], unapprovedHints: [URL] = []) {
        let byPath = Dictionary(grouping: approvals, by: \.id)
        var rejected = Set(unapprovedHints)
        var accepted: [DiscoveryRoot] = []
        for (path, entries) in byPath {
            guard let approval = entries.first else { continue }
            rejected = Set(rejected.filter { $0.path != path })
            guard approval.identity.isDirectory, discoveryRootPolicy.allows(approval.url),
                  entries.allSatisfy({ $0.identity.matchesDirectoryLocation(approval.identity) }) else {
                rejected.insert(approval.url)
                continue
            }
            accepted.append(DiscoveryRoot(url: approval.url, location: .additional, approval: approval))
        }
        accepted.sort { $0.url.path < $1.url.path }
        let hints = rejected.sorted { $0.path < $1.path }
        // Calls that reapply unchanged durable preferences do not invalidate
        // shared scan flights or force unnecessary local inventory work.
        guard accepted != additionalRoots || hints != unapprovedDiscoveryHints else { return }
        additionalRoots = accepted
        unapprovedDiscoveryHints = hints
        invalidateSnapshot()
    }

    /// Compatibility for callers providing new explicit directory selections.
    /// Persisted legacy URLs instead use the unapprovedHints parameter above.
    package func setAdditionalRoots(_ urls: [URL]) {
        var approvals: [ApplicationDiscoveryRootApproval] = []
        var rejected: [URL] = []
        for url in urls {
            if let approval = try? approveDiscoveryRoot(url) { approvals.append(approval) }
            else { rejected.append(url) }
        }
        applyDiscoveryApprovals(approvals, unapprovedHints: rejected)
    }

    /// Lazy size estimation has only the selected copy's current discovery
    /// authority. A revoked, replaced or redirected ancestor invalidates it.
    package func mayEstimateBundleSize(_ app: InstalledApplication) -> Bool {
        guard let identity = ApplicationDataIdentity.read(at: app.url), identity.file == app.identity,
              identity.isDirectory, canonicalMetadataURL(app.url)?.path == app.url.path else { return false }
        switch app.location {
        case .runningOutsideRoots: return false
        case .approvedDrop:
            guard let drop = approvedDrops[app.url.path] else { return false }
            return drop.identity == identity.file && drop.parentIdentity == identity.parent
        case .applicationRoot, .system, .additional:
            return (roots + additionalRoots).contains { root in
                guard root.location == app.location, let canonical = canonicalMetadataURL(root.url),
                      app.url.path.hasPrefix(canonical.path + "/"),
                      let stamp = ApplicationDataIdentity.read(at: canonical), stamp.isDirectory else { return false }
                return root.approval.map { $0.identity.matchesDirectoryLocation(stamp) } ?? true
            }
        }
    }

    /// Restoration is a new explicit effect at the original vacant address.
    /// A saved archive grants no discovery access or authority to create a
    /// different parent, follow a redirect, or overwrite an installed bundle.
    package func authorizedArchiveRestoreParent(originalURL: URL, location: ApplicationLocation,
                                                originalParent: ApplicationFileIdentity,
                                                expectedRestoredIdentity: ApplicationFileIdentity? = nil) -> ApplicationDataIdentity? {
        guard originalURL.pathExtension.lowercased() == "app", originalURL.isFileURL,
              canonicalMetadataURL(originalURL)?.path == originalURL.path else { return nil }
        switch ApplicationDataIdentity.probe(originalURL) {
        case .missing: guard expectedRestoredIdentity == nil else { return nil }
        case .found(let current): guard current.isDirectory, current.file == expectedRestoredIdentity else { return nil }
        case .unsafe: return nil
        }
        let parent = originalURL.deletingLastPathComponent()
        let kind = ApplicationPathProtection.kind(of: parent.path)
        guard kind == nil || (location == .additional && kind == .applicationBackup),
              !parent.pathComponents.contains(where: { component in
                  let protected = ApplicationPathProtection.kind(of: component)
                  return protected == .applicationBundle || protected == .applicationComponent
              }) else { return nil }
        guard let stamp = ApplicationDataIdentity.read(at: parent), stamp.isDirectory, stamp.file == originalParent,
              access(parent.path, W_OK | X_OK) == 0 else { return nil }
        if location == .approvedDrop {
            guard stamp.owner == geteuid(), let drop = approvedDrops[originalURL.path],
                  drop.parentIdentity == stamp.file,
                  ApplicationPathProtection.kind(of: parent.path) == nil,
                  ApplicationPathProtection.repositoryReason(in: parent.path) == nil else { return nil }
            return stamp
        }
        guard location == .applicationRoot || location == .additional else { return nil }
        if location == .additional && stamp.owner != geteuid() { return nil }
        guard ApplicationPathProtection.repositoryReason(in: parent.path) == nil,
              (roots + additionalRoots).contains(where: { root in
                  guard root.location == location, let canonical = canonicalMetadataURL(root.url),
                        originalURL.path.hasPrefix(canonical.path + "/"),
                        let current = ApplicationDataIdentity.read(at: canonical), current.isDirectory else { return false }
                  return root.approval.map { $0.identity.matchesDirectoryLocation(current) } ?? true
              }) else { return nil }
        return stamp
    }

    /// Targeted live ownership evidence for an original installation address.
    /// An absent app can still have a package receipt or a Caskroom claim.
    package func archiveRestoreOwnership(originalURL: URL, executableName: String, bundleID: String? = nil) async throws -> ComponentReceiptStatus {
        guard originalURL.pathExtension.lowercased() == "app", ApplicationBundleMetadata.safeComponent(executableName),
              canonicalMetadataURL(originalURL)?.path == originalURL.path,
              let parent = ApplicationDataIdentity.read(at: originalURL.deletingLastPathComponent()), parent.isDirectory else { return .unavailable }
        let original: ApplicationDataIdentity?
        switch ApplicationDataIdentity.probe(originalURL) {
        case .found(let current): guard current.isDirectory else { return .unavailable }; original = current
        case .missing: original = nil
        case .unsafe: return .unavailable
        }
        let first = try await freshSnapshot()
        guard !first.incomplete else { return .unavailable }
        if archiveHasManagedClaim(originalURL, bundleID: bundleID, in: first) { return .claimed }
        let addresses = [originalURL, originalURL.appendingPathComponent("Contents/Info.plist"),
                         originalURL.appendingPathComponent("Contents/MacOS/" + executableName)]
        let status: ComponentReceiptStatus
        do { status = try await componentReceiptCheck(addresses) }
        catch is CancellationError { throw CancellationError() }
        catch { return .unavailable }
        try Task.checkCancellation()
        guard status == .unclaimed else { return status }
        let latest = try await freshSnapshot()
        guard !latest.incomplete, let freshParent = ApplicationDataIdentity.read(at: originalURL.deletingLastPathComponent()),
              parent.matchesDirectoryLocation(freshParent) else { return .unavailable }
        switch ApplicationDataIdentity.probe(originalURL) {
        case .found(let current): guard current == original else { return .unavailable }
        case .missing: guard original == nil else { return .unavailable }
        case .unsafe: return .unavailable
        }
        return archiveHasManagedClaim(originalURL, bundleID: bundleID, in: latest) ? .claimed : .unclaimed
    }

    private func archiveHasManagedClaim(_ url: URL, bundleID: String?, in snapshot: InstalledAppsSnapshot) -> Bool {
        if !(snapshot.caskLinks[url.lastPathComponent] ?? []).isEmpty ||
            snapshot.caskLinks.values.contains(where: { $0.contains(where: { $0.path == url.path }) }) { return true }
        if let copy = snapshot.applications.first(where: { $0.url.path == url.path }) {
            if let bundleID, copy.bundleID != bundleID { return true }
            return copy.fromStore || copy.hasUpdater || !copy.homebrewLinks.isEmpty || copy.source == .conflicting ||
                copy.source == .homebrew || copy.source == .appStore || copy.source == .vendorUpdater
        }
        return false
    }

    package func duplicateGroups() async throws -> DuplicateReviewSnapshot {
        let snapshot = try await freshSnapshot()
        let scanGeneration = generation
        let review = DuplicateApplicationReview(snapshot: snapshot, volumeEvidence: duplicateVolumeProbe)
        let task = Task.detached(priority: .utility) { review.groups() }
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        guard generation == scanGeneration else { throw CancellationError() }
        return result
    }

    package func reviewDuplicateRemoval(groupID: String, targetID: String, retainedID: String) async throws -> DuplicateRemovalProof? {
        let snapshot = try await freshSnapshot()
        return duplicateProof(groupID: groupID, targetID: targetID, retainedID: retainedID, in: snapshot)
    }

    package func revalidateDuplicate(_ proof: DuplicateRemovalProof) async throws -> DuplicateRemovalProof? {
        let snapshot = try await freshSnapshot()
        return revalidateDuplicate(proof, in: snapshot)
    }

    /// Renew a reviewed pair using the same fresh shared snapshot the cleanup
    /// service already obtains. A changed approval, copy or retained choice
    /// requires another complete review before any effect.
    package func revalidateDuplicate(_ proof: DuplicateRemovalProof, in snapshot: InstalledAppsSnapshot) -> DuplicateRemovalProof? {
        guard let current = duplicateProof(groupID: proof.groupID, targetID: proof.target.id,
                                           retainedID: proof.retained.id, in: snapshot),
              proof.matchesReviewedProof(current) else { return nil }
        return current
    }

    private func duplicateProof(groupID: String, targetID: String, retainedID: String,
                                in snapshot: InstalledAppsSnapshot) -> DuplicateRemovalProof? {
        guard !snapshot.incomplete, last?.discoveredAt == snapshot.discoveredAt,
              Date().timeIntervalSince(snapshot.discoveredAt) <= 60,
              let proof = DuplicateApplicationReview(snapshot: snapshot, volumeEvidence: duplicateVolumeProbe)
                  .proof(groupID: groupID, targetID: targetID, retainedID: retainedID),
              mayEstimateBundleSize(proof.target), mayEstimateBundleSize(proof.retained),
              let target = ApplicationBundleMetadata(at: proof.target.url),
              let retained = ApplicationBundleMetadata(at: proof.retained.url),
              target.identity == proof.target.identity, target.bundleID == proof.target.bundleID,
              target.version == proof.target.version, target.build == proof.target.build,
              target.executableURL == proof.target.executableURL, target.metadataComplete,
              retained.identity == proof.retained.identity, retained.bundleID == proof.retained.bundleID,
              retained.version == proof.retained.version, retained.build == proof.retained.build,
              retained.executableURL == proof.retained.executableURL, retained.metadataComplete,
              ApplicationDataIdentity.read(at: target.url) == proof.targetStamp,
              ApplicationDataIdentity.read(at: retained.url) == proof.retainedStamp,
              target.executableURL.flatMap(ApplicationDataIdentity.read(at:)) == proof.targetExecutableStamp,
              retained.executableURL.flatMap(ApplicationDataIdentity.read(at:)) == proof.retainedExecutableStamp,
              ApplicationDataIdentity.read(at: target.url.appendingPathComponent("Contents/Info.plist")) == proof.targetInfoStamp,
              ApplicationDataIdentity.read(at: retained.url.appendingPathComponent("Contents/Info.plist")) == proof.retainedInfoStamp else { return nil }
        return proof
    }

    /// A drop authorizes inventory of the selected app only. Do not enroll its
    /// parent or inherit approval when a different bundle appears at that path.
    package func approveDroppedApplications(_ urls: [URL]) -> DroppedApplicationApproval {
        var accepted = [URL]()
        var rejected = [URL]()
        var seen = Set<String>()
        var changed = false
        for candidate in urls {
            guard let app = ApplicationBundleMetadata(at: candidate), app.metadataComplete,
                  !app.url.deletingLastPathComponent().pathComponents.contains(where: {
                      $0.lowercased().hasSuffix(".app")
                  }),
                  let parent = canonicalMetadataURL(app.url.deletingLastPathComponent()),
                  let parentIdentity = ApplicationFileIdentity.read(at: parent) else {
                rejected.append(candidate)
                continue
            }
            guard seen.insert(app.url.path).inserted else { continue }
            accepted.append(app.url)
            let drop = ApprovedDrop(url: app.url, identity: app.identity, parentIdentity: parentIdentity)
            if approvedDrops[app.url.path] != drop {
                approvedDrops[app.url.path] = drop
                changed = true
            }
        }
        if changed { invalidateSnapshot() }
        return DroppedApplicationApproval(accepted: accepted, rejected: rejected)
    }

    private func invalidateSnapshot() {
        generation += 1
        last = nil
        pending?.task.cancel()
        pending = nil
    }

    /// Concurrent callers share a single scan. A sequential refresh reads
    /// fresh metadata, and a caller's cancellation cannot cancel its peers.
    package func refresh() async throws -> InstalledAppsSnapshot {
        try Task.checkCancellation()
        let waiter = UUID()
        let flight: Pending
        if var pending {
            pending.waiters.insert(waiter)
            self.pending = pending
            flight = pending
        } else {
            let scanner = InventoryScanner(roots: roots + additionalRoots,
                                           unapprovedHints: unapprovedDiscoveryHints,
                                           approvedDrops: approvedDrops.values.sorted { $0.url.path < $1.url.path },
                                           prefixes: prefixes, supportHome: supportHome, owns: owns)
            let readRunning = runningApplications
            // Enumeration is synchronous, potentially slow filesystem I/O.
            // Keep it outside the caller and service actors. The service owns
            // this shared task until the generation changes or it finishes.
            let task = Task.detached(priority: .utility) {
                let running = await readRunning()
                return try scanner.scan(running: running)
            }
            flight = Pending(id: UUID(), generation: generation, task: task, waiters: [waiter])
            pending = flight
        }
        return try await withTaskCancellationHandler {
            do {
                let snapshot = try await flight.task.value
                guard generation == flight.generation else { throw CancellationError() }
                if pending?.id == flight.id {
                    last = snapshot
                    pending = nil
                }
                try Task.checkCancellation()
                return snapshot
            } catch {
                if pending?.id == flight.id { pending = nil }
                throw error
            }
        } onCancel: {
            Task { await self.cancelWaiter(waiter, flight: flight.id) }
        }
    }

    private func cancelWaiter(_ waiter: UUID, flight: UUID) {
        guard var pending, pending.id == flight else { return }
        pending.waiters.remove(waiter)
        if pending.waiters.isEmpty {
            pending.task.cancel()
            self.pending = nil
        } else {
            self.pending = pending
        }
    }

    /// Start after any flight that was already pending. Mutating workflows
    /// must use fresh evidence, then separately re-open the candidate path at
    /// the actual mutation boundary.
    package func freshSnapshot() async throws -> InstalledAppsSnapshot {
        if let pending {
            let result = try? await pending.task.value
            if self.pending?.id == pending.id {
                self.pending = nil
                if generation == pending.generation, let result { last = result }
            }
        }
        try Task.checkCancellation()
        return try await refresh()
    }

    package func revalidate(_ reviewed: InstalledApplication) async throws -> InstalledApplication? {
        let snapshot = try await freshSnapshot()
        guard !snapshot.incomplete,
              let copy = snapshot.applications.first(where: { $0.url.path == reviewed.url.path }),
              reviewed.matchesReviewedCopy(copy),
              let current = ApplicationBundleMetadata(at: reviewed.url),
              current.identity == copy.identity, current.bundleID == copy.bundleID,
              current.version == copy.version, current.build == copy.build else { return nil }
        return copy
    }

    private static func liveRunningApplications() async -> [RunningApplicationFact] {
        await MainActor.run {
            NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.map {
                RunningApplicationFact(processID: $0.processIdentifier, bundleID: $0.bundleIdentifier,
                                       url: $0.bundleURL?.resolvingSymlinksInPath(),
                                       executableURL: $0.executableURL?.resolvingSymlinksInPath())
            }
        }
    }
}

private struct InventoryScanner: Sendable {
    let roots: [DiscoveryRoot]
    let unapprovedHints: [URL]
    let approvedDrops: [ApprovedDrop]
    let prefixes: [URL]
    let supportHome: URL
    let owns: InstalledAppsService.VerifyOwnership

    func scan(running: [RunningApplicationFact]) throws -> InstalledAppsSnapshot {
        let started = Date()
        let links = try CaskLinks(prefixes: prefixes)
        let byPath = Dictionary(grouping: links.values.values.flatMap { $0 }, by: \.path)
        var seen = Set<String>()
        var aliases = [URL]()
        var unreadable = Set(unapprovedHints)
        var applications = [InstalledApplication]()

        for root in roots {
            try Task.checkCancellation()
            if let approval = root.approval {
                var scanner = ApprovedApplicationDirectoryScan(approval: approval)
                let copies = try scanner.copies()
                if !scanner.complete { unreadable.insert(root.url) }
                for copy in copies {
                    try Task.checkCancellation()
                    guard scanner.isCurrent else { unreadable.insert(root.url); break }
                    guard let url = canonicalMetadataURL(copy.url),
                          let identity = ApplicationDataIdentity.read(at: url), identity.isDirectory,
                          identity.file == copy.identity, identity.parent == copy.parent else {
                        unreadable.insert(root.url)
                        continue
                    }
                    guard seen.insert(url.path).inserted else { continue }
                    guard let app = try application(at: url, location: .additional, started: started,
                                                    running: running, links: links.values, byPath: byPath,
                                                    caskDiscoveryComplete: !links.incomplete),
                          app.identity == copy.identity, scanner.isCurrent,
                          ApplicationDataIdentity.read(at: url)?.parent == copy.parent else {
                        unreadable.insert(root.url)
                        continue
                    }
                    if !app.metadataComplete { unreadable.insert(root.url) }
                    applications.append(app)
                }
                if !scanner.isCurrent { unreadable.insert(root.url) }
                continue
            }
            var status = stat()
            if lstat(root.url.path, &status) != 0 {
                if !(root.optional && errno == ENOENT) { unreadable.insert(root.url) }
                continue
            }
            guard status.st_mode & S_IFMT == S_IFDIR,
                  let canonicalRoot = canonicalMetadataURL(root.url),
                  let entries = FileManager.default.enumerator(
                    at: canonicalRoot, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: .skipsPackageDescendants,
                    errorHandler: { _, _ in unreadable.insert(root.url); return true }
                  ) else {
                unreadable.insert(root.url)
                continue
            }
            for case let url as URL in entries {
                try Task.checkCancellation()
                guard url.pathExtension.lowercased() == "app" else { continue }
                entries.skipDescendants()
                guard let properties = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
                    unreadable.insert(root.url)
                    continue
                }
                if properties.isSymbolicLink == true {
                    let target = url.resolvingSymlinksInPath()
                    if isSystemApplicationAlias(url, target: target) {
                        guard seen.insert(target.path).inserted else { continue }
                        guard let app = try application(at: target, location: .system, started: started,
                                                        running: running, links: links.values, byPath: byPath,
                                                        caskDiscoveryComplete: !links.incomplete),
                              isSystemApplicationAlias(url, target: target) else {
                            unreadable.insert(target)
                            continue
                        }
                        if !app.metadataComplete { unreadable.insert(target) }
                        applications.append(app)
                    } else {
                        aliases.append(target)
                    }
                    continue
                }
                guard properties.isDirectory == true else { continue }
                guard let url = canonicalMetadataURL(url),
                      url.path.hasPrefix(canonicalRoot.path + "/") else {
                    unreadable.insert(root.url)
                    continue
                }
                guard seen.insert(url.path).inserted else { continue }
                guard let app = try application(at: url, location: root.location, started: started,
                                                running: running, links: links.values, byPath: byPath,
                                                caskDiscoveryComplete: !links.incomplete) else {
                    unreadable.insert(root.url)
                    continue
                }
                if !app.metadataComplete { unreadable.insert(root.url) }
                applications.append(app)
            }
            // Replaced/relocated roots invalidate the inventory's completeness.
            guard ApplicationFileIdentity.read(at: root.url) == ApplicationFileIdentity(metadata: status) else {
                unreadable.insert(root.url)
                continue
            }
        }

        for drop in approvedDrops {
            try Task.checkCancellation()
            // A copy already found through an authorized app root keeps that
            // root's location and ordinary inventory identity.
            if applications.contains(where: { $0.url.path == drop.url.path }) { continue }
            let parent = drop.url.deletingLastPathComponent()
            guard canonicalMetadataURL(parent)?.path == parent.path,
                  ApplicationFileIdentity.read(at: parent) == drop.parentIdentity else {
                unreadable.insert(drop.url)
                continue
            }
            var status = stat()
            if lstat(drop.url.path, &status) != 0 {
                // Explicitly removed app under the same directory is absent.
                // An inaccessible or redirected path is incomplete evidence.
                if errno != ENOENT { unreadable.insert(drop.url) }
                continue
            }
            guard status.st_mode & S_IFMT == S_IFDIR,
                  ApplicationFileIdentity(metadata: status) == drop.identity,
                  let app = try application(at: drop.url, location: .approvedDrop, started: started,
                                            running: running, links: links.values, byPath: byPath,
                                            caskDiscoveryComplete: !links.incomplete),
                  app.identity == drop.identity,
                  ApplicationFileIdentity.read(at: parent) == drop.parentIdentity else {
                unreadable.insert(drop.url)
                continue
            }
            if !app.metadataComplete { unreadable.insert(drop.url) }
            seen.insert(drop.url.path)
            applications.append(app)
        }

        // A running copy can be outside conventional app roots, including on
        // external drives or in backups. Inspect that exact bundle, not its
        // parent directory or unrelated personal locations.
        for fact in running {
            try Task.checkCancellation()
            guard let url = fact.url, url.pathExtension.lowercased() == "app",
                  !applications.contains(where: { url.path == $0.url.path || url.path.hasPrefix($0.url.path + "/") }),
                  seen.insert(url.path).inserted else { continue }
            guard let app = try application(at: url, location: .runningOutsideRoots, started: started,
                                            running: running, links: links.values, byPath: byPath,
                                                caskDiscoveryComplete: !links.incomplete) else {
                unreadable.insert(url)
                continue
            }
            if !app.metadataComplete { unreadable.insert(url) }
            applications.append(app)
        }

        // Do not treat a symlink as another copy, but an unresolved alias
        // might refer to a relevant installation beyond the approved roots.
        for alias in aliases where !applications.contains(where: { $0.url.path == alias.path }) {
            unreadable.insert(alias)
        }
        try Task.checkCancellation()
        return InstalledAppsSnapshot(
            applications: applications.sorted { $0.url.path < $1.url.path },
            runningApplications: running, incomplete: !unreadable.isEmpty || links.incomplete,
            discoveredAt: started, unreadableRoots: unreadable.sorted { $0.path < $1.path },
            caskLinks: links.values, componentClaims: links.componentValues,
            componentClaimsComplete: links.componentClaimsComplete
        )
    }

    /// macOS exposes some system apps through root-owned links in Applications.
    /// Inspect only their exact protected system bundles, never arbitrary aliases.
    private func isSystemApplicationAlias(_ alias: URL, target: URL) -> Bool {
        let systemDirectories = [
            "/System/Applications",
            "/System/Applications/Utilities",
            "/System/Library/CoreServices/Applications",
            "/System/Cryptexes/App/System/Applications",
            "/System/Volumes/Preboot/Cryptexes/App/System/Applications"
        ]
        guard alias.path.hasPrefix("/Applications/") || alias.path.hasPrefix("/System/Applications/"),
              target.pathExtension.lowercased() == "app",
              systemDirectories.contains(target.deletingLastPathComponent().path),
              alias.resolvingSymlinksInPath().path == target.path,
              canonicalMetadataURL(target) != nil else { return false }
        var link = stat()
        var bundle = stat()
        return lstat(alias.path, &link) == 0 && link.st_mode & S_IFMT == S_IFLNK && link.st_uid == 0 &&
            lstat(target.path, &bundle) == 0 && bundle.st_mode & S_IFMT == S_IFDIR && bundle.st_uid == 0
    }

    private func application(
        at url: URL, location: ApplicationLocation, started: Date, running: [RunningApplicationFact],
        links: [String: [CaskLink]], byPath: [String: [CaskLink]], caskDiscoveryComplete: Bool
    ) throws -> InstalledApplication? {
        guard let metadata = ApplicationBundleMetadata(at: url) else { return nil }
        var claims = links[url.lastPathComponent] ?? []
        for link in byPath[url.path] ?? [] where !claims.contains(link) { claims.append(link) }
        // Actual installation claims must identify this exact, canonical bundle
        // through an installed-version symlink and matching receipt. The existing
        // adapter also confirms supported Homebrew layout and permissions.
        claims = claims.map { link in
            let verified = link.path == url.path && link.hasReceipt && link.isSymbolicLink &&
                owns(link.brew, link.token, url, link.installed)
            return link.checking(verified)
        }
        claims.sort { ($0.brew.path, $0.token, $0.installed, $0.path) < ($1.brew.path, $1.token, $1.installed, $1.path) }
        let userControlled = isUserControlled(metadata, location: location)
        let source: InstallationSource
        if !claims.isEmpty {
            source = claims.count == 1 && claims[0].verified && !metadata.fromStore ? .homebrew : .conflicting
        } else if metadata.fromStore {
            source = .appStore
        } else if metadata.hasUpdater {
            source = .vendorUpdater
        } else if userControlled, caskDiscoveryComplete, metadata.claimedHelperIDs.isEmpty {
            // The bundle appears to be under the user's direct control, but
            // this evidence is never a permission to uninstall without review.
            source = .manual
        } else {
            source = .unknown
        }
        let signed = ApplicationSigningEvidence(at: url)
        var helpers = try metadata.helperBundleIDs()
        let live = running.filter { fact in
            fact.url?.path == url.path || fact.url?.path.hasPrefix(url.path + "/") == true ||
                fact.executableURL?.path.hasPrefix(url.path + "/") == true
        }
        for fact in live where fact.url?.path != url.path {
            if let identifier = fact.bundleID { helpers.insert(identifier) }
        }
        guard ApplicationFileIdentity.read(at: url) == metadata.identity else { return nil }
        return InstalledApplication(
            url: url, bundleID: metadata.bundleID, name: metadata.name, version: metadata.version, build: metadata.build,
            identity: metadata.identity, executableURL: metadata.executableURL, fromStore: metadata.fromStore,
            hasUpdater: metadata.hasUpdater, signingTeam: signed.team, signingIdentifier: signed.identifier,
            helperBundleIDs: helpers, appGroups: signed.appGroups, knownSupportLocations: metadata.knownSupport(in: supportHome, appGroups: signed.appGroups),
            homebrewLinks: claims, source: source, isUserControlledCopy: userControlled, running: !live.isEmpty,
            discoveredAt: started, location: location, metadataComplete: metadata.metadataComplete
        )
    }

    private func isUserControlled(_ app: ApplicationBundleMetadata, location: ApplicationLocation) -> Bool {
        guard app.metadataComplete, app.hasExecutable else { return false }
        if location == .approvedDrop {
            let parent = app.url.deletingLastPathComponent()
            let ordinary = ["Applications", "Desktop", "Downloads"].compactMap {
                canonicalMetadataURL(supportHome.appendingPathComponent($0))?.path
            }
            // Exact, user-controlled standalone drops in ordinary locations
            // are reviewable. Arbitrary personal, backup, repository and
            // external locations do not gain mutation permission from a drop.
            guard ordinary.contains(parent.path), ApplicationPathProtection.kind(of: parent.path) == nil,
                  ApplicationPathProtection.repositoryReason(in: parent.path) == nil else { return false }
        } else {
            guard location == .applicationRoot else { return false }
        }
        var status = stat()
        let files = FileManager.default
        return lstat(app.url.path, &status) == 0 && status.st_mode & S_IFMT == S_IFDIR &&
            ApplicationFileIdentity(metadata: status) == app.identity && status.st_uid == geteuid() &&
            files.isWritableFile(atPath: app.url.path) && files.isWritableFile(atPath: app.url.deletingLastPathComponent().path)
    }
}
