import Darwin
import Foundation

/// Selected-app diagnostics and session-only access. The inspector reads only
/// approved exact paths and targeted process results; it never moves data or
/// lists a Library or Trash directory.
package actor ApplicationHealthInspector {
    package typealias ReadHistory = @Sendable () async throws -> [ApplicationCleanupActivity]
    package typealias ReadHistoricalPaths = @Sendable () async throws -> [ApplicationHealthHistoricalPath]

    private let inventory: InstalledAppsService
    private let readHistory: ReadHistory
    private let readHistoricalPaths: ReadHistoricalPaths
    private let inspectOpenFiles: ApplicationCleanerService.InspectOpenFiles
    private let trashResolver: @Sendable (URL) throws -> URL
    private var libraryApproval: ApplicationHealthLibraryApproval?
    private var trashApprovals: [ApplicationHealthTrashApproval] = []
    private var generation = 0
    private var lastScan: ApplicationHealthScan?

    package init(inventory: InstalledAppsService, readHistory: @escaping ReadHistory = { [] },
                 readHistoricalPaths: @escaping ReadHistoricalPaths = { [] },
                 inspectOpenFiles: @escaping ApplicationCleanerService.InspectOpenFiles = { ids, roots in
                     try await ApplicationOpenFileInspector.inspect(processIDs: ids, authorizedRoots: roots)
                 }, trashResolver: @escaping @Sendable (URL) throws -> URL = ApplicationTrashMutation.systemTrash) {
        self.inventory = inventory
        self.readHistory = readHistory
        self.readHistoricalPaths = readHistoricalPaths
        self.inspectOpenFiles = inspectOpenFiles
        self.trashResolver = trashResolver
    }

    package func approveLibrary(_ url: URL) async throws -> ApplicationHealthLibraryApproval {
        let revision = generation
        guard let configured = await inventory.authorizedSupportLibrary(url),
              let canonical = canonicalMetadataURL(configured),
              let identity = ApplicationDataIdentity.read(at: canonical), identity.isDirectory, identity.owner == geteuid() else {
            throw ApplicationHealthError.libraryUnavailable
        }
        guard revision == generation else { throw ApplicationHealthError.scopeChanged }
        let approval = ApplicationHealthLibraryApproval(url: canonical, identity: identity)
        libraryApproval = approval
        invalidate()
        return approval
    }

    package func approveTrashRoot(_ url: URL) throws -> ApplicationHealthTrashApproval {
        guard let canonical = canonicalMetadataURL(url),
              let approved = try? SmartDeleteTrashRoot.approve(canonical, resolver: trashResolver) else {
            throw ApplicationHealthError.trashUnavailable
        }
        let approval = ApplicationHealthTrashApproval(url: approved.url, identity: approved.identity)
        trashApprovals.removeAll { SmartDeleteTrashRoot.sameLocation($0.url, approval.url) }
        trashApprovals.append(approval)
        trashApprovals.sort { $0.url.path < $1.url.path }
        invalidate()
        return approval
    }

    package func revokeLibrary() {
        libraryApproval = nil
        invalidate()
    }

    package func revokeTrashRoot(_ url: URL) {
        trashApprovals.removeAll { SmartDeleteTrashRoot.sameLocation($0.url, url) }
        invalidate()
    }

    package func clearApprovals() {
        libraryApproval = nil
        trashApprovals = []
        invalidate()
    }

    package func approvals() -> ApplicationHealthScope {
        ApplicationHealthScope(library: libraryApproval, trashRoots: trashApprovals)
    }

    private func invalidate() {
        generation += 1
        lastScan = nil
    }

    package func scan(_ app: InstalledApplication, selectedTrashItems: [URL] = []) async throws -> ApplicationHealthScan {
        invalidate()
        let revision = generation
        let scope = approvals()
        let snapshot = try await inventory.freshSnapshot()
        try Task.checkCancellation()
        guard revision == generation else { throw ApplicationHealthError.scopeChanged }
        var review = HealthReview(app: app, snapshot: snapshot, scope: scope)
        review.inspectInventory()
        guard review.currentApplication else {
            let result = review.finish()
            lastScan = result
            return result
        }

        // Each optional scope has its own exact lease. A replaced directory
        // is never silently reapproved by another scan.
        review.inspectLibrary()
        let trash = review.currentTrashRoots
        let before = await inventory.currentRunningApplications()
        try Task.checkCancellation()
        guard revision == generation else { throw ApplicationHealthError.scopeChanged }
        let direct = ApplicationDataProtection.directProcessIDs(for: app, in: before)
        let helpers = relatedDiagnosticProcessIDs(for: app, in: before, excluding: direct)
        review.inspectRunning(direct: direct, helpers: helpers)
        if !trash.isEmpty {
            if !direct.isEmpty {
                let open = try await openEvidence(processIDs: direct, roots: trash.map(\.url))
                let after = await inventory.currentRunningApplications()
                try Task.checkCancellation()
                guard revision == generation else { throw ApplicationHealthError.scopeChanged }
                let sameProcesses = direct == ApplicationDataProtection.directProcessIDs(for: app, in: after) &&
                    review.targetStillCurrent
                review.inspectOpenFiles(open, directIDs: sameProcesses ? direct : [], helperOnly: false,
                                        stableProcessEvidence: sameProcesses)
            }
            if !helpers.isEmpty {
                let helperBefore = await inventory.currentRunningApplications()
                let helperDirect = ApplicationDataProtection.directProcessIDs(for: app, in: helperBefore)
                let currentHelpers = relatedDiagnosticProcessIDs(for: app, in: helperBefore, excluding: helperDirect)
                try Task.checkCancellation()
                guard revision == generation else { throw ApplicationHealthError.scopeChanged }
                if !currentHelpers.isEmpty {
                    let open = try await openEvidence(processIDs: currentHelpers, roots: trash.map(\.url))
                    let helperAfter = await inventory.currentRunningApplications()
                    let afterDirect = ApplicationDataProtection.directProcessIDs(for: app, in: helperAfter)
                    try Task.checkCancellation()
                    guard revision == generation else { throw ApplicationHealthError.scopeChanged }
                    let stable = currentHelpers == relatedDiagnosticProcessIDs(for: app, in: helperAfter, excluding: afterDirect) &&
                        review.targetStillCurrent
                    review.inspectOpenFiles(open, directIDs: [], helperOnly: true, stableProcessEvidence: stable)
                }
            }
        }
        do { review.inspectHistory(try await readHistory()) }
        catch is CancellationError { throw CancellationError() }
        catch { review.historyUnavailable() }
        try Task.checkCancellation()
        guard revision == generation else { throw ApplicationHealthError.scopeChanged }
        do { review.inspectHistoricalPaths(try await readHistoricalPaths()) }
        catch is CancellationError { throw CancellationError() }
        catch { review.historyUnavailable() }
        try Task.checkCancellation()
        guard revision == generation else { throw ApplicationHealthError.scopeChanged }
        review.inspectSelectedTrashItems(selectedTrashItems)
        let result = review.finish()
        guard revision == generation else { throw ApplicationHealthError.scopeChanged }
        lastScan = result
        return result
    }

    private func relatedDiagnosticProcessIDs(for app: InstalledApplication, in running: [RunningApplicationFact],
                                             excluding direct: Set<Int32>) -> Set<Int32> {
        Set(running.filter { process in
            guard process.processID > 0, !direct.contains(process.processID) else { return false }
            let declared = process.bundleID.map { id in
                app.helperBundleIDs.contains { $0.caseInsensitiveCompare(id) == .orderedSame }
            } == true
            let location = [process.url, process.executableURL].compactMap { $0 }.contains {
                HealthReview.descendant($0, of: app.url) || SmartDeleteTrashRoot.sameLocation($0, app.url)
            }
            return declared || location
        }.map(\.processID))
    }

    private func openEvidence(processIDs: Set<Int32>, roots: [URL]) async throws -> ApplicationOpenFileEvidence {
        do { return try await inspectOpenFiles(processIDs, roots) }
        catch is CancellationError { throw CancellationError() }
        catch { return ApplicationOpenFileEvidence(paths: [], status: .unavailable) }
    }

    /// A positive observation survives a normal quit. Revalidate issued
    /// evidence, exact object and parent identities, access, missing destination
    /// and other installed copies; content may legitimately change before quit.
    package func validateCandidate(_ candidate: ApplicationHealthRecoveryCandidate, in snapshot: InstalledAppsSnapshot) -> Bool {
        guard let scan = lastScan, scan.id == candidate.scanID, scan.recoveryCandidates.contains(candidate),
              !snapshot.incomplete, snapshot.applications.allSatisfy(\.metadataComplete),
              (-2...60).contains(Date().timeIntervalSince(snapshot.discoveredAt)),
              let current = snapshot.applications.first(where: { candidate.target.matchesReviewedCopy($0) }),
              current.location != .system, current.location != .runningOutsideRoots,
              candidate.targetIdentity.file.device == candidate.targetInfoIdentity.file.device,
              candidate.targetIdentity.file.device == candidate.targetExecutableIdentity.file.device,
              ApplicationDataIdentity.read(at: current.url) == candidate.targetIdentity,
              ApplicationDataIdentity.read(at: current.url.appendingPathComponent("Contents/Info.plist")) == candidate.targetInfoIdentity,
              current.executableURL.flatMap(ApplicationDataIdentity.read(at:)) == candidate.targetExecutableIdentity,
              ApplicationDataProtection.relatedCopies(for: current, in: snapshot).isEmpty,
              ApplicationCleanerProtection.intrinsicReason(for: current) == nil,
              let library = libraryApproval, library.url.path == candidate.library.path,
              library.identity.matchesDirectoryLocation(candidate.libraryIdentity), HealthReview.current(library),
              let trash = trashApprovals.first(where: { $0.url.path == candidate.trashRoot.path }),
              trash.identity.matchesDirectoryLocation(candidate.trashRootIdentity), HealthReview.current(trash),
              let source = ApplicationDataIdentity.read(at: candidate.sourceURL),
              HealthReview.sameObjectLocation(source, candidate.sourceIdentity),
              let parent = ApplicationDataIdentity.read(at: candidate.destinationURL.deletingLastPathComponent()),
              candidate.destinationParentIdentity.matchesDirectoryLocation(parent), parent.parent == library.identity.file,
              HealthReview.destinationURL(for: candidate.kind, app: current, library: library.url).path == candidate.destinationURL.path,
              case .missing = ApplicationDataIdentity.probe(candidate.destinationURL),
              HealthReview.uniqueExactName(candidate.kind, app: current, source: candidate.sourceIdentity,
                                           roots: trashApprovals) else { return false }
        return true
    }

    /// Earlier Activity evidence must still be the authenticated current
    /// receipt. Direct observations are the session's issued positive proof.
    package func validateOriginEvidence(_ candidate: ApplicationHealthRecoveryCandidate) async throws -> Bool {
        guard lastScan?.id == candidate.scanID, lastScan?.recoveryCandidates.contains(candidate) == true else { return false }
        let revision = generation
        let valid: Bool
        switch candidate.evidence {
        case .directApplicationOpenFiles: valid = true
        case .applicationActivity(let activityID, let candidateID, let receipt):
            let history = try await readHistory()
            valid = history.contains { activity in
                activity.id == activityID && activity.target.identity == candidate.target.identity &&
                activity.target.bundleID == candidate.target.bundleID && activity.target.url.path == candidate.target.url.path &&
                activity.target.version == candidate.target.version && activity.target.build == candidate.target.build &&
                activity.items.contains { $0.id == candidateID && $0.canRestore && $0.receipt == receipt }
            }
        case .folderActivity(let receipt):
            valid = try await readHistoricalPaths().contains(receipt)
        }
        try Task.checkCancellation()
        return valid && revision == generation && lastScan?.recoveryCandidates.contains(candidate) == true
    }

    /// Revocation and the final short descriptor-pinned rename serialize on
    /// this actor. The closure must only perform the already reviewed effect.
    package func withRecoveryAuthority<Result: Sendable>(_ candidate: ApplicationHealthRecoveryCandidate,
        in snapshot: InstalledAppsSnapshot, perform: @Sendable () throws -> Result) throws -> Result {
        guard validateCandidate(candidate, in: snapshot) else { throw ApplicationHealthError.candidateChanged }
        return try perform()
    }
}

private struct HealthDestination {
    let kind: ApplicationHealthRecoveryKind
    let url: URL
    let parent: ApplicationDataIdentity?
    let missing: Bool
}

private struct HealthObservedTrashItem {
    let url: URL
    var identity: ApplicationDataIdentity
    let root: ApplicationHealthTrashApproval
    var kind: ApplicationHealthRecoveryKind?
    var authenticated: ApplicationHealthRecoveryEvidence?
    var directIDs: Set<Int32> = []
    var directPaths: Set<URL> = []
    var selected = false
    var conflicting = false
}

private struct HealthReview {
    let id = UUID()
    let app: InstalledApplication
    let snapshot: InstalledAppsSnapshot
    let scope: ApplicationHealthScope
    let observedAt = Date()
    private(set) var currentApplication = false
    private var complete = true
    private var findings: [ApplicationHealthFinding] = []
    private var unreadable = Set<URL>()
    private var destinations: [HealthDestination] = []
    private var observed: [String: HealthObservedTrashItem] = [:]
    private var validLibrary: ApplicationHealthLibraryApproval?
    private var validTrash: [ApplicationHealthTrashApproval] = []
    private var reportedHistory = Set<String>()
    private var targetIdentity: ApplicationDataIdentity?
    private var targetInfoIdentity: ApplicationDataIdentity?
    private var targetExecutableIdentity: ApplicationDataIdentity?
    private let maxPaths = 256

    init(app: InstalledApplication, snapshot: InstalledAppsSnapshot, scope: ApplicationHealthScope) {
        self.app = app
        self.snapshot = snapshot
        self.scope = scope
        validLibrary = scope.library.flatMap { Self.current($0) ? $0 : nil }
        validTrash = scope.trashRoots.filter(Self.current)
    }

    var currentTrashRoots: [ApplicationHealthTrashApproval] { validTrash }

    var targetStillCurrent: Bool {
        guard let targetIdentity, let targetInfoIdentity, let targetExecutableIdentity, let executable = app.executableURL else { return false }
        return ApplicationDataIdentity.read(at: app.url) == targetIdentity &&
            ApplicationDataIdentity.read(at: app.url.appendingPathComponent("Contents/Info.plist")) == targetInfoIdentity &&
            ApplicationDataIdentity.read(at: executable) == targetExecutableIdentity
    }

    mutating func inspectInventory() {
        guard app.identity != nil, snapshot.applications.contains(where: { app.matchesReviewedCopy($0) }),
              let current = ApplicationBundleMetadata(at: app.url), current.identity == app.identity,
              current.bundleID == app.bundleID, current.version == app.version, current.build == app.build,
              current.metadataComplete else {
            complete = false
            add(.changedApplication, .attention, "The selected application changed or is missing",
                "The installed bundle no longer matches the selected application copy.",
                evidence: ["Selected bundle: \(app.bundleID)", "Previously reviewed version: \(app.version) (\(app.build))"],
                urls: [app.url], guidance: "Refresh the application list and select the current copy before inspecting its data.")
            return
        }
        currentApplication = true
        targetIdentity = ApplicationDataIdentity.read(at: app.url)
        targetInfoIdentity = ApplicationDataIdentity.read(at: app.url.appendingPathComponent("Contents/Info.plist"))
        targetExecutableIdentity = app.executableURL.flatMap(ApplicationDataIdentity.read(at:))
        if targetIdentity?.file != app.identity || targetIdentity?.isDirectory != true ||
            targetInfoIdentity?.isDirectory != false || targetExecutableIdentity?.isDirectory != false ||
            targetInfoIdentity?.file.device != targetIdentity?.file.device ||
            targetExecutableIdentity?.file.device != targetIdentity?.file.device {
            complete = false
            add(.incompleteEvidence, .attention, "Exact application metadata could not be pinned",
                "The bundle, Info.plist or executable could not be verified as an unchanged no-follow item.", urls: [app.url],
                guidance: "Inspect the application's installation before restoring its data.")
        }
        if snapshot.incomplete || !snapshot.applications.allSatisfy(\.metadataComplete) {
            complete = false
            unreadable.formUnion(snapshot.unreadableRoots)
            add(.incompleteEvidence, .attention, "Application inventory is incomplete",
                "Some installation locations or ownership information could not be checked.", urls: snapshot.unreadableRoots,
                guidance: "Review the unavailable locations and scan again before restoring data.")
        }
        if app.source == .conflicting || app.homebrewLinks.contains(where: { !$0.verified }) {
            add(.installationOwnership, .attention, "Installation ownership needs review",
                "The current bundle and Homebrew installation claims do not agree.",
                evidence: app.homebrewLinks.map { "Cask \($0.token): \($0.verified ? "verified" : "unverified") · \($0.path)" },
                urls: [app.url], guidance: "Check the supported installer or Homebrew installation before replacing or removing this bundle.")
        } else if app.source == .unknown {
            add(.installationOwnership, .information, "Installation source is uncertain",
                "The local bundle could not be attributed to a verified installation method.", urls: [app.url],
                guidance: "Use the application's supported installation or recovery instructions.")
        }
        let copies = snapshot.applications.filter {
            $0.bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame && $0.identity != app.identity
        }
        if !copies.isEmpty {
            add(.duplicateCopies, .attention, "Other copies claim this bundle identifier",
                "More than one on-disk application reports this identity. They may share application data or represent separate editions.",
                evidence: copies.map { "\($0.name) \($0.version) · \($0.source.rawValue)" },
                urls: [app.url] + copies.map(\.url), guidance: "Review the exact installed copies in Duplicates before changing shared data.")
        }
    }

    mutating func inspectLibrary() {
        guard let library = validLibrary else {
            complete = false
            if let requested = scope.library { unreadable.insert(requested.url) }
            add(.scopeRequired, .information, "Application data locations need Library access",
                "The configured user's Library has not been approved for this Health scan, or its directory identity changed.",
                urls: scope.library.map { [$0.url] } ?? [], guidance: "Approve the Library to check the selected application's typical support and preferences paths.")
            inspectTrashScope()
            return
        }
        inspectTrashScope()
        guard Self.current(library) else { complete = false; unreadable.insert(library.url); return }
        guard ApplicationDataDiscovery.validIdentifier(app.bundleID) else {
            complete = false
            add(.incompleteEvidence, .attention, "Application identifier cannot establish a data location",
                "The selected bundle does not declare a supported bundle identifier.", urls: [app.url], guidance: "Inspect application data manually.")
            return
        }
        for kind in [ApplicationHealthRecoveryKind.applicationSupportDirectory, .preferencesFile] {
            guard Self.current(library) else { complete = false; unreadable.insert(library.url); return }
            let url = Self.destinationURL(for: kind, app: app, library: library.url)
            let parent = ApplicationDataIdentity.read(at: url.deletingLastPathComponent())
            switch ApplicationDataIdentity.probe(url) {
            case .found(let stamp):
                destinations.append(HealthDestination(kind: kind, url: url, parent: parent, missing: false))
                if stamp.isDirectory != (kind == .applicationSupportDirectory) {
                    complete = false
                    add(.incompleteEvidence, .attention, "A typical data path has an unexpected item type",
                        "The item at the standard bundle-identifier path does not have the expected file type.", urls: [url],
                        guidance: "Inspect the item manually before restoring any data.")
                }
            case .missing:
                destinations.append(HealthDestination(kind: kind, url: url, parent: parent, missing: true))
                let support = kind == .applicationSupportDirectory
                add(support ? .missingSupport : .missingPreferences, .information,
                    support ? "Typical application support folder is absent" : "Typical preferences file is absent",
                    "The standard bundle-identifier path has no item. The app may use a different location or may not need this file.",
                    evidence: ["Bundle identifier: \(app.bundleID)"], urls: [url],
                    guidance: "Check other evidence before treating this absence as lost data.")
            case .unsafe:
                complete = false
                unreadable.insert(url)
            }
        }
        // Probe only the selected application's known direct claim paths. No
        // Library sibling enumeration or inferred vendor ownership.
        let possible = ApplicationDataDiscovery.claims(for: app, library: library.url).filter {
            $0.url.deletingLastPathComponent().path == library.url.appendingPathComponent("Application Support").path
        }
        var existing: [(URL, Set<ApplicationDataEvidence>)] = []
        for claim in possible {
            guard Self.current(library) else { complete = false; unreadable.insert(library.url); break }
            switch ApplicationDataIdentity.probe(claim.url) {
            case .found(let identity) where identity.isDirectory: existing.append((claim.url, claim.evidence))
            case .unsafe: complete = false; unreadable.insert(claim.url)
            default: break
            }
        }
        if existing.count > 1 {
            add(.historicalSupport, .information, "Multiple possible support locations exist",
                "Several direct support paths match known bundle or application-name evidence. Name-based paths may belong to earlier versions or other software.",
                evidence: existing.map { "\($0.0.lastPathComponent): \($0.1.map(\.rawValue).sorted().joined(separator: ", "))" },
                urls: existing.map(\.0), guidance: "Review the exact folders and their use before moving any application data.")
        }
    }

    private mutating func inspectTrashScope() {
        if validTrash.isEmpty {
            complete = false
            add(.scopeRequired, .information, "Trash access is needed for active-data checks",
                "No current Health-approved Trash directory is available. The app's open files in Trash and historical moves cannot be verified.",
                urls: scope.trashRoots.map(\.url), guidance: "Explicitly approve the volume's Trash to inspect only relevant open or selected paths.")
        }
        for approval in scope.trashRoots where !validTrash.contains(approval) {
            complete = false
            unreadable.insert(approval.url)
        }
    }

    mutating func inspectRunning(direct: Set<Int32>, helpers: Set<Int32>) {
        if direct.isEmpty && helpers.isEmpty {
            add(.runningState, .information, "The selected application is not running",
                "No current process identified the exact selected application or its embedded helpers.", urls: [app.url],
                guidance: "Open the app normally and scan again if you need to check which files it is actively using.")
        } else if !direct.isEmpty && DuplicateApplicationReview.isHistoricalBackup(app) {
            add(.backupLaunch, .attention, "The application is running from a possible backup location",
                "The selected running copy has a historical or backup path. It may use the same preferences as a conventional installation.",
                evidence: ["Direct application PIDs: \(direct.sorted().map(String.init).joined(separator: ", "))"], urls: [app.url],
                guidance: "Quit the historical copy normally and choose the intended installed application.")
        } else {
            add(.runningState, .information, "Application processes are running",
                direct.isEmpty ? "Related embedded or declared helpers are running." : "The exact selected application is currently running.",
                evidence: ["Direct application PIDs: \(direct.sorted().map(String.init).joined(separator: ", "))",
                           "Related helper PIDs: \(helpers.sorted().map(String.init).joined(separator: ", "))"],
                urls: [app.url], guidance: "Review active files before changing application data.")
        }
    }

    mutating func inspectOpenFiles(_ open: ApplicationOpenFileEvidence, directIDs: Set<Int32>, helperOnly: Bool,
                                   stableProcessEvidence: Bool) {
        let ordered = open.paths.sorted { $0.path < $1.path }
        let reliable = open.status == .complete && stableProcessEvidence && ordered.count <= maxPaths
        if !reliable {
            complete = false
            add(.incompleteEvidence, .attention, "Open-file evidence is incomplete",
                "macOS could not verify every targeted process or the selected application's process identity changed.",
                guidance: "Scan again before relying on an inferred restoration destination.")
        }
        var verified: [URL] = []
        var uncertain: [URL] = []
        var outsideScope = false
        for path in ordered.prefix(maxPaths) {
            guard let root = validTrash.first(where: { Self.descendant(path, of: $0.url) }), Self.current(root) else {
                outsideScope = true
                continue
            }
            guard let file = ApplicationDataIdentity.read(at: path), !file.isDirectory else {
                uncertain.append(path)
                continue
            }
            verified.append(path)
            guard !helperOnly, reliable, !directIDs.isEmpty,
                  let source = Self.directTrashChild(containing: path, root: root),
                  let identity = ApplicationDataIdentity.read(at: source),
                  let kind = Self.exactKind(source, app: app, identity: identity),
                  (kind == .applicationSupportDirectory ? Self.descendant(path, of: source) : SmartDeleteTrashRoot.sameLocation(path, source)),
                  Self.eligibleSource(identity, at: source, in: root, kind: kind) else { continue }
            var item = observedItem(source, identity: identity, root: root)
            item.kind = kind
            item.directIDs.formUnion(directIDs)
            item.directPaths.insert(path)
            observed[source.path] = item
        }
        if outsideScope {
            complete = false
            add(.incompleteEvidence, .attention, "Some open-file paths were outside verified Health access",
                "The reported locations did not belong to a current approved Trash directory.",
                guidance: "Review Trash access and scan again before recovering data.")
        }
        if !uncertain.isEmpty {
            complete = false
            unreadable.formUnion(uncertain)
            add(.incompleteEvidence, .attention, "Some reported Trash paths could not be verified",
                "The process reported these paths, but the existing no-follow file identities could not be established.",
                urls: uncertain, guidance: "Inspect the paths manually. They do not establish a restoration destination.")
        }
        guard !verified.isEmpty else { return }
        let database = verified.filter(Self.looksLikeDatabase)
        let helperText = reliable ? (helperOnly ? "A related helper" : "The selected application") : "A targeted process"
        let attribution = reliable ? (helperOnly ? "Related helper open-file evidence" : "Direct selected application open-file evidence") :
            "Targeted open-file report; current process association could not be fully verified"
        add(database.isEmpty ? .activeTrashData : .activeTrashDatabase, .urgent,
            database.isEmpty ? "Active application data is in Trash" : "An active database is in Trash",
            "\(helperText) reported open files at these verified Trash paths. Emptying Trash could permanently remove data still in use.",
            evidence: [attribution],
            urls: database.isEmpty ? verified : database,
            guidance: helperOnly ? "Review the affected files manually. Helper-only observations cannot establish an original destination." :
                "Review the affected files before emptying Trash. Close the application and restore only an exact reviewed item, keeping database sidecars together.")
    }

    mutating func inspectHistory(_ activities: [ApplicationCleanupActivity]) {
        guard ApplicationDataDiscovery.validIdentifier(app.bundleID) else { return }
        for activity in activities where activity.target.bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame {
            for item in activity.items {
                guard let receipt = item.receipt,
                      item.candidate.category == .applicationSupport || item.candidate.category == .preferences else { continue }
                historicalFinding(id: activity.id, original: receipt.originalURL, trash: receipt.trashURL)
                guard let kind = historicalKind(receipt.originalURL),
                      item.candidate.category == (kind == .applicationSupportDirectory ? .applicationSupport : .preferences),
                      expectedKind(receipt.originalURL) == kind, item.canRestore, activity.target.identity == app.identity, activity.target.url.path == app.url.path,
                      activity.target.version == app.version, activity.target.build == app.build,
                      let resulting = receipt.resultingIdentity,
                      let root = validTrash.first(where: { Self.directChild(receipt.trashURL, of: $0.url) }), Self.current(root),
                      receipt.trashDirectoryIdentity.matchesDirectoryLocation(root.identity),
                      let source = canonicalMetadataURL(receipt.trashURL),
                      let current = ApplicationDataIdentity.read(at: source), Self.sameObjectLocation(resulting, current),
                      Self.eligibleSource(current, at: source, in: root, kind: kind),
                      let parent = destinations.first(where: { $0.kind == kind })?.parent, parent.file == receipt.originalIdentity.parent else { continue }
                var observed = observedItem(source, identity: current, root: root)
                observed.kind = kind
                setAuthenticated(.applicationActivity(activityID: activity.id, candidateID: item.id, receipt: receipt), on: &observed)
                self.observed[source.path] = observed
            }
        }
    }

    mutating func inspectHistoricalPaths(_ paths: [ApplicationHealthHistoricalPath]) {
        for history in paths {
            guard let kind = historicalKind(history.originalURL) else { continue }
            historicalFinding(id: history.id, original: history.originalURL, trash: history.trashURL)
            // Folder Rules move individual files. Only an exact authenticated
            // preference-file receipt may support recovery here, never a
            // reconstruction of an entire support directory from file moves.
            guard expectedKind(history.originalURL) == kind, kind == .preferencesFile, let file = history.fileIdentity,
                  let originalParent = history.originalParentIdentity, let trashIdentity = history.trashRootIdentity,
                  let root = validTrash.first(where: { Self.directChild(history.trashURL, of: $0.url) && $0.identity.file == trashIdentity }), Self.current(root),
                  let source = canonicalMetadataURL(history.trashURL),
                  let current = ApplicationDataIdentity.read(at: source), current.file == file,
                  Self.eligibleSource(current, at: source, in: root, kind: kind),
                  destinations.first(where: { $0.kind == kind })?.parent?.file == originalParent else { continue }
            var observed = observedItem(source, identity: current, root: root)
            observed.kind = kind
            setAuthenticated(.folderActivity(receipt: history), on: &observed)
            self.observed[source.path] = observed
        }
    }

    private mutating func historicalFinding(id: UUID, original: URL, trash: URL) {
        guard reportedHistory.insert(id.uuidString + original.path + trash.path).inserted else { return }
        add(.historicalActivity, .information, "Activity recorded a previous data move",
            "The existing Activity history records an original path and its Trash destination for this bundle-identifier data location.",
            evidence: ["Original: \(original.path)", "Recorded Trash: \(trash.path)"], urls: [original, trash],
            guidance: "An old path record alone cannot establish that the current Trash item is the same object. Verify identity and destination before restoration.")
    }

    mutating func historyUnavailable() {
        complete = false
        add(.incompleteEvidence, .attention, "Activity history could not be read",
            "Earlier recorded data moves could not be checked for this application.", guidance: "Scan again before recovering data.")
    }

    mutating func inspectSelectedTrashItems(_ paths: [URL]) {
        if paths.count > maxPaths { complete = false }
        for selected in Set(paths).sorted(by: { $0.path < $1.path }).prefix(maxPaths) {
            guard let root = validTrash.first(where: { Self.descendant(selected, of: $0.url) }), Self.current(root),
                  let canonical = canonicalMetadataURL(selected),
                  let identity = ApplicationDataIdentity.read(at: canonical) else {
                complete = false
                unreadable.insert(selected)
                continue
            }
            guard Self.directChild(canonical, of: root.url), let kind = Self.exactKind(canonical, app: app, identity: identity),
                  Self.eligibleSource(identity, at: canonical, in: root, kind: kind) else {
                add(.unverifiedTrashItem, .information, "Selected Trash item needs manual review",
                    "The exact item was inspected, but its original application-data destination could not be established.",
                    urls: [selected], guidance: "Use manual recovery guidance without guessing its original path.")
                continue
            }
            var item = observedItem(canonical, identity: identity, root: root)
            item.kind = kind
            item.selected = true
            observed[canonical.path] = item
        }
    }

    mutating func finish() -> ApplicationHealthScan {
        if currentApplication {
            if let validLibrary, !Self.current(validLibrary) { complete = false; unreadable.insert(validLibrary.url) }
            for root in validTrash where !Self.current(root) { complete = false; unreadable.insert(root.url) }
            if !targetStillCurrent { complete = false; unreadable.insert(app.url) }
        }
        let candidates = recoveryCandidates()
        if !unreadable.isEmpty {
            add(.incompleteEvidence, .attention, "Some locations could not be verified",
                "The scan could not establish complete current filesystem evidence for these locations.",
                urls: unreadable.sorted { $0.path < $1.path }, guidance: "Review access or changed items and scan again.")
        }
        return ApplicationHealthScan(id: id, application: app, findings: findings, recoveryCandidates: complete ? candidates : [],
            scope: scope, complete: complete, unreadableLocations: unreadable.sorted { $0.path < $1.path }, discoveredAt: observedAt)
    }

    private mutating func recoveryCandidates() -> [ApplicationHealthRecoveryCandidate] {
        guard currentApplication, let library = validLibrary else { return [] }
        var candidates: [ApplicationHealthRecoveryCandidate] = []
        for item in observed.values.sorted(by: { $0.url.path < $1.url.path }) {
            guard let kind = item.kind, let destination = destinations.first(where: { $0.kind == kind }) else { continue }
            let proof = item.authenticated ?? (item.directPaths.isEmpty ? nil : .directApplicationOpenFiles(
                processIDs: item.directIDs.sorted(), paths: item.directPaths.sorted { $0.path < $1.path }))
            guard let proof else {
                if item.selected {
                    add(.unverifiedTrashItem, .information, "An exact-name Trash item needs ownership evidence",
                        "The item has a matching bundle-identifier name, but no exact recorded original path or direct application open-file evidence.",
                        urls: [item.url], guidance: "Review its original location manually. A matching name alone cannot authorize restoration.")
                }
                continue
            }
            guard destination.missing, let parent = destination.parent, parent.isDirectory, parent.owner == geteuid(),
                  parent.parent == library.identity.file else {
                add(.restorationConflict, .attention, "The proposed original location is not vacant and verified",
                    "The destination may already contain newer data, or its containing directory is unavailable.",
                    urls: [item.url, destination.url], guidance: "Preserve existing data and inspect the appropriate restoration path manually.")
                continue
            }
            let other = observed.values.contains { $0.kind == kind && $0.identity.file != item.identity.file }
            guard !item.conflicting, !other, Self.uniqueExactName(kind, app: app, source: item.identity, roots: validTrash) else {
                add(.ambiguousRecovery, .attention, "Several possible Trash items claim the same destination",
                    "The evidence does not identify a unique item to restore to the missing application-data path.",
                    urls: observed.values.filter { $0.kind == kind }.map(\.url) + [destination.url],
                    guidance: "Inspect the possible versions manually before choosing what to recover.")
                continue
            }
            let related = ApplicationDataProtection.relatedCopies(for: app, in: snapshot)
            if !related.isEmpty {
                add(.ambiguousRecovery, .attention, "Another application copy may use this data",
                    "The selected application's data may be shared with another installed application.",
                    urls: [item.url, destination.url] + related.map(\.url), guidance: "Review the related installations before restoring this data manually.")
                continue
            }
            if app.location == .runningOutsideRoots {
                add(.ambiguousRecovery, .attention, "The running application is outside approved discovery locations",
                    "The selected process was observed, but this application location has not been approved for exact recovery.",
                    urls: [app.url, item.url], guidance: "Review the application and its data manually before restoring anything.")
                continue
            }
            if let reason = ApplicationCleanerProtection.intrinsicReason(for: app) {
                add(.ambiguousRecovery, .attention, "Application protection requires manual recovery",
                    reason, urls: [app.url, item.url], guidance: "Review the appropriate recovery method manually.")
                continue
            }
            guard complete, let targetIdentity, let targetInfoIdentity, let targetExecutableIdentity, targetStillCurrent,
                  item.identity.file.device == parent.file.device,
                  let current = ApplicationDataIdentity.read(at: item.url), Self.sameObjectLocation(current, item.identity),
                  Self.current(item.root), Self.current(library),
                  case .missing = ApplicationDataIdentity.probe(destination.url) else { continue }
            let candidate = ApplicationHealthRecoveryCandidate(id: UUID(), scanID: id, target: app,
                targetIdentity: targetIdentity, targetInfoIdentity: targetInfoIdentity, targetExecutableIdentity: targetExecutableIdentity, kind: kind,
                sourceURL: item.url, sourceIdentity: current, trashRoot: item.root.url, trashRootIdentity: item.root.identity,
                destinationURL: destination.url, destinationParentIdentity: parent, library: library.url, libraryIdentity: library.identity,
                evidence: proof, observedAt: observedAt, openedPaths: item.directPaths.sorted { $0.path < $1.path })
            candidates.append(candidate)
            add(.historicalActivity, .attention, "A specific application-data item can be reviewed for restoration",
                candidate.requiresInferredDestinationConfirmation ?
                    "The exact running application opened files here and the standard bundle-identifier location is vacant. The proposed original path is inferred from that evidence." :
                    "An authenticated previous move records this exact item and its vacant original path.",
                evidence: candidate.requiresInferredDestinationConfirmation ? ["Direct application open-file evidence", "Exact standard bundle-identifier path is absent"] : ["Authenticated Activity receipt"],
                urls: [candidate.sourceURL, candidate.destinationURL], guidance: "Confirm the original location and review restoration. Close affected processes before restoring the whole item.",
                recovery: [candidate.id])
        }
        return candidates
    }

    private func expectedKind(_ url: URL) -> ApplicationHealthRecoveryKind? {
        guard let library = scope.library?.url, ApplicationDataDiscovery.validIdentifier(app.bundleID) else { return nil }
        return [ApplicationHealthRecoveryKind.applicationSupportDirectory, .preferencesFile].first {
            SmartDeleteTrashRoot.sameLocation(Self.destinationURL(for: $0, app: app, library: library), url)
        }
    }

    /// Old Activity URLs may be displayed even before the current Library is
    /// approved. Only exact configured Library matches become recovery proof.
    private func historicalKind(_ url: URL) -> ApplicationHealthRecoveryKind? {
        guard ApplicationDataDiscovery.validIdentifier(app.bundleID),
              url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Library" else { return nil }
        let parent = url.deletingLastPathComponent().lastPathComponent
        if parent == "Application Support", url.lastPathComponent == app.bundleID { return .applicationSupportDirectory }
        if parent == "Preferences", url.lastPathComponent == app.bundleID + ".plist" { return .preferencesFile }
        return nil
    }

    private mutating func observedItem(_ url: URL, identity: ApplicationDataIdentity, root: ApplicationHealthTrashApproval) -> HealthObservedTrashItem {
        if var item = observed[url.path] {
            if !Self.sameObjectLocation(identity, item.identity) { item.conflicting = true; complete = false; unreadable.insert(url) }
            item.identity = identity
            return item
        }
        return HealthObservedTrashItem(url: url, identity: identity, root: root)
    }

    private func setAuthenticated(_ evidence: ApplicationHealthRecoveryEvidence, on item: inout HealthObservedTrashItem) {
        if let earlier = item.authenticated, earlier != evidence { item.conflicting = true }
        else { item.authenticated = evidence }
    }

    private mutating func add(_ kind: ApplicationHealthFindingKind, _ severity: ApplicationHealthSeverity, _ title: String,
                             _ explanation: String, evidence: [String] = [], urls: [URL] = [], guidance: String,
                             recovery: [UUID] = []) {
        findings.append(ApplicationHealthFinding(id: kind.rawValue + ":" + String(findings.count), kind: kind,
            severity: severity, title: title, explanation: explanation, evidence: evidence,
            urls: urls, guidance: guidance, recoveryCandidateIDs: recovery))
    }

    static func current(_ approval: ApplicationHealthLibraryApproval) -> Bool {
        guard let current = ApplicationDataIdentity.read(at: approval.url) else { return false }
        return approval.identity.matchesDirectoryLocation(current)
    }

    static func current(_ approval: ApplicationHealthTrashApproval) -> Bool {
        guard let current = ApplicationDataIdentity.read(at: approval.url) else { return false }
        return approval.identity.matchesDirectoryLocation(current)
    }

    static func destinationURL(for kind: ApplicationHealthRecoveryKind, app: InstalledApplication, library: URL) -> URL {
        switch kind {
        case .applicationSupportDirectory: library.appendingPathComponent("Application Support").appendingPathComponent(app.bundleID)
        case .preferencesFile: library.appendingPathComponent("Preferences").appendingPathComponent(app.bundleID + ".plist")
        }
    }

    static func descendant(_ url: URL, of root: URL) -> Bool {
        guard let path = ApplicationDataIdentity.physicalComponents(of: url), let base = ApplicationDataIdentity.physicalComponents(of: root) else { return false }
        return path.count > base.count && path.starts(with: base)
    }

    static func directChild(_ url: URL, of root: URL) -> Bool {
        descendant(url, of: root) && SmartDeleteTrashRoot.sameLocation(url.deletingLastPathComponent(), root)
    }

    static func directTrashChild(containing url: URL, root: ApplicationHealthTrashApproval) -> URL? {
        guard let path = ApplicationDataIdentity.physicalComponents(of: url),
              let base = ApplicationDataIdentity.physicalComponents(of: root.url), path.count > base.count,
              path.starts(with: base), ApplicationDataDiscovery.safeComponent(path[base.count]) else { return nil }
        return root.url.appendingPathComponent(path[base.count])
    }

    static func exactKind(_ url: URL, app: InstalledApplication, identity: ApplicationDataIdentity) -> ApplicationHealthRecoveryKind? {
        guard ApplicationDataDiscovery.validIdentifier(app.bundleID) else { return nil }
        if url.lastPathComponent == app.bundleID && identity.isDirectory { return .applicationSupportDirectory }
        if url.lastPathComponent == app.bundleID + ".plist" && !identity.isDirectory { return .preferencesFile }
        return nil
    }

    static func eligibleSource(_ identity: ApplicationDataIdentity, at url: URL, in root: ApplicationHealthTrashApproval,
                               kind: ApplicationHealthRecoveryKind) -> Bool {
        directChild(url, of: root.url) && identity.parent == root.identity.file && identity.file.device == root.identity.file.device &&
            identity.owner == geteuid() && identity.isDirectory == (kind == .applicationSupportDirectory) &&
            (identity.isDirectory || identity.links == 1)
    }

    static func sameObjectLocation(_ first: ApplicationDataIdentity, _ second: ApplicationDataIdentity) -> Bool {
        first.file == second.file && first.parent == second.parent && first.mode == second.mode && first.owner == second.owner &&
            first.group == second.group && first.parentMode == second.parentMode && first.parentOwner == second.parentOwner &&
            first.parentGroup == second.parentGroup && first.isDirectory == second.isDirectory && (first.isDirectory || first.links == 1)
    }

    /// A proposed source may only compete with the same exact basename. Probe
    /// these literal addresses under approved roots, never list Trash contents.
    static func uniqueExactName(_ kind: ApplicationHealthRecoveryKind, app: InstalledApplication,
                                source: ApplicationDataIdentity, roots: [ApplicationHealthTrashApproval]) -> Bool {
        let name = app.bundleID + (kind == .preferencesFile ? ".plist" : "")
        guard ApplicationDataDiscovery.validIdentifier(app.bundleID) else { return false }
        for root in roots {
            guard current(root) else { return false }
            switch ApplicationDataIdentity.probe(root.url.appendingPathComponent(name)) {
            case .found(let item): if item.file != source.file { return false }
            case .missing: continue
            case .unsafe: return false
            }
        }
        return true
    }

    private static func looksLikeDatabase(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return ["db", "sqlite", "sqlite3", "database"].contains(url.pathExtension.lowercased()) ||
            ["-wal", "-shm", "-journal"].contains { name.hasSuffix($0) }
    }
}
