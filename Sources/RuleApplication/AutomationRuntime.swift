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
    func isCurrent(_ plan: Plan) -> Bool
    func checkpoint(folderID: UUID, excluding queued: Set<String>) -> WatchBaseline?
    func updateRules(_ folder: WatchedFolder)
    func didRestore(folderID: UUID, names: Set<String>)
    func didMove(folderID: UUID, names: Set<String>)
    func didFail(folderID: UUID, names: Set<String>)
    func stop(_ id: UUID)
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
        case unavailable(UUID, String)
        case recovery(String)
    }

    package private(set) var active: Set<UUID> = []
    package private(set) var issues: [UUID: String] = [:]
    package private(set) var executing: UUID?
    package private(set) var manual: UUID?
    @ObservationIgnored private let repository: FolderRepository
    @ObservationIgnored private let coordinator: FileCoordinator
    @ObservationIgnored private let watcher: any FolderObserving
    @ObservationIgnored private let report: (Event) -> Void
    @ObservationIgnored private var holds: [UUID: EditSession] = [:]
    @ObservationIgnored private var ready: [UUID: Set<String>] = [:]
    @ObservationIgnored private var order: [UUID] = []
    @ObservationIgnored private var consumer: Task<Void, Never>?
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
            active.insert(id)
            issues[id] = nil
        } catch {
            watcher.stop(id)
            throw error
        }
    }

    package func stop(_ id: UUID) {
        watcher.stop(id)
        active.remove(id)
        ready[id] = nil
        order.removeAll { $0 == id }
        issues[id] = nil
    }

    package func shutdown() {
        stopped = true
        pendingIssue = nil
        consumer?.cancel()
        for id in active { stop(id) }
    }

    package func didSave(_ folder: WatchedFolder) {
        if !folder.watching { stop(folder.id) }
        else { watcher.updateRules(folder) }
    }

    package func prepareForQuit() throws {
        guard !stopped, executing == nil, manual == nil else {
            throw StorageError("A file operation is still finishing.")
        }
        finishing = true
    }

    package func checkpoint() throws {
        try prepareForQuit()
        let checkpoints = try active.compactMap { id in
            watcher.checkpoint(folderID: id, excluding: Set(try repository.pending(in: id).keys))
        }
        try repository.saveCheckpoints(checkpoints)
    }

    package func resumeAfterCancelledQuit() {
        finishing = false
        schedule()
    }

    package func failed(_ id: UUID, message: String) {
        guard !stopped else { return }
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

    private func enqueue(_ id: UUID, names: Set<String>) {
        guard !names.isEmpty, active.contains(id) else { return }
        if ready[id] == nil { order.append(id) }
        ready[id, default: []].formUnion(names)
        schedule()
    }

    private func schedule() {
        guard !stopped, !finishing, manual == nil, consumer == nil,
              order.contains(where: { holds[$0] == nil }) else { return }
        consumer = Task { [weak self] in await self?.drain() }
    }

    private func drain() async {
        defer { consumer = nil }
        while !stopped, !finishing, manual == nil, let index = order.firstIndex(where: { holds[$0] == nil }) {
            let id = order.remove(at: index)
            guard let names = ready.removeValue(forKey: id), active.contains(id) else { continue }
            do {
                guard let folder = try repository.load().folders.first(where: { $0.id == id && $0.watching }),
                      let queue = try repository.queue(for: id) else { continue }
                let candidates = queue.candidates(named: names)
                guard !candidates.isEmpty else { continue }
                let plans: [Plan]
                do { plans = try await coordinator.plans(folder, names: Set(candidates.keys)) }
                catch { failed(id, message: error.localizedDescription); continue }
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
                let planned = Set(plans.map { $0.source.lastPathComponent })
                let finished = candidates.filter { !planned.contains($0.key) && !evaluation.awaitsChange($0.key) }
                try repository.retire(finished, in: id)
                var results: [Activity] = []
                var deferred: Set<String> = []
                for plan in plans {
                    let name = plan.source.lastPathComponent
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
                    let result = try await performFileOperation(in: id) {
                        try await coordinator.move(plan, in: folder, batchID: batchID,
                                                   automatic: true, candidate: item.id)
                    }
                    results.append(result)
                    notifyWatcher(result)
                }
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

    private func failStore(_ error: Error) {
        shutdown()
        report(.recovery(error.localizedDescription))
    }

    private func notifyWatcher(_ result: Activity) {
        if result.error == nil { watcher.didMove(folderID: result.folderID, names: [result.source]) }
        else { watcher.didFail(folderID: result.folderID, names: [result.source]) }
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
            notifyWatcher(result)
            results.append(result)
            progress(results.count)
        }
        return results
    }

    package func undo(_ entries: [Activity], in folder: WatchedFolder) async throws -> [Activity] {
        try await reserve(folder)
        defer { manual = nil; reportPendingIssue(); schedule() }
        var results: [Activity] = []
        for entry in entries {
            guard !stopped else { break }
            let result: Activity
            do {
                result = try await performFileOperation(in: folder.id) { try await coordinator.undo(entry.id, in: folder) }
            } catch let error as RuleError {
                var skipped = entry
                skipped.undoError = error.localizedDescription
                results.append(skipped)
                continue
            }
            if result.undoneAt != nil { watcher.didRestore(folderID: folder.id, names: [result.source]) }
            results.append(result)
        }
        return results
    }
}

extension FileCoordinator {
    func plans(_ folder: WatchedFolder, names: Set<String>) async throws -> [Plan] {
        try files.preview(folder, only: names)
    }
}
