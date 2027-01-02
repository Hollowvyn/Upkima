import Foundation
import RuleCore

private enum InitialInventory {
    case origins([String: FileOrigin])
    case files(WatchRoot.Inventory)
}

/// Machine sleep never counts as evidence a writer has finished.
/// Quiet time measures observed writes, independent of the user's wall clock.
/// One change restarts the wait. Repeated chunks need a longer quiet interval.
struct TransferWait {
    let seconds: Int
    let deadline: SuspendingClock.Instant
    private let changed: Bool

    init(at tick: SuspendingClock.Instant, empty: Bool, previous: TransferWait?) {
        changed = previous != nil
        seconds = previous?.changed == true ? 30 : (empty || changed ? 8 : 5)
        deadline = tick + .seconds(seconds)
    }
}

/// One subscription owns the state for one selected directory. Files move
/// from a pending observation to a stable observation on a later scan. Wall
/// time is only used by rule predicates, never to measure a quiet interval.
@MainActor
private final class Subscription {
    var root: WatchRoot
    let source: FileWatcher
    let includeExisting: Bool
    var consumer: Task<Void, Never>?
    private(set) var nextCheck: SuspendingClock.Instant?
    private var pending: [String: TransferWait] = [:]
    private var markers: Set<String> = []
    private(set) var health = WatchHealth()

    func checking() { health.scanningSince = Date() }

    func checked(since start: ContinuousClock.Instant) {
        let duration = start.duration(to: .now).components
        health.lastMilliseconds = Int(duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000)
        health.lastCheck = Date()
        health.scanningSince = nil
        health.scans += 1
        health.settling = pending.count
        health.transfers = markers.count
    }

    var waiting: [String: Int] { pending.mapValues(\.seconds) }
    private var observations: [String: Snapshot] = [:]
    private var temporarilyUnreadable: Set<String> = []
    private var protectedFiles: [String: FileOrigin] = [:]
    var readsOpened: Bool { evaluation.needsLastOpened }
    var readsArrival: Bool { evaluation.needsArrivalEvidence }
    var skippable: [String: FileOrigin] { evaluation.ranking ? [:] : protectedFiles }
    private var failures: [String: Snapshot] = [:]
    private var evaluation: TimeEvaluation
    private var replay = false
    private let id: UUID
    private(set) var revision = 0
    private(set) var staleResumptions: Set<String> = []
    // Busy startup entries have no comparable snapshot yet. They get one
    // identity check when they first become readable, before settling.
    private var awaitingVerification: [String: Snapshot] = [:]

    init(folder: WatchedFolder, root: WatchRoot, source: FileWatcher, includeExisting: Bool,
         exclusions: [WatchExclusion], restoring: WatchBaseline?, resuming: [String: Snapshot],
         initial: InitialInventory) {
        self.root = root
        self.source = source
        self.includeExisting = includeExisting
        id = folder.id
        evaluation = TimeEvaluation(folder.rules)
        let inventory: WatchRoot.Inventory
        switch initial {
        case .origins(let files):
            protectedFiles = files
            return
        case .files(let files):
            inventory = files
        }
        for (name, recorded) in resuming {
            if !inventory.present.contains(name) || inventory.ready[name].map({ $0 != recorded }) == true {
                staleResumptions.insert(name)
            } else if inventory.ready[name] == nil, !includeExisting,
                      restoring?.applies(to: id, stamp: root.stamp) != true {
                awaitingVerification[name] = recorded
            }
        }
        for item in exclusions where item.folderID == id {
            if item.restored || item.renamed == true { protectedFiles[item.filename] = FileOrigin(item.fingerprint) }
            else { failures[item.filename] = item.fingerprint }
        }
        if !includeExisting {
            let valid = restoring?.applies(to: id, stamp: root.stamp) == true
            for (name, file) in inventory.ready {
                // A restored or failed arrival keeps the exclusion established by
                // the journal. A queued arrival must still be the same snapshot.
                if protectedFiles[name] == FileOrigin(file) || failures[name]?.unchanged(as: file) == true { continue }
                if resuming[name] == file || (valid && restoring?.contains(name, file) != true) { continue }
                // A pre-existing identity is protected even after in-place edits.
                protectedFiles[name] = FileOrigin(file)
            }
        }
        _ = inspect(inventory, now: Date())
    }

    deinit {
        consumer?.cancel()
    }

    var catchUp: [String: Snapshot] {
        guard !includeExisting else { return [:] }
        return observations.filter { !isExcluded($0.key) }
    }

    func takeStaleResumptions() -> Set<String> {
        defer { staleResumptions.removeAll() }
        return staleResumptions
    }

    func delivery(_ names: Set<String>) -> [String: Snapshot] {
        var delivered: [String: Snapshot] = [:]
        delivered.reserveCapacity(names.count)
        for name in names where !isExcluded(name) && pending[name] == nil {
            delivered[name] = observations[name]
        }
        return delivered
    }

    func checkpoint(omitting queued: Set<String>) -> WatchBaseline {
        // Undo takes effect synchronously. A scan may still be pending when
        // the app quits, so use the identity captured during the restoration.
        var skip = protectedFiles
        for (name, entry) in observations where !isExcluded(name) {
            if pending[name] == nil && !replay && !queued.contains(name) && !evaluation.awaitsChange(name) {
                skip[name] = FileOrigin(entry)
            }
        }
        return WatchBaseline(folderID: id, stamp: root.stamp, protected: skip)
    }

    private func requestScan(_ request: ScanRequest = .full) {
        // An operation may have finished during the asynchronous enumeration.
        // Never merge a pre-operation result into the post-operation state.
        revision &+= 1
        source.signals.send(request)
    }

    func updateRules(_ rules: [Rule]) {
        root.updateRules(rules)
        evaluation = TimeEvaluation(rules)
        failures.removeAll()
        replay = true
        requestScan()
    }

    func remove(_ names: Set<String>) {
        temporarilyUnreadable.subtract(names)
        for name in names {
            observations[name] = nil
            pending[name] = nil
            protectedFiles[name] = nil
            failures[name] = nil
        }
        requestScan(.items(names))
    }

    func protect(_ names: Set<String>, restored: Bool) throws {
        for name in names {
            let file = try root.current(name, includeBusy: true)
            protectedFiles[name] = restored ? file.map(FileOrigin.init) : nil
            failures[name] = restored ? nil : file
            if restored {
                observations[name] = nil
                pending[name] = nil
            }
        }
        requestScan(.items(names))
    }

    private func isExcluded(_ name: String) -> Bool {
        protectedFiles[name] != nil || failures[name] != nil
    }

    func isCurrent(_ name: String) -> Bool {
        guard !isExcluded(name), let entry = observations[name], pending[name] == nil else { return false }
        return (try? root.current(name)) == entry
    }

    func isCurrent(_ plan: Plan) -> Bool {
        let source = plan.displaySource
        guard !isExcluded(source), pending[source] == nil,
              observations[source] == plan.original else { return false }
        // Ranking is over the whole directory, including names that do not
        // themselves qualify for automatic filing. An unseen or changing
        // peer may not displace a previously retained file.
        for (name, expected) in plan.retained {
            guard pending[plan.sourcePrefix + name] == nil, observations[plan.sourcePrefix + name] == expected else { return false }
        }
        return (try? root.verifies(plan)) == true
    }

    func nextRequest() -> ScanRequest? {
        guard let request = source.signals.take() else { return nil }
        // Date transitions and keep-newest decisions can affect other files.
        return replay || evaluation.needsStableFiles ? .full : request
    }

    func reconcileAfterWake() {
        // Discard a read begun before sleep. Keep pending observations,
        // deadlines and exclusions until the new full inventory arrives.
        revision &+= 1
        wake(at: .now, reconcile: true)
    }

    func wake(at tick: SuspendingClock.Instant, reconcile: Bool) {
        if reconcile {
            nextCheck = nil
            source.signals.send(.full)
        } else if let nextCheck, nextCheck <= tick {
            self.nextCheck = nil
            if evaluation.needsStableFiles {
                source.signals.send(.full)
                return
            }
            var due = Set<String>()
            for (name, wait) in pending where wait.deadline <= tick {
                guard due.count < ScanRequest.limit else {
                    source.signals.send(.full)
                    return
                }
                due.insert(name)
            }
            if !due.isEmpty { source.signals.send(.items(due)) }
        }
    }

    func inspect(_ inventory: WatchRoot.Inventory, now: Date) -> Set<String> {
        switch inventory.request {
        case .full: markers = inventory.markers
        case .items(let names):
            markers.subtract(names)
            markers.formUnion(inventory.markers)
        }
        let files = inventory.ready
        let tick = SuspendingClock.now
        var fresh = Set<String>()
        var stable: [String: Snapshot] = [:]
        var peerSettled = false

        // A partial inventory says nothing about other paths. A busy file
        // remains present and must keep its baseline or undo protection.
        switch inventory.request {
        case .full:
            for name in protectedFiles.keys where !inventory.present.contains(name) { protectedFiles[name] = nil }
            for name in failures.keys where !inventory.present.contains(name) { failures[name] = nil }
            for name in observations.keys where files[name] == nil { clearObservation(name, present: inventory.present) }
            for name in temporarilyUnreadable.subtracting(inventory.present) {
                clearObservation(name, present: inventory.present)
            }
        case .items(let names):
            for name in names where files[name] == nil {
                if !inventory.present.contains(name) {
                    protectedFiles[name] = nil
                    failures[name] = nil
                }
                clearObservation(name, present: inventory.present)
            }
        }

        for name in awaitingVerification.keys where !inventory.present.contains(name) {
            if case .items(let requested) = inventory.request, !requested.contains(name) { continue }
            awaitingVerification.removeValue(forKey: name)
            staleResumptions.insert(name)
        }
        for (name, file) in files {
            temporarilyUnreadable.remove(name)
            if let recorded = awaitingVerification.removeValue(forKey: name), recorded != file {
                protectedFiles[name] = FileOrigin(file)
                staleResumptions.insert(name)
            }
            if let previous = protectedFiles[name], previous != FileOrigin(file) { protectedFiles[name] = nil }
            if failures[name]?.unchanged(as: file) == false { failures[name] = nil }
            // A protected baseline already holds the identity. Only ranked
            // peers need a second observation before they can displace a file.
            if protectedFiles[name] != nil && !evaluation.canRank(name) {
                observations[name] = nil
                pending[name] = nil
                continue
            }
            if observations[name] != file {
                let previous = observations[name]?.sameFile(as: file) == true ? pending[name] : nil
                observations[name] = file
                pending[name] = TransferWait(at: tick, empty: file.size == 0, previous: previous)
                continue
            }
            var arrived = false
            if let wait = pending[name] {
                guard wait.deadline <= tick else { continue }
                pending[name] = nil
                arrived = true
            }
            if isExcluded(name) {
                if arrived && evaluation.canRank(name) { peerSettled = true }
            } else {
                if evaluation.needsStableFiles { stable[name] = file }
                if arrived || replay { fresh.insert(name) }
            }
        }
        nextCheck = pending.values.lazy.map(\.deadline).min()
        replay = false
        if peerSettled { fresh.formUnion(stable.keys.filter(evaluation.canRank)) }
        return evaluation.ready(fresh, among: stable, now: now)
    }

    private func clearObservation(_ name: String, present: Set<String>) {
        let observed = observations.removeValue(forKey: name) != nil
        pending[name] = nil
        if present.contains(name) {
            if observed { temporarilyUnreadable.insert(name) }
        } else {
            let wasUnreadable = temporarilyUnreadable.remove(name) != nil
            if observed || wasUnreadable { staleResumptions.insert(name) }
        }
    }
}

/// A shared reconciliation tick can make many folders due together. Only one
/// full inventory needs to be constructed at a time, off the main actor.
private actor InventoryReader {
    func initial(_ root: WatchRoot, originsOnly: Bool, readArrival: Bool, readOpened: Bool) throws -> InitialInventory {
        try Task.checkCancellation()
        if originsOnly { return .origins(try root.initialOrigins()) }
        return .files(try root.inventory(readArrival: readArrival, readOpened: readOpened))
    }

    nonisolated func read(_ root: WatchRoot, _ request: ScanRequest,
                          skipping protected: [String: FileOrigin], readArrival: Bool, readOpened: Bool) async throws -> WatchRoot.Inventory {
        try Task.checkCancellation()
        if case .items = request { return try root.inventory(request, readArrival: readArrival, readOpened: readOpened) }
        return try await fullInventory(root, skipping: protected, readArrival: readArrival, readOpened: readOpened)
    }

    private func fullInventory(_ root: WatchRoot, skipping protected: [String: FileOrigin], readArrival: Bool, readOpened: Bool) throws -> WatchRoot.Inventory {
        try Task.checkCancellation()
        return try root.inventory(skipping: protected, readArrival: readArrival, readOpened: readOpened)
    }
}

@MainActor
public final class ArrivalWatcher {
    package func health(_ id: UUID) -> WatchHealth? { active[id]?.health }

    private var active: [UUID: Subscription] = [:]
    private var starting: [UUID: UUID] = [:]
    private let reader = InventoryReader()
    private var recovery: SuspendingClock.Instant?
    private var scheduled: SuspendingClock.Instant?
    private var alarm: Task<Void, Never>?
    private let clock: @MainActor @Sendable () -> Date
    private let reconciliationInterval: Duration
    private let userProtectedDirectories: @Sendable () throws -> [String]
    private let onArrival: @MainActor @Sendable (UUID, Set<String>) -> Void
    private let onInvalidation: @MainActor @Sendable (UUID, Set<String>) -> Void
    private let onIssue: @MainActor @Sendable (UUID, String) -> Void

    public init(now: @escaping @MainActor @Sendable () -> Date = { Date() },
                reconciliationInterval: Duration = .seconds(60),
                userProtectedDirectories: @escaping @Sendable () throws -> [String] = { [] },
                onInvalidation: @escaping @MainActor @Sendable (UUID, Set<String>) -> Void = { _, _ in },
                onArrival: @escaping @MainActor @Sendable (UUID, Set<String>) -> Void,
                onIssue: @escaping @MainActor @Sendable (UUID, String) -> Void) {
        clock = now
        self.reconciliationInterval = max(reconciliationInterval, .milliseconds(50))
        self.userProtectedDirectories = userProtectedDirectories
        self.onArrival = onArrival
        self.onInvalidation = onInvalidation
        self.onIssue = onIssue
    }

    package func start(_ folder: WatchedFolder, includingExisting: Bool = false,
                       excluding: [WatchExclusion] = [], restoring: WatchBaseline? = nil,
                       resuming: [String: Snapshot] = [:]) async throws {
        let id = folder.id
        stop(id)
        let token = UUID()
        starting[id] = token
        defer { if starting[id] == token { starting[id] = nil } }

        let root = try WatchRoot(folder: folder, userProtectedDirectories: userProtectedDirectories)
        let source = try FileWatcher(path: folder.path, recursive: folder.recursionDepth != nil)
        let baselineOnly = !includingExisting && excluding.isEmpty && restoring == nil && resuming.isEmpty
            && !TimeEvaluation(folder.rules).ranking
        let evaluation = TimeEvaluation(folder.rules)
        let started = ContinuousClock.now
        let initial = try await reader.initial(root, originsOnly: baselineOnly, readArrival: evaluation.needsArrivalEvidence,
                                               readOpened: evaluation.needsLastOpened)
        try Task.checkCancellation()
        guard starting[id] == token else { throw CancellationError() }

        let watch = Subscription(folder: folder, root: root, source: source, includeExisting: includingExisting,
                                 exclusions: excluding, restoring: restoring, resuming: resuming, initial: initial)
        watch.checked(since: started)
        active[id] = watch
        reschedule()
        watch.consumer = Task { [weak self, weak watch, reader, changes = source.signals.changes] in
            for await _ in changes {
                guard let version = watch?.revision, let root = watch?.root, !Task.isCancelled else { break }
                guard let request = watch?.nextRequest() else { continue }
                do {
                    let start = ContinuousClock.now
                    watch?.checking()
                    let files = try await reader.read(root, request, skipping: watch?.skippable ?? [:], readArrival: watch?.readsArrival ?? false,
                                                      readOpened: watch?.readsOpened ?? false)
                    guard let self, let watch, !Task.isCancelled else { break }
                    guard watch.revision == version else {
                        // A mutation invalidated this batch. Include its paths
                        // in recovery even if the newer request is incremental.
                        watch.source.signals.send(.full)
                        continue
                    }
                    let due = watch.inspect(files, now: self.clock())
                    watch.checked(since: start)
                    self.reschedule()
                    let stale = watch.takeStaleResumptions()
                    if !stale.isEmpty { self.onInvalidation(id, stale) }
                    if !due.isEmpty { self.onArrival(id, due) }
                } catch {
                    if !Task.isCancelled, watch != nil { self?.fail(id, error) }
                    break
                }
            }
        }
    }

    deinit { alarm?.cancel() }

    package func reconcileAfterWake() {
        for watch in active.values { watch.reconcileAfterWake() }
        recovery = nil
        reschedule()
    }

    // One cancellable sleep covers every subscription, including the
    // one-minute safety check. No timer survives the last stop.
    private func reschedule() {
        guard !active.isEmpty else {
            alarm?.cancel()
            alarm = nil
            scheduled = nil
            recovery = nil
            return
        }
        let periodic = recovery ?? (.now + reconciliationInterval)
        recovery = periodic
        let deadline = min(periodic, active.values.lazy.compactMap(\.nextCheck).min() ?? periodic)
        guard deadline != scheduled else { return }
        scheduled = deadline
        alarm?.cancel()
        alarm = Task { [weak self] in
            do { try await Task.sleep(until: deadline, tolerance: .milliseconds(25), clock: .suspending) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            let now = SuspendingClock.now
            self.scheduled = nil
            let reconcile = now >= periodic
            if reconcile { self.recovery = now + self.reconciliationInterval }
            for watch in self.active.values { watch.wake(at: now, reconcile: reconcile) }
            self.reschedule()
        }
    }

    /// Snapshot of startup catch-up candidates. Read immediately after start
    /// so the durable queue can commit them before consuming the checkpoint.
    package func catchUp(folderID: UUID) -> [String: Snapshot] {
        active[folderID]?.catchUp ?? [:]
    }

    /// Present but unreadable or busy names are retained until they can be checked.
    package func staleResumptions(folderID: UUID) -> Set<String> {
        active[folderID]?.takeStaleResumptions() ?? []
    }

    /// Read during the arrival callback, before another observation can replace it.
    package func delivery(folderID: UUID, names: Set<String>) -> [String: Snapshot] {
        active[folderID]?.delivery(names) ?? [:]
    }

    public func checkpoint(folderID: UUID, excluding queued: Set<String> = []) -> WatchBaseline? {
        guard let watch = active[folderID], !watch.includeExisting else { return nil }
        return watch.checkpoint(omitting: queued)
    }

    public func updateRules(_ folder: WatchedFolder) {
        active[folder.id]?.updateRules(folder.rules)
    }

    package func pendingTransfers(in id: UUID) -> [String: Int] {
        active[id]?.waiting ?? [:]
    }

    public func isCurrent(_ plan: Plan) -> Bool {
        active[plan.folderID]?.isCurrent(plan) == true
    }

    public func isCurrent(folderID: UUID, filename: String) -> Bool {
        active[folderID]?.isCurrent(filename) == true
    }

    public func didMove(folderID: UUID, names: Set<String>) {
        if !names.isEmpty { active[folderID]?.remove(names) }
    }

    public func didFail(folderID: UUID, names: Set<String>) {
        protect(folderID, names, restored: false)
    }

    public func didRestore(folderID: UUID, names: Set<String>) {
        protect(folderID, names, restored: true)
    }

    private func protect(_ id: UUID, _ names: Set<String>, restored: Bool) {
        guard !names.isEmpty else { return }
        do { try active[id]?.protect(names, restored: restored) }
        catch { fail(id, error) }
    }

    private func fail(_ id: UUID, _ error: Error) {
        // The owner can checkpoint pending arrivals before a disconnected
        // subscription is torn down.
        onIssue(id, error.localizedDescription)
        stop(id)
    }

    public func stop(_ id: UUID) {
        starting[id] = nil
        active.removeValue(forKey: id)?.consumer?.cancel()
        reschedule()
    }
}
