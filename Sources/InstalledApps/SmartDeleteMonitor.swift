import Foundation

package struct SmartDeleteMonitorState: Equatable, Sendable {
    package let proposals: [SmartDeleteProposal]
    package let newProposalIDs: Set<UUID>
    package let monitoring: Bool
    package let warning: String?
    /// The shell can ignore a late publication after reconfiguration.
    package let revision: UInt64

    package init(proposals: [SmartDeleteProposal] = [], newProposalIDs: Set<UUID> = [], monitoring: Bool = false,
                 warning: String? = nil, revision: UInt64 = 0) {
        self.proposals = proposals
        self.newProposalIDs = newProposalIDs
        self.monitoring = monitoring
        self.warning = warning
        self.revision = revision
    }
}

/// Opt-in, session-owned observation. No AppKit presentation, file effects or
/// support-directory discovery belongs here; the shell may offer a separate
/// explicit leftovers review only after an exact proposal is published.
package actor SmartDeleteMonitor {
    private let inventory: InstalledAppsService
    private let registry: ApplicationOperationRegistry
    private let journal: ApplicationCleanupJournal
    private let readProtection: @Sendable () async throws -> ApplicationCleanerProtection
    private let trashDirectory: @Sendable (URL) throws -> URL
    private let eventSource: @Sendable ([SmartDeleteWatchScope]) throws -> SmartDeleteEvents
    private let publish: @Sendable (SmartDeleteMonitorState) async -> Void
    private let debounce: Duration
    private let tentativeRetry: Duration
    private let proposalRecheck: Duration

    private var tracker: SmartDeleteTracker
    private var trackerState = SmartDeleteState()
    private var state = SmartDeleteMonitorState()
    private var nestedHints: [ApplicationFileIdentity: [SmartDeleteNestedTrashHint]] = [:]
    // A changed lease must not be silently re-created by saving unrelated
    // preferences. Removing its approval or explicitly disabling monitoring
    // ends that lease; an app restart also establishes fresh approvals.
    private var invalidatedApprovals: Set<[String]> = []
    private var trashRoots: [SmartDeleteTrashRoot] = []
    private var applicationRoots: [URL] = []
    private var events: SmartDeleteEvents?
    private var consumer: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var scanning = false
    private var dirty = false
    private var baselineReady = false
    private var generation = UUID()
    private var configurationRequest = UUID()

    package init(inventory: InstalledAppsService, registry: ApplicationOperationRegistry,
                 journal: ApplicationCleanupJournal,
                 readProtection: @escaping @Sendable () async throws -> ApplicationCleanerProtection,
                 trashDirectory: @escaping @Sendable (URL) throws -> URL = ApplicationTrashMutation.systemTrash,
                 eventSource: @escaping @Sendable ([SmartDeleteWatchScope]) throws -> SmartDeleteEvents = SmartDeleteEventSource.live,
                 debounce: Duration = .seconds(1), settlingInterval: TimeInterval = 5,
                 tentativeRetry: Duration = .seconds(5), proposalRecheck: Duration = .seconds(30),
                 publish: @escaping @Sendable (SmartDeleteMonitorState) async -> Void) {
        self.inventory = inventory
        self.registry = registry
        self.journal = journal
        self.readProtection = readProtection
        self.trashDirectory = trashDirectory
        self.eventSource = eventSource
        self.debounce = max(debounce, .milliseconds(10))
        self.tentativeRetry = max(tentativeRetry, .milliseconds(10))
        self.proposalRecheck = max(proposalRecheck, .milliseconds(10))
        self.publish = publish
        tracker = SmartDeleteTracker(settlingInterval: settlingInterval)
    }

    package func current() -> SmartDeleteMonitorState { state }

    package func configure(enabled: Bool, approvedTrashRoots: [URL]) async {
        let request = UUID()
        configurationRequest = request
        guard enabled else { await stop(); return }
        let requestedPaths = Set(approvedTrashRoots.compactMap(ApplicationDataIdentity.physicalComponents(of:)))
        invalidatedApprovals.formIntersection(requestedPaths)
        guard invalidatedApprovals.isEmpty else {
            await stopWithWarning(SmartDeleteMonitorError.invalidTrashRoot.localizedDescription)
            return
        }
        guard !approvedTrashRoots.isEmpty else {
            await stopWithWarning(SmartDeleteMonitorError.approvalRequired.localizedDescription)
            return
        }
        let observedRoots = await inventory.observationRoots()
        guard configurationRequest == request else { return }
        // A scan can detect invalidation while configuration waits on the
        // inventory actor. It is still the same requested approval.
        invalidatedApprovals.formIntersection(requestedPaths)
        guard invalidatedApprovals.isEmpty else {
            await stopWithWarning(SmartDeleteMonitorError.invalidTrashRoot.localizedDescription)
            return
        }
        do {
            let record = try await journal.record()
            guard configurationRequest == request else { return }
            invalidatedApprovals.formIntersection(requestedPaths)
            guard invalidatedApprovals.isEmpty else { throw SmartDeleteMonitorError.invalidTrashRoot }
            // Persisted opt-in and approval, not the caller's stale settings
            // snapshot, grant access to the approved Trash event scope.
            guard record.preferences.smartDeleteEnabled else { await stop(); return }
            guard Self.matchesApprovals(record.preferences.approvedTrashRoots, approvedTrashRoots) else {
                await stopWithWarning("Trash approval changed. Enable monitoring with the current approved locations again.")
                return
            }
            var uniqueIdentities = Set<ApplicationFileIdentity>()
            let approvals = try approvedTrashRoots.map { try SmartDeleteTrashRoot.approve($0, resolver: trashDirectory) }
                .filter { uniqueIdentities.insert($0.identity.file).inserted }
            let samePaths = Set(approvals.map { $0.url.path }) == Set(trashRoots.map { $0.url.path })
            if events != nil, samePaths {
                // Reconfiguration of unrelated settings never silently
                // replaces the directory lease for this running session.
                guard approvals.allSatisfy({ approval in
                    trashRoots.contains { $0.url.path == approval.url.path && $0.identity.matchesDirectoryLocation(approval.identity) }
                }) else { throw SmartDeleteMonitorError.invalidTrashRoot }
                if Set(observedRoots.map(\.path)) == Set(applicationRoots.map(\.path)) {
                    if !baselineReady, refreshTask != nil { return }
                    requestScan(immediately: true)
                    return
                }
            }
            stopWork()
            trashRoots = approvals
            applicationRoots = observedRoots
            try replaceEventSource()
            requestScan(immediately: true)
            await report(trackerState, monitoring: false)
        } catch {
            guard configurationRequest == request else { return }
            if error as? SmartDeleteMonitorError == .invalidTrashRoot { invalidateTrashApprovals() }
            await stopWithWarning(error.localizedDescription)
        }
    }

    /// Explicit refresh, for changed authorization or a user-initiated check.
    /// The idle monitor itself schedules no polling work.
    package func refresh() { requestScan(immediately: true) }

    package func dismiss(_ id: UUID) async {
        guard events != nil else { return }
        trackerState = tracker.ignore(id)
        if !scanning, !dirty {
            refreshTask?.cancel()
            refreshTask = nil
            scheduleFollowup(trackerState)
        }
        await report(trackerState, monitoring: baselineReady, warning: state.warning)
    }

    package func stop() async {
        configurationRequest = UUID()
        invalidatedApprovals.removeAll()
        stopWork()
        await report(trackerState, monitoring: false)
    }

    private func stopWithWarning(_ warning: String) async {
        stopWork()
        await report(trackerState, monitoring: false, warning: warning)
    }

    private func invalidateTrashApprovals() {
        let changed = trashRoots.filter { !$0.isCurrent() }
        // If access failed transiently and all recorded locations now appear
        // current, require explicit reapproval for those uncertain leases.
        let affected = changed.isEmpty ? trashRoots : changed
        invalidatedApprovals.formUnion(affected.compactMap { ApplicationDataIdentity.physicalComponents(of: $0.url) })
    }

    private func stopWork() {
        generation = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        consumer?.cancel()
        consumer = nil
        events?.stop()
        events = nil
        scanning = false
        dirty = false
        baselineReady = false
        applicationRoots = []
        trashRoots = []
        nestedHints.removeAll()
        tracker.reset()
        trackerState = SmartDeleteState()
    }

    private func replaceEventSource() throws {
        let scopes = applicationRoots.map { SmartDeleteWatchScope(url: $0, kind: .applications) }
            + trashRoots.map { SmartDeleteWatchScope(url: $0.url, kind: .trash) }
        let replacement = try eventSource(scopes)
        consumer?.cancel()
        events?.stop()
        events = replacement
        let epoch = generation
        consumer = Task { [weak self, changes = replacement.changes] in
            for await _ in changes {
                guard !Task.isCancelled else { return }
                await self?.receiveEvent(epoch: epoch)
            }
        }
    }

    private func receiveEvent(epoch: UUID) {
        guard generation == epoch else { return }
        requestScan()
    }

    private func requestScan(immediately: Bool = false) {
        guard events != nil else { return }
        dirty = true
        if !scanning { schedule(after: immediately ? .zero : debounce) }
    }

    private func schedule(after delay: Duration) {
        refreshTask?.cancel()
        let epoch = generation
        refreshTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) }
            catch { return }
            guard !Task.isCancelled else { return }
            await self?.scan(epoch: epoch)
        }
    }

    private func scheduleFollowup(_ next: SmartDeleteState, authorizationBlocked: Bool = false) {
        guard next.needsFollowup else { return }
        schedule(after: next.hasTentative && !authorizationBlocked ? tentativeRetry : proposalRecheck)
    }

    private func scan(epoch: UUID) async {
        guard generation == epoch, events != nil, !scanning else { return }
        scanning = true
        dirty = false
        var next = SmartDeleteState()
        var warning: String?
        var authorizationBlocked = false
        do {
            let initialRecord = try await journal.record()
            guard await confirmAuthorization(initialRecord, epoch: epoch) else { return }
            // An event can arrive during an existing shared scan. Start a
            // fresh observation after it instead of confirming a stale result.
            let snapshot = try await inventory.freshSnapshot()
            try Task.checkCancellation()
            guard generation == epoch else { return }
            // Approval can be revoked while the inventory scan is running.
            // Re-read it before opening even the approved Trash root itself.
            let beforeTrash = try await journal.record()
            guard await confirmAuthorization(beforeTrash, epoch: epoch) else { return }
            try Task.checkCancellation()
            guard generation == epoch else { return }
            let tracked = tracker.trackedApplications
            let trackedIDs = Set(tracked.compactMap(\.identity))
            let hints = trackedIDs.flatMap { nestedHints[$0] ?? [] }
            let complete = !snapshot.incomplete && snapshot.applications.allSatisfy(\.metadataComplete)
            let trash: [SmartDeleteTrashCopy]
            if complete {
                trash = try await Self.observeTrash(trashRoots, identities: trackedIDs, hints: hints)
            } else {
                trash = []
                warning = SmartDeleteMonitorError.incomplete.localizedDescription
            }
            // Never publish evidence under a revoked or unreadable approval.
            let record = try await journal.record()
            guard await confirmAuthorization(record, epoch: epoch) else { return }
            let protection = try await readProtection()
            let active = await registry.active()
            let earliest = tracked.map(\.discoveredAt).min() ?? .now
            let recent = await registry.operations(since: earliest)
            try Task.checkCancellation()
            guard generation == epoch else { return }
            authorizationBlocked = record.pending != nil
            if record.pending != nil { warning = "Resolve the interrupted Cleaner operation before reviewing SmartDelete." }
            var eligible = Set<ApplicationFileIdentity>()
            var suppressed = Set<ApplicationFileIdentity>()
            let copies = Dictionary(grouping: trash, by: \.identity)
            for target in tracked {
                guard let identity = target.identity, let matches = copies[identity], matches.count == 1,
                      let copy = matches.first else { continue }
                try Task.checkCancellation()
                if SmartDeleteEligibility.originatedInUpkima(target: target, trash: copy, record: record) || recent.contains(where: {
                    ($0.finishedAt ?? $0.startedAt) >= target.discoveredAt && SmartDeleteEligibility.operationMayBeRelated($0, target: target)
                }) {
                    suppressed.insert(identity)
                } else if !authorizationBlocked, complete, SmartDeleteEligibility.canPropose(target: target, trash: copy,
                                                                                             snapshot: snapshot, protection: protection,
                                                                                             activeOperation: active) {
                    eligible.insert(identity)
                }
            }
            let currentRoots = complete ? await inventory.observationRoots() : applicationRoots
            let publicationRecord = try await journal.record()
            guard await confirmAuthorization(publicationRecord, epoch: epoch) else { return }
            try Task.checkCancellation()
            guard generation == epoch else { return }
            if publicationRecord.pending != nil ||
                publicationRecord.preferences.protectedBundleIDs != record.preferences.protectedBundleIDs ||
                publicationRecord.preferences.protectedPaths != record.preferences.protectedPaths ||
                publicationRecord.preferences.protectRunningApps != record.preferences.protectRunningApps {
                authorizationBlocked = true
                warning = "Cleaner protection or recovery changed during observation. Pending proposals are suspended."
            }
            next = tracker.observe(snapshot: snapshot, trash: trash, trashComplete: complete && !authorizationBlocked,
                                   eligibleIdentities: eligible, suppressedIdentities: suppressed)
            if complete && !authorizationBlocked { baselineReady = true }
            // Only complete installed facts can replace ancestor hints. Keep
            // hints for vanished tracked copies until their episode is ended.
            if complete {
                for app in snapshot.applications {
                    guard let identity = app.identity, SmartDeleteEligibility.canTrack(app) else { continue }
                    let captured = SmartDeleteNestedTrashHint.capture(app, roots: currentRoots)
                    if !captured.isEmpty || nestedHints[identity] == nil { nestedHints[identity] = captured }
                }
                let remaining = Set(tracker.trackedApplications.compactMap(\.identity))
                nestedHints = nestedHints.filter { remaining.contains($0.key) }
                // A user-approved or optional application folder can become
                // available later. Expand the event scope, not the baseline.
                if Set(currentRoots.map(\.path)) != Set(applicationRoots.map(\.path)) {
                    let previous = applicationRoots
                    applicationRoots = currentRoots
                    do { try replaceEventSource() }
                    catch { applicationRoots = previous; throw error }
                }
            }
        } catch let error as SmartDeleteMonitorError where error == .invalidTrashRoot {
            guard generation == epoch else { return }
            invalidateTrashApprovals()
            await stopWithWarning(error.localizedDescription)
            return
        } catch {
            guard generation == epoch else { return }
            warning = (error as? LocalizedError)?.errorDescription ?? SmartDeleteMonitorError.incomplete.localizedDescription
            next = tracker.observe(snapshot: InstalledAppsSnapshot(applications: [], incomplete: true), trash: [],
                                   trashComplete: false, eligibleIdentities: [])
        }
        guard generation == epoch else { return }
        trackerState = next
        scanning = false
        refreshTask = nil
        if dirty { schedule(after: debounce) }
        else { scheduleFollowup(next, authorizationBlocked: authorizationBlocked) }
        await report(next, monitoring: baselineReady, warning: warning)
    }

    /// Directory enumeration can block on a volume. Keep the actor responsive
    /// to stop/configuration while its cancellable utility worker runs.
    private nonisolated static func observeTrash(_ roots: [SmartDeleteTrashRoot], identities: Set<ApplicationFileIdentity>,
                                                hints: [SmartDeleteNestedTrashHint]) async throws -> [SmartDeleteTrashCopy] {
        let worker = Task.detached(priority: .utility) {
            var copies: [SmartDeleteTrashCopy] = []
            for root in roots {
                try Task.checkCancellation()
                copies.append(contentsOf: try root.observe(trackedIdentities: identities, nestedHints: hints))
            }
            return copies
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    private static func matchesApprovals(_ current: [URL], _ observed: [URL]) -> Bool {
        current.allSatisfy { url in observed.contains { SmartDeleteTrashRoot.sameLocation(url, $0) } } &&
            observed.allSatisfy { url in current.contains { SmartDeleteTrashRoot.sameLocation(url, $0) } }
    }

    private func confirmAuthorization(_ record: ApplicationManagementRecord, epoch: UUID) async -> Bool {
        guard generation == epoch else { return false }
        guard record.preferences.smartDeleteEnabled else { await stop(); return false }
        guard Self.matchesApprovals(record.preferences.approvedTrashRoots, trashRoots.map(\.url)) else {
            await stopWithWarning("Trash approval changed. Enable monitoring with the current approved locations again.")
            return false
        }
        return true
    }

    private func report(_ next: SmartDeleteState, monitoring: Bool, warning: String? = nil) async {
        state = SmartDeleteMonitorState(proposals: next.proposals, newProposalIDs: next.newProposalIDs, monitoring: monitoring,
                                        warning: warning, revision: state.revision &+ 1)
        await publish(state)
    }
}
