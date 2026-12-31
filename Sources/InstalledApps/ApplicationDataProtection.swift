import Darwin
import FileSafety
import Foundation

/// A removal signal must be stronger than an absent row in the inventory.
package enum ApplicationRemovalEvidence: Equatable, Sendable {
    case movedToTrash(URL)
    /// A stable, exact-copy external Trash observation. The Cleaner service
    /// also verifies the currently approved Trash root and SmartDelete setting.
    case smartDelete(SmartDeleteProposal)
    /// Only the verified installer/removal operation may produce this evidence.
    case verifiedManagedRemoval
}

package enum ApplicationDataIntent: Equatable, Sendable {
    case uninstall
    case duplicate
    case leftovers(ApplicationRemovalEvidence)
}

package enum ApplicationDataAvailability: String, Codable, Sendable {
    case trash
    case managedRemoval
    case reviewOnly
    case protected
}

package struct ApplicationDataCandidate: Identifiable, Codable, Equatable, Sendable {
    package var id: String { url.path }
    package let url: URL
    package let category: ApplicationDataCategory
    package let size: Int64?
    package let evidence: Set<ApplicationDataEvidence>
    package let relatedCopyPaths: [URL]
    package let availability: ApplicationDataAvailability
    package let protectionReason: String?
    package let recommendedSelection: Bool
    package let reversible: Bool
    package let warning: String?
    package let identity: ApplicationDataIdentity?
    package let directoryFingerprint: String?

    package var canSelect: Bool { availability == .trash }
}

package struct ApplicationDataReview: Sendable {
    package let target: InstalledApplication
    package let intent: ApplicationDataIntent
    package let duplicateProof: DuplicateRemovalProof?
    package let duplicateDiscoveryApprovals: [ApplicationDiscoveryRootApproval]?
    package let authorizedLibrary: URL?
    package let authorizedLibraryIdentity: ApplicationDataIdentity?
    package let discoveredAt: Date
    package let userProtectedDirectories: [String]
    package let complete: Bool
    package let relatedCopies: [InstalledApplication]
    package let candidates: [ApplicationDataCandidate]
    package let warnings: [String]

    package var recommendedSelection: Set<String> {
        Set(candidates.filter(\.recommendedSelection).map(\.id))
    }
}

package enum ApplicationDataProtectionError: LocalizedError, Equatable {
    case reviewChanged
    case protected(String)

    package var errorDescription: String? {
        switch self {
        case .reviewChanged: "The application or selected data changed. Review the operation again."
        case .protected(let reason): reason
        }
    }
}

/// Application-data cleanup is opt-in. Exact path, filesystem identity,
/// evidence of ownership and current absence of conflicting usage are separate
/// conditions; none can substitute for the others.
package enum ApplicationDataProtection {
    private static let freshness: TimeInterval = 60

    package static func review(
        _ target: InstalledApplication, in snapshot: InstalledAppsSnapshot,
        authorizedLibrary: URL? = nil, intent: ApplicationDataIntent = .uninstall,
        duplicateProof: DuplicateRemovalProof? = nil, duplicateDiscoveryApprovals: [ApplicationDiscoveryRootApproval]? = nil,
        activeApplicationPaths: Set<URL> = [], activeBundleIDs: Set<String> = [],
        openPaths: Set<URL> = [], userProtectedDirectories: [String] = [],
        personalProtectionReason: String? = nil, now: Date = Date()
    ) throws -> ApplicationDataReview {
        let context = Context(target: target, snapshot: snapshot, intent: intent,
                              activePaths: activeApplicationPaths, activeIDs: activeBundleIDs,
                              openPaths: openPaths, userProtectedDirectories: userProtectedDirectories,
                              personalProtectionReason: personalProtectionReason, now: now)
        var warnings = context.blockedReason.map { [$0] } ?? []
        var candidates: [ApplicationDataCandidate] = []
        switch intent {
        case .uninstall, .duplicate: candidates.append(bundle(context))
        case .leftovers: break
        }
        var libraryIdentity: ApplicationDataIdentity?
        if let library = authorizedLibrary {
            switch ApplicationDataIdentity.probe(library) {
            case .found(let stamp) where stamp.isDirectory && library.lastPathComponent.lowercased() == "library":
                libraryIdentity = stamp
                var inaccessible = false
                for claim in ApplicationDataDiscovery.claims(for: target, library: library) {
                    try Task.checkCancellation()
                    if let candidate = try data(claim, context: context) {
                        if candidate.identity == nil { inaccessible = true }
                        candidates.append(candidate)
                    }
                }
                if inaccessible {
                    warnings.append("Some related paths could not be inspected. Review their access and location.")
                }
            default:
                warnings.append("The authorized Library could not be inspected without following a redirected path.")
            }
        }
        if case .uninstall = intent,
           let bundle = candidates.first(where: { $0.category == .applicationBundle }),
           bundle.availability != .trash, bundle.availability != .managedRemoval {
            candidates = candidates.map { candidate in
                guard candidate.category != .applicationBundle && candidate.canSelect else { return candidate }
                return candidate.protected("The application requires a manual or separately verified removal before its data can be reviewed for cleanup.")
            }
        }
        // Case aliases or overlapping metadata claims may refer to a single
        // directory. Count it once and keep the most protective assessment.
        candidates = unique(candidates)
        // If any candidate could not be inspected, the review is incomplete.
        // A bundle can remain available for a separate explicit removal, but
        // do not preselect potentially shared application data.
        let complete = context.blockedReason == nil && warnings.isEmpty
        if !complete {
            candidates = candidates.map { candidate in
                guard candidate.category != .applicationBundle && candidate.canSelect else { return candidate }
                return candidate.protected("Related data discovery is incomplete. Review the application again.")
            }
        }
        return ApplicationDataReview(target: target, intent: intent, duplicateProof: duplicateProof,
                                     duplicateDiscoveryApprovals: duplicateDiscoveryApprovals, authorizedLibrary: authorizedLibrary,
                                     authorizedLibraryIdentity: libraryIdentity, discoveredAt: snapshot.discoveredAt,
                                     userProtectedDirectories: userProtectedDirectories, complete: complete,
                                     relatedCopies: context.related, candidates: candidates, warnings: warnings)
    }

    /// Reassess each selected item immediately before mutation with a fresh
    /// inventory and open-file evidence. After a verified bundle removal, the
    /// original selection may be checked against the new removal evidence.
    @discardableResult
    package static func revalidate(
        _ candidate: ApplicationDataCandidate, from review: ApplicationDataReview,
        in snapshot: InstalledAppsSnapshot, afterRemoval: ApplicationRemovalEvidence? = nil,
        activeApplicationPaths: Set<URL> = [], activeBundleIDs: Set<String> = [],
        openPaths: Set<URL> = [], userProtectedDirectories: [String]? = nil,
        personalProtectionReason: String? = nil, now: Date = Date()
    ) throws -> ApplicationDataCandidate {
        guard candidate.canSelect, review.candidates.contains(candidate) else {
            throw ApplicationDataProtectionError.protected(candidate.protectionReason ?? "This item is not authorized for removal.")
        }
        if candidate.category != .applicationBundle, review.intent == .uninstall, afterRemoval == nil {
            throw ApplicationDataProtectionError.protected("Remove the reviewed application safely before removing its data.")
        }
        let protectedDirectories = userProtectedDirectories ?? review.userProtectedDirectories
        try validateAuthorization(review, protectedDirectories: protectedDirectories)
        let intent = afterRemoval.map(ApplicationDataIntent.leftovers) ?? review.intent
        let context = Context(target: review.target, snapshot: snapshot, intent: intent,
                              activePaths: activeApplicationPaths, activeIDs: activeBundleIDs, openPaths: openPaths,
                              userProtectedDirectories: protectedDirectories, personalProtectionReason: personalProtectionReason, now: now)
        guard sameRelatedCopies(review.relatedCopies, context.related) else {
            throw ApplicationDataProtectionError.reviewChanged
        }
        // Only re-inspect the selected item's metadata tree. Other candidates
        // remain independently bound to their reviewed identities and are
        // checked at their own mutation boundaries.
        guard candidate.category != .applicationBundle || afterRemoval == nil else {
            throw ApplicationDataProtectionError.reviewChanged
        }
        return try assessReviewed(candidate, from: review, context: context)
    }

    /// Validate the user's selected items before any removal starts. This
    /// grants no mutation permission; installed-app data still requires exact
    /// confirmed removal evidence in `revalidate` at its own effect boundary.
    package static func validateSelection(
        _ selectedIDs: Set<String>, from review: ApplicationDataReview, in snapshot: InstalledAppsSnapshot,
        activeApplicationPaths: Set<URL> = [], activeBundleIDs: Set<String> = [],
        openPaths: Set<URL> = [], userProtectedDirectories: [String]? = nil,
        personalProtectionReason: String? = nil, now: Date = Date()
    ) throws {
        let protectedDirectories = userProtectedDirectories ?? review.userProtectedDirectories
        try validateAuthorization(review, protectedDirectories: protectedDirectories)
        let context = Context(target: review.target, snapshot: snapshot, intent: review.intent,
                              activePaths: activeApplicationPaths, activeIDs: activeBundleIDs,
                              openPaths: openPaths, userProtectedDirectories: protectedDirectories,
                              personalProtectionReason: personalProtectionReason, now: now)
        guard sameRelatedCopies(review.relatedCopies, context.related),
              selectedIDs.isSubset(of: Set(review.candidates.filter(\.canSelect).map(\.id))) else {
            throw ApplicationDataProtectionError.reviewChanged
        }
        if let reason = context.blockedReason { throw ApplicationDataProtectionError.protected(reason) }
        for candidate in review.candidates where selectedIDs.contains(candidate.id) {
            try Task.checkCancellation()
            _ = try assessReviewed(candidate, from: review, context: context)
        }
    }

    private static func assessReviewed(_ candidate: ApplicationDataCandidate, from review: ApplicationDataReview,
                                       context: Context) throws -> ApplicationDataCandidate {
        let current: ApplicationDataCandidate
        if candidate.category == .applicationBundle {
            current = bundle(context)
        } else {
            guard let library = review.authorizedLibrary,
                  let claim = ApplicationDataDiscovery.claims(for: review.target, library: library)
                      .first(where: { $0.url.path == candidate.url.path }),
                  let assessed = try data(claim, context: context) else {
                throw ApplicationDataProtectionError.reviewChanged
            }
            current = assessed
        }
        guard current.canSelect else {
            throw ApplicationDataProtectionError.protected(current.protectionReason ?? "This item is no longer safe to remove.")
        }
        guard current.identity == candidate.identity,
              current.directoryFingerprint == candidate.directoryFingerprint,
              current.evidence == candidate.evidence,
              current.relatedCopyPaths == candidate.relatedCopyPaths else {
            throw ApplicationDataProtectionError.reviewChanged
        }
        return current
    }

    /// A managed installer needs an independent, explicit confirmation. This
    /// checks the same reviewed copy again without making it a Trash candidate.
    @discardableResult
    package static func revalidateManagedRemoval(
        from review: ApplicationDataReview, in snapshot: InstalledAppsSnapshot,
        activeApplicationPaths: Set<URL> = [], activeBundleIDs: Set<String> = [],
        openPaths: Set<URL> = [], userProtectedDirectories: [String]? = nil,
        personalProtectionReason: String? = nil, now: Date = Date()
    ) throws -> ApplicationDataCandidate {
        guard review.intent == .uninstall,
              let original = review.candidates.first(where: { $0.category == .applicationBundle }),
              original.availability == .managedRemoval else {
            throw ApplicationDataProtectionError.reviewChanged
        }
        let protectedDirectories = userProtectedDirectories ?? review.userProtectedDirectories
        try validateAuthorization(review, protectedDirectories: protectedDirectories)
        let context = Context(target: review.target, snapshot: snapshot, intent: .uninstall,
                              activePaths: activeApplicationPaths, activeIDs: activeBundleIDs, openPaths: openPaths,
                              userProtectedDirectories: protectedDirectories, personalProtectionReason: personalProtectionReason, now: now)
        let current = bundle(context)
        guard sameRelatedCopies(review.relatedCopies, context.related),
              current.availability == .managedRemoval, current.identity == original.identity,
              current.relatedCopyPaths == original.relatedCopyPaths else {
            throw ApplicationDataProtectionError.reviewChanged
        }
        return current
    }

    private static func validateAuthorization(_ review: ApplicationDataReview, protectedDirectories: [String]) throws {
        guard Set(protectedDirectories) == Set(review.userProtectedDirectories) else {
            throw ApplicationDataProtectionError.reviewChanged
        }
        if let library = review.authorizedLibrary {
            guard let identity = review.authorizedLibraryIdentity,
                  let current = ApplicationDataIdentity.read(at: library),
                  identity.matchesDirectoryLocation(current) else {
                throw ApplicationDataProtectionError.reviewChanged
            }
        }
    }

    private static func sameRelatedCopies(_ reviewed: [InstalledApplication], _ current: [InstalledApplication]) -> Bool {
        reviewed.count == current.count && zip(reviewed, current).allSatisfy { pair in pair.0.matchesReviewedCopy(pair.1) }
    }

    package static func relatedProcessIDs(for target: InstalledApplication, in snapshot: InstalledAppsSnapshot) -> Set<Int32> {
        Set(snapshot.runningApplications.filter { isRelatedProcess($0, to: target) }.map(\.processID))
    }

    package static func relatedCopies(for target: InstalledApplication, in snapshot: InstalledAppsSnapshot) -> [InstalledApplication] {
        snapshot.applications.filter {
            !$0.matchesReviewedCopy(target) && mayShareData(target, $0)
        }.sorted { $0.url.path < $1.url.path }
    }

    /// A positive Health ownership observation requires the main process of
    /// the exact selected bundle, not a helper, sibling or ID-only match.
    package static func directProcessIDs(for target: InstalledApplication, in snapshot: InstalledAppsSnapshot) -> Set<Int32> {
        directProcessIDs(for: target, in: snapshot.runningApplications)
    }

    package static func directProcessIDs(for target: InstalledApplication, in running: [RunningApplicationFact]) -> Set<Int32> {
        guard let bundle = ApplicationDataIdentity.physicalComponents(of: target.url),
              let executableURL = target.executableURL,
              let executable = ApplicationDataIdentity.physicalComponents(of: executableURL) else { return [] }
        return Set(running.compactMap { fact in
            guard fact.processID > 0, let bundleID = fact.bundleID,
                  bundleID.caseInsensitiveCompare(target.bundleID) == .orderedSame,
                  let url = fact.url, ApplicationDataIdentity.physicalComponents(of: url) == bundle else { return nil }
            if let runningExecutable = fact.executableURL,
               ApplicationDataIdentity.physicalComponents(of: runningExecutable) != executable { return nil }
            return fact.processID
        })
    }

    private struct Context {
        let target: InstalledApplication
        let snapshot: InstalledAppsSnapshot
        let intent: ApplicationDataIntent
        let related: [InstalledApplication]
        let activePaths: Set<URL>
        let activeIDs: Set<String>
        let openPaths: Set<URL>
        let userProtectedDirectories: [String]
        let blockedReason: String?
        let targetRunning: Bool
        let relatedRunning: Bool

        init(target: InstalledApplication, snapshot: InstalledAppsSnapshot, intent: ApplicationDataIntent,
             activePaths: Set<URL>, activeIDs: Set<String>, openPaths: Set<URL>,
             userProtectedDirectories: [String], personalProtectionReason: String?, now: Date) {
            self.target = target
            self.snapshot = snapshot
            self.intent = intent
            self.activePaths = activePaths
            self.activeIDs = activeIDs
            self.openPaths = openPaths
            self.userProtectedDirectories = userProtectedDirectories
            let current = snapshot.applications.first { target.matchesReviewedCopy($0) }
            related = ApplicationDataProtection.relatedCopies(for: target, in: snapshot)
            targetRunning = current?.running == true || snapshot.runningApplications.contains {
                ApplicationDataProtection.isRunningCopy($0, of: target)
            }
            relatedRunning = related.contains(where: \.running) || snapshot.runningApplications.contains {
                ApplicationDataProtection.isRelatedProcess($0, to: target)
            }
            let age = now.timeIntervalSince(snapshot.discoveredAt)
            if let reason = ApplicationCleanerProtection.intrinsicReason(for: target) ?? personalProtectionReason {
                blockedReason = reason
            } else if age < -2 || age > ApplicationDataProtection.freshness {
                blockedReason = "The installed application inventory is stale. Scan again."
            } else if snapshot.incomplete || !snapshot.applications.allSatisfy(\.metadataComplete) {
                blockedReason = "The installed application inventory is incomplete. Scan again before removing data."
            } else if target.identity == nil || !target.metadataComplete || !ApplicationDataDiscovery.validIdentifier(target.bundleID) {
                blockedReason = "The application's exact identity could not be established."
            } else if Self.operationActive(for: target, paths: activePaths, ids: activeIDs) {
                blockedReason = "An application update or removal is in progress."
            } else {
                switch intent {
                case .uninstall, .duplicate:
                    blockedReason = current == nil || ApplicationDataIdentity.read(at: target.url)?.file != target.identity
                        ? "The reviewed application copy changed or is absent." : nil
                case .leftovers(let proof):
                    blockedReason = Self.removalValid(target: target, snapshot: snapshot, proof: proof)
                        ? nil : "The application removal could not be confirmed, or the application returned."
                }
            }
        }

        private static func removalValid(target: InstalledApplication, snapshot: InstalledAppsSnapshot,
                                         proof: ApplicationRemovalEvidence) -> Bool {
            guard case .missing = ApplicationDataIdentity.probe(target.url),
                  !snapshot.applications.contains(where: {
                      ApplicationDataProtection.pathEqual($0.url, target.url) || $0.identity == target.identity
                  }) else { return false }
            switch proof {
            case .movedToTrash(let trash):
                guard !hasRemainingCaskClaim(target, in: snapshot),
                      trash.pathExtension.lowercased() == "app",
                      trash.pathComponents.contains(where: { [".trash", ".trashes"].contains($0.lowercased()) }),
                      let found = ApplicationDataIdentity.read(at: trash), found.isDirectory else { return false }
                return found.file == target.identity
            case .smartDelete(let proposal):
                guard target.source == .manual, target.matchesReviewedCopy(proposal.target),
                      !hasRemainingCaskClaim(target, in: snapshot), proposal.trash.identity == target.identity,
                      let current = SmartDeleteTrashCopy.inspect(url: proposal.trash.url, root: proposal.trash.root,
                                                                rootIdentity: proposal.trash.rootIdentity) else { return false }
                return current.sameEvidence(as: proposal.trash)
            case .verifiedManagedRemoval:
                return target.source == .homebrew && !hasRemainingCaskClaim(target, in: snapshot)
            }
        }

        private static func hasRemainingCaskClaim(_ target: InstalledApplication, in snapshot: InstalledAppsSnapshot) -> Bool {
            snapshot.caskLinks.values.joined().contains { claim in
                claim.hasReceipt && (claim.path == target.url.path || target.homebrewLinks.contains {
                    $0.brew == claim.brew && $0.token == claim.token
                })
            }
        }

        static func operationActive(for app: InstalledApplication, paths: Set<URL>, ids: Set<String>) -> Bool {
            paths.contains { ApplicationDataProtection.pathEqual($0, app.url) } || ids.contains {
                $0.caseInsensitiveCompare(app.bundleID) == .orderedSame ||
                    ApplicationDataProtection.sameVendor($0, app.bundleID)
            }
        }

        var dataBlockedReason: String? {
            if let blockedReason { return blockedReason }
            if case .duplicate = intent { return "Duplicate review only removes an exact application copy. Associated data is retained." }
            if targetRunning || relatedRunning { return "The application or a related application or helper is running." }
            if related.contains(where: { Self.operationActive(for: $0, paths: activePaths, ids: activeIDs) }) {
                return "A related application update or removal is in progress."
            }
            if !related.isEmpty {
                return "Another installed application or version may still use this data."
            }
            return nil
        }

        var defaultsSelected: Bool {
            switch intent {
            case .uninstall, .leftovers(.smartDelete): return true
            case .duplicate, .leftovers: return false
            }
        }

        func hasUserProtection(_ url: URL) -> Bool {
            ApplicationPathProtection.overlapsUserProtectedDirectory(url.path, protectedDirectories: userProtectedDirectories)
        }

        func hasOpenPath(_ url: URL) -> Bool {
            openPaths.contains { ApplicationDataProtection.contains(url, $0) || ApplicationDataProtection.contains($0, url) }
        }
    }

    private static func bundle(_ context: Context) -> ApplicationDataCandidate {
        let target = context.target
        let stamp = ApplicationDataIdentity.read(at: target.url)
        let evidence: Set<ApplicationDataEvidence> = [.exactApplicationCopy]
        let related = context.related.map(\.url)
        func make(_ status: ApplicationDataAvailability, _ reason: String? = nil,
                  _ fingerprint: String? = nil, _ warning: String? = nil) -> ApplicationDataCandidate {
            ApplicationDataCandidate(url: target.url, category: .applicationBundle, size: nil, evidence: evidence,
                                     relatedCopyPaths: related, availability: status, protectionReason: reason,
                                     recommendedSelection: status == .trash && context.defaultsSelected,
                                     reversible: status == .trash, warning: warning,
                                     identity: stamp, directoryFingerprint: fingerprint)
        }
        if let reason = context.blockedReason { return make(.protected, reason) }
        guard let stamp, stamp.isDirectory, stamp.file == target.identity else {
            return make(.protected, "The application bundle is missing, redirected, or changed.")
        }
        guard target.location == .applicationRoot || (target.location == .approvedDrop && target.isUserControlledCopy),
              target.url.pathExtension.lowercased() == "app",
              !permanentlyProtected(target.url, allowing: .applicationBundle) else {
            return make(.protected, "The copy is in a system, backup, development, or otherwise unverified location.")
        }
        if context.hasUserProtection(target.url) {
            return make(.protected, "The application is inside or contains a user-designated protected directory.")
        }
        if context.targetRunning || context.hasOpenPath(target.url) {
            return make(.protected, "The selected application or an associated process is using this bundle. Quit it safely and review again.")
        }
        if context.intent == .duplicate && target.source != .manual {
            return make(.protected, "Managed or ambiguous copies are retained in duplicate review. Use their supported installation workflow.")
        }
        switch target.source {
        case .homebrew:
            guard target.homebrewLinks.count == 1, let claim = target.homebrewLinks.first,
                  claim.verified, claim.hasReceipt, claim.path == target.url.path else {
                return make(.reviewOnly, "Homebrew's ownership of this exact application copy could not be verified.")
            }
            return make(.managedRemoval, "Verify the exact Homebrew removal with separate confirmation.", nil,
                        "Homebrew removal may be irreversible.")
        case .vendorUpdater:
            return make(.reviewOnly, "Use the vendor's verified removal instructions. Do not remove its data before confirming the application is gone.")
        case .conflicting, .unknown:
            return make(.reviewOnly, "The installation source is uncertain. Verify the appropriate removal method.")
        case .appStore:
            guard target.fromStore, target.isUserControlledCopy, target.homebrewLinks.isEmpty else {
                return make(.reviewOnly, "This App Store copy is not verified for a user-controlled Trash removal.")
            }
            return make(.trash, nil, nil, "Only the exact reviewed App Store application copy will be moved.")
        case .manual:
            guard target.isUserControlledCopy, target.homebrewLinks.isEmpty else {
                return make(.reviewOnly, "The bundle is not verified for a user-controlled Trash removal.")
            }
            // Moving the opaque bundle never follows embedded framework symlinks.
            return make(.trash, nil, nil, "Only the exact reviewed application copy will be moved.")
        }
    }

    private static func data(_ claim: ApplicationDataClaim, context: Context) throws -> ApplicationDataCandidate? {
        let related = context.related.map(\.url)
        var stamp: ApplicationDataIdentity?
        func make(_ status: ApplicationDataAvailability, _ reason: String? = nil, _ fingerprint: String? = nil,
                  category: ApplicationDataCategory? = nil) -> ApplicationDataCandidate {
            ApplicationDataCandidate(url: claim.url, category: category ?? claim.category,
                                     size: stamp.flatMap { $0.isDirectory ? nil : $0.size }, evidence: claim.evidence,
                                     relatedCopyPaths: related, availability: status, protectionReason: reason,
                                     recommendedSelection: status == .trash && context.defaultsSelected,
                                     reversible: status == .trash, warning: status == .trash && stamp?.isDirectory == true
                                        ? "The reviewed directory and its contents will move to Trash." : nil,
                                     identity: stamp, directoryFingerprint: fingerprint)
        }
        switch ApplicationDataIdentity.probe(claim.url) {
        case .missing: return nil
        case .unsafe(let reason): return make(.protected, reason)
        case .found(let identity): stamp = identity
        }
        guard let stamp else { return make(.protected, "The item's identity could not be established.") }
        if let reason = context.dataBlockedReason { return make(.protected, reason) }
        if context.hasUserProtection(claim.url) {
            return make(.protected, "The item is inside or contains a user-designated protected directory.")
        }
        if context.hasOpenPath(claim.url) { return make(.protected, "A process has an open file in this location.") }
        if claim.category == .sharedContainer || claim.evidence.contains(.declaredSharedContainer) {
            return make(.protected, "Group containers may be shared with other applications or extensions.")
        }
        if claim.category == .backgroundComponent {
            return make(.protected, "Background components require a verified stop and removal procedure.")
        }
        if permanentlyProtected(claim.url, allowing: .applicationData) || stamp.owner != geteuid() {
            return make(.protected, "This location contains protected or non-user-managed data.", category: .protectedUserData)
        }
        guard claim.exclusiveEvidence, !claim.evidence.contains(.vendorNamespace) else {
            return make(.reviewOnly, "The application name or vendor namespace alone cannot establish exclusive ownership.")
        }
        let tree = try ApplicationDataTree.inspect(claim.url, root: stamp)
        if let reason = tree.protectionReason {
            return make(.protected, reason, category: .protectedUserData)
        }
        return make(.trash, nil, tree.fingerprint)
    }

    private static func permanentlyProtected(_ url: URL, allowing: ApplicationPathProtection.Kind) -> Bool {
        if let kind = ApplicationPathProtection.kind(of: url.path), kind != allowing { return true }
        return ApplicationPathProtection.repositoryReason(in: url.deletingLastPathComponent().path) != nil
    }

    private static func unique(_ candidates: [ApplicationDataCandidate]) -> [ApplicationDataCandidate] {
        var seen: [ApplicationFileIdentity: Int] = [:]
        var result: [ApplicationDataCandidate] = []
        for candidate in candidates {
            guard let identity = candidate.identity?.file else { result.append(candidate); continue }
            if let index = seen[identity] {
                if result[index].canSelect && !candidate.canSelect { result[index] = candidate }
            } else {
                seen[identity] = result.count
                result.append(candidate)
            }
        }
        return result
    }

    private static func mayShareData(_ first: InstalledApplication, _ second: InstalledApplication) -> Bool {
        if !first.bundleID.isEmpty && first.bundleID.caseInsensitiveCompare(second.bundleID) == .orderedSame { return true }
        if let team = first.signingTeam, !team.isEmpty, team == second.signingTeam { return true }
        if let signing = first.signingIdentifier, !signing.isEmpty, signing == second.signingIdentifier { return true }
        let firstIDs = first.helperBundleIDs.union([first.bundleID]).map { $0.lowercased() }
        let secondIDs = second.helperBundleIDs.union([second.bundleID]).map { $0.lowercased() }
        if !Set(firstIDs.filter { !$0.isEmpty }).isDisjoint(with: secondIDs) { return true }
        if !first.appGroups.isDisjoint(with: second.appGroups) { return true }
        if first.knownSupportLocations.contains(where: { location in
            second.knownSupportLocations.contains { contains(location, $0) || contains($0, location) }
        }) { return true }
        if sameVendor(first.bundleID, second.bundleID) { return true }
        if !first.name.isEmpty && !second.name.isEmpty {
            return ApplicationDataDiscovery.familyName(first.name).caseInsensitiveCompare(
                ApplicationDataDiscovery.familyName(second.name)) == .orderedSame
        }
        return false
    }

    private static func sameVendor(_ first: String, _ second: String) -> Bool {
        guard let namespace = ApplicationDataDiscovery.vendorNamespace(first) else { return false }
        return namespace == ApplicationDataDiscovery.vendorNamespace(second)
    }

    private static func isRunningCopy(_ process: RunningApplicationFact, of target: InstalledApplication) -> Bool {
        if let url = process.url, contains(target.url, url) { return true }
        if let url = process.executableURL, contains(target.url, url) { return true }
        guard let id = process.bundleID else { return false }
        if target.helperBundleIDs.contains(where: { $0.caseInsensitiveCompare(id) == .orderedSame }) { return true }
        return process.url == nil && id.caseInsensitiveCompare(target.bundleID) == .orderedSame
    }

    private static func isRelatedProcess(_ process: RunningApplicationFact, to target: InstalledApplication) -> Bool {
        if isRunningCopy(process, of: target) { return true }
        guard let id = process.bundleID else { return false }
        return id.caseInsensitiveCompare(target.bundleID) == .orderedSame || sameVendor(id, target.bundleID)
    }

    private static func pathEqual(_ first: URL, _ second: URL) -> Bool {
        contains(first, second) && contains(second, first)
    }

    private static func contains(_ directory: URL, _ object: URL) -> Bool {
        guard directory.isFileURL, object.isFileURL else { return false }
        return ApplicationPathProtection.userProtectionReason(for: object.path, userProtectedDirectories: [directory.path]) != nil
    }
}

private extension ApplicationDataCandidate {
    func protected(_ reason: String) -> Self {
        Self(url: url, category: category, size: size, evidence: evidence, relatedCopyPaths: relatedCopyPaths,
             availability: .protected, protectionReason: reason, recommendedSelection: false, reversible: false,
             warning: warning, identity: identity, directoryFingerprint: directoryFingerprint)
    }
}
