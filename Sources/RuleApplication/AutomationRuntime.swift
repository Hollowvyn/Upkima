import Foundation
import Observation
import RuleCore

@MainActor
package protocol FolderObserving: AnyObject {
    func start(_ folder: WatchedFolder, includingExisting: Bool, excluding: [WatchExclusion],
               restoring: WatchBaseline?, resuming: [String: Snapshot]) async throws
    func staleResumptions(folderID: UUID) -> Set<String>
    func catchUp(folderID: UUID) -> [String: Snapshot]
    func delivery(folderID: UUID, names: Set<String>) -> [String: Snapshot]
    func health(_ id: UUID) -> WatchHealth?
    func pendingTransfers(in id: UUID) -> [String: Int]
    func isCurrent(_ plan: Plan) -> Bool
    func checkpoint(folderID: UUID, excluding queued: Set<String>) -> WatchBaseline?
    func updateRules(_ folder: WatchedFolder)
    func didRestore(folderID: UUID, names: Set<String>)
    func didMove(folderID: UUID, names: Set<String>)
    func didFail(folderID: UUID, names: Set<String>)
    func reconcileAfterWake()
    func stop(_ id: UUID)
}

extension FolderObserving {
    package func reconcileAfterWake() {}
    package func health(_ id: UUID) -> WatchHealth? { nil }
}

package struct EditSession: Equatable, Sendable {
    package let id = UUID()
    package let folder: WatchedFolder
    package let revision: UInt64
}

@MainActor
package final class RuleService {
    private let repository: FolderRepository
    private let protectedPath: String

    package init(repository: FolderRepository, protectedPath: String) {
        self.repository = repository
        self.protectedPath = protectedPath
    }

    package func commit(_ proposal: Configuration, replacing previous: Configuration) throws {
        try proposal.validateRoutes(protectedPath: protectedPath)
        try proposal.validateProtectedLocations(replacing: previous)
        try repository.commit(proposal, replacing: previous)
    }

    package func save(_ rule: Rule, session: EditSession, current: Configuration,
                      approve: (WatchedFolder) -> Bool) throws -> Configuration {
        guard try repository.revision(session.folder.id) == session.revision, let index = current.folders.firstIndex(of: session.folder) else {
            throw StorageError("This folder changed while you were editing. Review its rules.")
        }
        try Engine.validate(rule)
        var proposal = current
        rule.place(in: &proposal.folders[index].rules)
        return try changeRules(in: proposal, at: index, replacing: current, approve: approve)
    }

    package func changeRules(in proposed: Configuration, at index: Int, replacing current: Configuration,
                             approve: (WatchedFolder) -> Bool) throws -> Configuration {
        var proposal = proposed
        let edited = proposal.folders[index]
        if !edited.rules.contains(where: { $0.enabled && $0.ignore != true }) {
            proposal.folders[index].watching = false
        } else if edited.watching, edited.rules != current.folders[index].rules, !approve(edited) {
            throw StorageError("No changes saved. Pause automatic moves to review Trash rules first.")
        }
        try commit(proposal, replacing: current)
        return proposal
    }
}

/// One instance per open store. The main actor serializes control messages
/// with the event source. Planning and journaled file effects run outside
/// the UI actor. The store serializes all durable state transitions.
@MainActor @Observable
package final class AutomationRuntime {
    package enum Event {
        case changed(UUID, [Activity])
        case retrying(UUID, Int)
        case unavailable(UUID, String)
        case recovery(String)
    }

    package private(set) var active: Set<UUID> = []
    package private(set) var waiting: Set<UUID> = []
    package private(set) var issues: [UUID: String] = [:]
    package private(set) var executing: UUID?
    package private(set) var manual: UUID?
    @ObservationIgnored private let repository: FolderRepository
    @ObservationIgnored private let coordinator: FileCoordinator
    @ObservationIgnored private let watcher: any FolderObserving
    @ObservationIgnored private let report: (Event) -> Void
    @ObservationIgnored private var lastHealth: [UUID: WatchHealth] = [:]
    @ObservationIgnored private var holds: [UUID: EditSession] = [:]
    @ObservationIgnored private var inFlight: [UUID: Int] = [:]
    @ObservationIgnored private var ready: [UUID: Set<String>] = [:]
    @ObservationIgnored private var order: [UUID] = []
    @ObservationIgnored private var consumer: Task<Void, Never>?
    @ObservationIgnored private var retries: [UUID: [String: Date]] = [:]
    @ObservationIgnored private var planningFailures: [UUID: Int] = [:]
    @ObservationIgnored private var retryAlarm: Task<Void, Never>?
    @ObservationIgnored private var archiveFolders: Set<UUID> = []
    @ObservationIgnored private var archiveDue: Set<UUID> = []
    @ObservationIgnored private var archiveAlarm: Task<Void, Never>?
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var finishing = false
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var pendingIssue: (id: UUID, message: String)?

    package init(repository: FolderRepository, coordinator: FileCoordinator,
                 watcher: any FolderObserving, report: @escaping (Event) -> Void) {
        self.repository = repository
        self.coordinator = coordinator
        self.watcher = watcher
        self.report = report
    }

    package func beginEdit(_ folder: WatchedFolder) throws -> EditSession {
        if let held = holds[folder.id] { return held }
        let session = EditSession(folder: folder, revision: try repository.revision(folder.id))
        holds[folder.id] = session
        return session
    }

    package func waitForBoundary(in id: UUID) async {
        guard executing == id else { return }
        await waitForCurrentFile()
    }

    package func waitForCurrentFile() async {
        guard executing != nil else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    package func endEdit(_ session: EditSession) {
        guard holds[session.folder.id]?.id == session.id else { return }
        holds.removeValue(forKey: session.folder.id)
        schedule()
    }

    package func start(_ folder: WatchedFolder, checkpoint: WatchBaseline? = nil,
                       activating: Bool = false) async throws {
        let id = folder.id
        let exclusions = try coordinator.exclusions(for: folder)
        let resuming = activating ? [:] : try repository.pending(in: id)
        try await watcher.start(folder, includingExisting: folder.includeExisting == true,
                                excluding: exclusions, restoring: checkpoint, resuming: resuming)
        do {
            guard !stopped else { throw CancellationError() }
            let stale = watcher.staleResumptions(folderID: id)
            if checkpoint != nil || !stale.isEmpty {
                let fresh = checkpoint == nil ? [:] : watcher.catchUp(folderID: id)
                try repository.admit(fresh, in: folder, consuming: checkpoint, removing: stale)
            }
            lastHealth[id] = nil
            waiting.remove(id)
            active.insert(id)
            issues[id] = nil
            if !activating { updateArchiveSchedule(folder) }
        } catch {
            watcher.stop(id)
            throw error
        }
    }

    package func waitForVolume(_ id: UUID) {
        guard !stopped, !waiting.contains(id) else { return }
        do {
            if let checkpoint = watcher.checkpoint(folderID: id, excluding: Set(try repository.pending(in: id).keys)) {
                try repository.saveWaitingCheckpoint(checkpoint)
            }
            stop(id)
            waiting.insert(id)
            issues[id] = "Waiting for the original drive. Auto-Move will resume when the same folder returns."
        } catch { failStore(error) }
    }

    package func stop(_ id: UUID) {
        if let sample = health(id) { lastHealth[id] = sample }
        waiting.remove(id)
        watcher.stop(id)
        active.remove(id)
        ready[id] = nil
        inFlight[id] = nil
        retries[id] = nil
        planningFailures[id] = nil
        scheduleRetries()
        order.removeAll { $0 == id }
        issues[id] = nil
        archiveFolders.remove(id)
        archiveDue.remove(id)
        scheduleArchiveAlarm()
    }

    package func shutdown() {
        stopped = true
        pendingIssue = nil
        consumer?.cancel()
        archiveAlarm?.cancel()
        archiveAlarm = nil
        for id in active.union(waiting) { stop(id) }
    }

    package func didSave(_ folder: WatchedFolder) {
        if !folder.watching { stop(folder.id) }
        else {
            planningFailures[folder.id] = nil
            retries[folder.id] = nil
            scheduleRetries()
            watcher.updateRules(folder)
            updateArchiveSchedule(folder)
        }
    }

    package func didActivate(_ folder: WatchedFolder) {
        updateArchiveSchedule(folder)
    }

    private func updateArchiveSchedule(_ folder: WatchedFolder) {
        guard active.contains(folder.id) else { return }
        if folder.archiveRetentionDays != nil {
            archiveFolders.insert(folder.id)
            archiveDue.insert(folder.id)
        } else {
            archiveFolders.remove(folder.id)
            archiveDue.remove(folder.id)
        }
        scheduleArchiveAlarm()
        schedule()
    }

    /// One clock for all enabled archive policies. Continuous time advances
    /// across sleep, and a fresh watch always reviews after restart.
    private func scheduleArchiveAlarm() {
        guard !stopped, !archiveFolders.isEmpty else {
            archiveAlarm?.cancel()
            archiveAlarm = nil
            return
        }
        guard archiveAlarm == nil else { return }
        archiveAlarm = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(86_400), tolerance: .seconds(60), clock: .continuous) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            self.archiveAlarm = nil
            self.archiveDue.formUnion(self.archiveFolders)
            self.schedule()
            self.scheduleArchiveAlarm()
        }
    }

    package func health(_ id: UUID) -> WatchHealth? {
        guard active.contains(id) || issues[id] != nil else { return nil }
        var result = watcher.health(id) ?? lastHealth[id] ?? WatchHealth()
        result.disconnected = waiting.contains(id)
        result.stopped = !active.contains(id)
        if !result.stopped {
            result.queued = (ready[id]?.count ?? 0) + (inFlight[id] ?? 0)
            result.retries = retries[id]?.count ?? 0
        }
        return result
    }

    package func pendingTransfers(in id: UUID) -> [String: Int] {
        watcher.pendingTransfers(in: id)
    }

    package func reconcileAfterWake() {
        guard !stopped, !active.isEmpty else { return }
        watcher.reconcileAfterWake()
    }

    package func reviewArchivesAfterWake() {
        guard !stopped, !archiveFolders.isEmpty else { return }
        archiveDue.formUnion(archiveFolders)
        schedule()
    }

    package func prepareForQuit() throws {
        guard !stopped, executing == nil, manual == nil else {
            throw StorageError("A file operation is still finishing.")
        }
        finishing = true
    }

    package func checkpoint() throws {
        try prepareForQuit()
        var checkpoints = try active.compactMap { id in
            watcher.checkpoint(folderID: id, excluding: Set(try repository.pending(in: id).keys))
        }
        checkpoints += try waiting.compactMap { try repository.checkpoint(for: $0) }
        try repository.saveCheckpoints(checkpoints)
    }

    package func resumeAfterCancelledQuit() {
        finishing = false
        schedule()
    }

    package func failed(_ id: UUID, message: String) {
        guard !stopped, !waiting.contains(id) else { return }
        stop(id)
        issues[id] = message
        if executing == id { pendingIssue = (id, message) }
        else { report(.unavailable(id, message)) }
    }

    package func invalidate(_ id: UUID, names: Set<String>) {
        guard active.contains(id), !stopped else { return }
        do {
            guard let queue = try repository.queue(for: id) else { return }
            try repository.retire(queue.candidates(named: names), in: id)
            ready[id]?.subtract(names)
            for name in names { retries[id]?[name] = nil }
            scheduleRetries()
        } catch { failStore(error) }
    }

    package func receive(_ id: UUID, names: Set<String>) {
        guard active.contains(id), !stopped else { return }
        let observed = watcher.delivery(folderID: id, names: names)
        guard !observed.isEmpty else { return }
        do {
            guard let folder = try repository.load().folders.first(where: { $0.id == id && $0.watching }) else { return }
            try repository.admit(observed, in: folder)
            enqueue(id, names: Set(observed.keys))
        } catch let error as WatchCapacityExceeded {
            failed(id, message: error.localizedDescription)
        } catch { failStore(error) }
    }

    private func scheduleRetries() {
        retryAlarm?.cancel()
        retryAlarm = nil
        guard !stopped, let due = retries.values.compactMap({ $0.values.min() }).min() else { return }
        retryAlarm = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, min(4, due.timeIntervalSinceNow)))) }
            catch { return }
            guard let self, !self.stopped else { return }
            let now = Date()
            for (id, pending) in self.retries {
                let ready = Set(pending.compactMap { $0.value <= now ? $0.key : nil })
                for name in ready { self.retries[id]?[name] = nil }
                self.enqueue(id, names: ready)
            }
            self.scheduleRetries()
        }
    }

    private func enqueue(_ id: UUID, names: Set<String>) {
        guard !names.isEmpty, active.contains(id) else { return }
        if ready[id] == nil { order.append(id) }
        ready[id, default: []].formUnion(names)
        schedule()
    }

    private func schedule() {
        guard !stopped, !finishing, manual == nil, consumer == nil,
              order.contains(where: { holds[$0] == nil }) || archiveDue.contains(where: { holds[$0] == nil }) else { return }
        consumer = Task { [weak self] in await self?.drain() }
    }

    private func drain() async {
        defer { consumer = nil }
        while !stopped, !finishing, manual == nil {
            if let id = archiveDue.first(where: { holds[$0] == nil }) {
                archiveDue.remove(id)
                await drainArchive(id)
                continue
            }
            guard let index = order.firstIndex(where: { holds[$0] == nil }) else { break }
            let id = order.remove(at: index)
            guard let names = ready.removeValue(forKey: id), active.contains(id) else { continue }
            do {
                guard let folder = try repository.load().folders.first(where: { $0.id == id && $0.watching }),
                      let queue = try repository.queue(for: id) else { continue }
                let candidates = queue.candidates(named: names).filter { name, item in
                    if let scheduled = retries[id]?[name], scheduled > Date() { return false }
                    if let retry = item.retry, retry.due > Date() {
                        retries[id, default: [:]][name] = retry.due
                        return false
                    }
                    retries[id]?[name] = nil
                    return true
                }
                scheduleRetries()
                guard !candidates.isEmpty else { continue }
                inFlight[id] = candidates.count
                defer { inFlight[id] = nil }
                let plans: [Plan]
                do {
                    plans = try await coordinator.plans(folder, names: Set(candidates.keys))
                    planningFailures[id] = nil
                } catch let error as RuleError where error.temporary && (planningFailures[id] ?? 0) < 3 {
                    guard !stopped, active.contains(id) else { continue }
                    let attempt = (planningFailures[id] ?? 0) + 1
                    planningFailures[id] = attempt
                    let due = Date().addingTimeInterval([1, 2, 4][attempt - 1])
                    for name in candidates.keys { retries[id, default: [:]][name] = due }
                    report(.retrying(id, attempt))
                    scheduleRetries()
                    continue
                } catch { failed(id, message: error.localizedDescription); continue }
                guard !stopped, active.contains(id), let current = try repository.queue(for: id),
                      current.generation == queue.generation else { continue }
                if finishing || current.revision != queue.revision || holds[id] != nil || manual != nil {
                    enqueue(id, names: names)
                    continue
                }
                let batchID = UUID()
                // A retained peer or age-limited file can become eligible without
                // another write. Preserve its exact identity through a crash.
                let evaluation = TimeEvaluation(folder.rules)
                let planned = Set(plans.map { $0.displaySource })
                let finished = candidates.filter { !planned.contains($0.key) && !evaluation.awaitsChange($0.key) }
                try repository.retire(finished, in: id)
                var results: [Activity] = []
                var deferred: Set<String> = []
                inFlight[id] = plans.count
                for plan in plans {
                    defer { inFlight[id]? -= 1 }
                    let name = plan.displaySource
                    guard let item = candidates[name] else { continue }
                    guard !stopped, active.contains(id) else { break }
                    guard !finishing, holds[id] == nil, manual == nil,
                          try repository.revision(id) == queue.revision else {
                        deferred.insert(name)
                        continue
                    }
                    guard item.observation == plan.original, watcher.isCurrent(plan) else {
                        // A busy or changing file must settle again. A later observation
                        // replaces this identity, or startup rejects it as stale.
                        continue
                    }
                    guard try repository.queue(for: id)?[name]?.id == item.id else { continue }
                    do {
                        let result = try await performFileOperation(in: id) {
                            try await coordinator.move(plan, in: folder, batchID: batchID,
                                                       automatic: true, candidate: item.id)
                        }
                        results.append(result)
                        notifyWatcher(result, source: plan.displaySource)
                    } catch let retry as MoveRetry {
                        guard active.contains(id), !stopped else { break }
                        retries[id, default: [:]][name] = retry.due
                        report(.retrying(id, retry.attempt))
                    }
                }
                scheduleRetries()
                enqueue(id, names: deferred)
                if !stopped, !results.isEmpty { report(.changed(id, results)) }
            } catch { failStore(error) }
        }
    }

    private func performFileOperation(in id: UUID, _ perform: () async throws -> Activity) async throws -> Activity {
        executing = id
        defer { releaseSlot() }
        let result = try await perform()
        if manual != id { reportPendingIssue() }
        return result
    }

    private func reportPendingIssue() {
        guard let issue = pendingIssue else { return }
        pendingIssue = nil
        report(.unavailable(issue.id, issue.message))
    }

    private func releaseSlot() {
        executing = nil
        let waiting = waiters
        waiters.removeAll()
        for continuation in waiting { continuation.resume() }
    }

    private func drainArchive(_ id: UUID) async {
        guard archiveFolders.contains(id), active.contains(id) else { return }
        do {
            guard let folder = try repository.load().folders.first(where: { $0.id == id && $0.watching }),
                  folder.archiveRetentionDays != nil else { return }
            let revision = try repository.revision(id)
            let plans = try await coordinator.archivePlans(folder)
            let batchID = UUID()
            var results: [Activity] = []
            for plan in plans {
                guard !stopped, active.contains(id), archiveFolders.contains(id) else { break }
                guard !finishing, manual == nil, holds[id] == nil, try repository.revision(id) == revision else {
                    archiveDue.insert(id)
                    break
                }
                do {
                    let result = try await performFileOperation(in: id) {
                        try await coordinator.move(plan, in: folder, batchID: batchID, automatic: true)
                    }
                    results.append(result)
                } catch is RuleError { continue }
            }
            if !stopped, !results.isEmpty { report(.changed(id, results)) }
        } catch { failStore(error) }
    }

    private func failStore(_ error: Error) {
        shutdown()
        report(.recovery(error.localizedDescription))
    }

    private func notifyWatcher(_ result: Activity, source: String) {
        guard result.archiveMemberID == nil else { return }
        if result.error == nil { watcher.didMove(folderID: result.folderID, names: [source]) }
        else { watcher.didFail(folderID: result.folderID, names: [source]) }
    }

    // Reserve before suspension. A manual command gets the next file boundary.
    private func reserve(_ folder: WatchedFolder) async throws {
        guard !stopped, !finishing, manual == nil, holds[folder.id] == nil else {
            throw RuleError("Finish the current operation or close this folder’s editor first.")
        }
        manual = folder.id
        await waitForCurrentFile()
        guard !stopped else { manual = nil; throw CancellationError() }
    }

    package func apply(_ plans: [Plan], in folder: WatchedFolder, progress: (Int) -> Void) async throws -> [Activity] {
        try await reserve(folder)
        defer { manual = nil; reportPendingIssue(); schedule() }
        try repository.protectManualBatch(plans, in: folder)
        var results: [Activity] = []
        let batch = UUID()
        for plan in plans {
            guard !stopped else { break }
            let result = try await performFileOperation(in: folder.id) {
                try await coordinator.move(plan, in: folder, batchID: batch, automatic: false)
            }
            notifyWatcher(result, source: plan.displaySource)
            results.append(result)
            progress(results.count)
        }
        return results
    }

    package func undo(_ entries: [Activity], in folder: WatchedFolder) async throws -> [Activity] {
        try await reserve(folder)
        defer { manual = nil; reportPendingIssue(); schedule() }
        var results: [Activity] = []
        var failed = Set<UUID>()
        for entry in try coordinator.undoOrder(entries, in: folder) {
            guard !stopped else { break }
            if let sequence = entry.sequenceID, failed.contains(sequence) { continue }
            let result: Activity
            do {
                result = try await performFileOperation(in: folder.id) { try await coordinator.undo(entry.id, in: folder) }
            } catch let error as RuleError {
                if let sequence = entry.sequenceID { failed.insert(sequence) }
                var skipped = entry
                skipped.undoError = error.localizedDescription
                results.append(skipped)
                continue
            }
            if result.undoneAt == nil, let sequence = entry.sequenceID { failed.insert(sequence) }
            if result.undoneAt != nil, result.archiveMemberID == nil { watcher.didRestore(folderID: folder.id, names: [result.source]) }
            results.append(result)
        }
        return results
    }
}

extension FileCoordinator {
    func plans(_ folder: WatchedFolder, names: Set<String>) async throws -> [Plan] {
        try files.preview(folder, only: names)
    }

    func archivePlans(_ folder: WatchedFolder) async throws -> [Plan] {
        try archivePreview(in: folder).plans
    }
}
