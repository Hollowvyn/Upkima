import Foundation

/// One subscription owns the state for one selected directory. Files move
/// from a pending observation to a stable observation on a later scan. Wall
/// time is only used by rule predicates, never to measure a quiet interval.
@MainActor
private final class Subscription {
    struct Observation {
        let file: Snapshot
        var deadline: ContinuousClock.Instant?
    }

    let root: WatchRoot
    let signals: FileWatcher
    let includeExisting: Bool
    var consumer: Task<Void, Never>?
    private var alarm: Task<Void, Never>?
    private var scheduled: ContinuousClock.Instant?
    private var observations: [String: Observation] = [:]
    private var exclusions: [String: WatchExclusion] = [:]
    private var evaluation: TimeEvaluation
    private var replay = false
    private let id: UUID
    private(set) var revision = 0

    init(folder: WatchedFolder, root: WatchRoot, signals: FileWatcher, includeExisting: Bool,
         exclusions: [WatchExclusion], restoring: WatchBaseline?, initial: WatchRoot.Inventory) {
        self.root = root
        self.signals = signals
        self.includeExisting = includeExisting
        id = folder.id
        evaluation = TimeEvaluation(folder.rules)
        for item in exclusions where item.folderID == id {
            self.exclusions[item.filename] = item
        }
        if !includeExisting {
            let valid = restoring?.applies(to: id, stamp: root.stamp) == true
            for (name, file) in initial.ready {
                if valid && restoring?.contains(name, file) != true { continue }
                // A pre-existing identity is protected even after in-place
                // edits, just like a file the user has explicitly restored.
                if self.exclusions[name]?.matches(file) != true {
                    self.exclusions[name] = WatchExclusion(folderID: id, filename: name,
                                                          restored: true, fingerprint: file)
                }
            }
        }
        _ = inspect(initial, now: Date())
    }

    deinit {
        consumer?.cancel()
        alarm?.cancel()
    }

    func checkpoint(omitting queued: Set<String>) -> WatchBaseline {
        // Undo takes effect synchronously. A scan may still be pending when
        // the app quits, so use the identity captured during the restoration.
        var skip = exclusions.compactMapValues { $0.restored ? $0.fingerprint : nil }
        for (name, entry) in observations where exclusions[name] == nil {
            if entry.deadline == nil && !replay && !queued.contains(name) && !evaluation.awaitsChange(name) {
                skip[name] = entry.file
            }
        }
        return WatchBaseline(folderID: id, stamp: root.stamp, observed: skip)
    }

    private func requestScan() {
        // An operation may have finished during the asynchronous enumeration.
        // Never merge a pre-operation result into the post-operation state.
        revision &+= 1
        signals.rescan()
    }

    func refresh(rules: [Rule]? = nil) {
        if let rules { evaluation = TimeEvaluation(rules) }
        if rules != nil || includeExisting {
            exclusions = exclusions.filter { $0.value.restored }
            replay = true
        }
        requestScan()
    }

    func remove(_ names: Set<String>) {
        for name in names {
            observations[name] = nil
            exclusions[name] = nil
        }
        requestScan()
    }

    func protect(_ names: Set<String>, restored: Bool) throws {
        for name in names {
            let file = try root.current(name, includeBusy: true)
            exclusions[name] = file.map {
                WatchExclusion(folderID: id, filename: name, restored: restored, fingerprint: $0)
            }
            if restored { observations[name] = nil }
        }
        requestScan()
    }

    func isCurrent(_ name: String) -> Bool {
        guard exclusions[name] == nil, let entry = observations[name], entry.deadline == nil else { return false }
        return (try? root.current(name)) == entry.file
    }

    func isCurrent(_ plan: Plan) -> Bool {
        let source = plan.source.lastPathComponent
        guard exclusions[source] == nil, let entry = observations[source],
              entry.deadline == nil, entry.file == plan.original else { return false }
        // Ranking is over the whole directory, including names that do not
        // themselves qualify for automatic filing. An unseen or changing
        // peer may not displace a previously retained file.
        for (name, expected) in plan.retained {
            guard let peer = observations[name], peer.deadline == nil, peer.file == expected else { return false }
        }
        return (try? root.verifies(plan)) == true
    }

    func inspect(_ inventory: WatchRoot.Inventory, now: Date) -> Set<String> {
        let files = inventory.ready
        let tick = ContinuousClock.now
        var next: ContinuousClock.Instant?
        var fresh = Set<String>()
        var stable: [String: Snapshot] = [:]
        var peerSettled = false

        // A transfer sidecar can temporarily make an existing file ineligible.
        // Only forget an exclusion when the name actually leaves the folder.
        for name in exclusions.keys where !inventory.present.contains(name) {
            exclusions[name] = nil
        }
        for name in observations.keys where files[name] == nil {
            observations[name] = nil
        }
        for (name, file) in files {
            if exclusions[name]?.matches(file) == false { exclusions[name] = nil }
            let protected = exclusions[name] != nil
            var arrived = false
            if observations[name]?.file != file {
                let deadline = tick + .milliseconds(1500)
                observations[name] = Observation(file: file, deadline: deadline)
            }
            if let deadline = observations[name]?.deadline {
                if deadline > tick {
                    // Keep the deadline in case the rules change. Protected
                    // files only need a wakeup if they can displace a peer.
                    if !protected || evaluation.canRank(name) {
                        next = min(next ?? deadline, deadline)
                    }
                    continue
                }
                observations[name]?.deadline = nil
                arrived = true
            }
            if protected {
                if arrived && evaluation.canRank(name) { peerSettled = true }
            } else {
                if evaluation.needsStableFiles { stable[name] = file }
                if arrived || replay { fresh.insert(name) }
            }
        }
        schedule(next)
        replay = false
        if peerSettled { fresh.formUnion(stable.keys.filter(evaluation.canRank)) }
        return evaluation.ready(fresh, among: stable, now: now)
    }

    private func schedule(_ deadline: ContinuousClock.Instant?) {
        guard scheduled != deadline else { return }
        scheduled = deadline
        alarm?.cancel()
        guard let deadline else { return }
        alarm = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.signals.rescan()
        }
    }
}

@MainActor
public final class ArrivalWatcher {
    private var active: [UUID: Subscription] = [:]
    private var starting: [UUID: UUID] = [:]
    private let clock: @MainActor @Sendable () -> Date
    private let reconciliationInterval: Duration
    private let onArrival: @MainActor @Sendable (UUID, Set<String>) -> Void
    private let onIssue: @MainActor @Sendable (UUID, String) -> Void

    public init(now: @escaping @MainActor @Sendable () -> Date = { Date() },
                reconciliationInterval: Duration = .seconds(60),
                onArrival: @escaping @MainActor @Sendable (UUID, Set<String>) -> Void,
                onIssue: @escaping @MainActor @Sendable (UUID, String) -> Void) {
        clock = now
        self.reconciliationInterval = reconciliationInterval
        self.onArrival = onArrival
        self.onIssue = onIssue
    }

    public func start(_ folder: WatchedFolder, includingExisting: Bool = false,
                      excluding: [WatchExclusion] = [], restoring: WatchBaseline? = nil) async throws {
        let id = folder.id
        stop(id)
        let token = UUID()
        starting[id] = token
        defer { if starting[id] == token { starting[id] = nil } }

        let root = try WatchRoot(folder: folder)
        let signals = try FileWatcher(path: folder.path, reconciliationInterval: reconciliationInterval)
        let initial = try await Self.read(root)
        try Task.checkCancellation()
        guard starting[id] == token else { throw CancellationError() }

        let watch = Subscription(folder: folder, root: root, signals: signals, includeExisting: includingExisting,
                                 exclusions: excluding, restoring: restoring, initial: initial)
        active[id] = watch
        watch.consumer = Task { [weak self, weak watch, changes = signals.changes] in
            for await _ in changes {
                guard let version = watch?.revision, !Task.isCancelled else { break }
                do {
                    let files = try await Self.read(root)
                    guard let self, let watch, !Task.isCancelled else { break }
                    guard watch.revision == version else { continue }
                    let due = watch.inspect(files, now: self.clock())
                    if !due.isEmpty { self.onArrival(id, due) }
                } catch {
                    if !Task.isCancelled, watch != nil { self?.fail(id, error) }
                    break
                }
            }
        }
    }

    nonisolated private static func read(_ root: WatchRoot) async throws -> WatchRoot.Inventory {
        try root.inventory()
    }

    public func checkpoint(folderID: UUID, excluding queued: Set<String> = []) -> WatchBaseline? {
        guard let watch = active[folderID], !watch.includeExisting else { return nil }
        return watch.checkpoint(omitting: queued)
    }

    public func rescan(folderID: UUID) {
        active[folderID]?.refresh()
    }

    public func updateRules(_ folder: WatchedFolder) {
        active[folder.id]?.refresh(rules: folder.rules)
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
        stop(id)
        onIssue(id, error.localizedDescription)
    }

    public func stop(_ id: UUID) {
        starting[id] = nil
        active.removeValue(forKey: id)?.consumer?.cancel()
    }
}
