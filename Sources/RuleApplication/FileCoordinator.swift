import Foundation
import RuleCore

// The optional fields also decode the v2/v3 intent. A reversal is manual
// even if the original Activity has its automatic flag set.
struct FileIntent: Codable, Sendable {
    let entry: Activity
    let reversing: Bool
    var stagingSource: Snapshot?
    var candidate: UUID?

    static func read(_ state: StoreRecords) throws -> Self? {
        try state.intent.map { try JSONDecoder().decode(Self.self, from: $0) }
    }

    func recoveryFolder(in state: StoreRecords) throws -> WatchedFolder {
        guard let folder = state.configuration.folders.first(where: { $0.id == entry.folderID }) else {
            throw StorageError("The interrupted operation needs the original folder settings.")
        }
        if stagingSource != nil, !reversing, entry.receipt == nil { return folder }
        guard stagingSource == nil, let receipt = entry.receipt, receipt.matches(folder) else {
            throw StorageError("The interrupted operation needs its original location.")
        }
        if reversing {
            guard entry.canUndo, state.history.contains(entry) else {
                throw StorageError("The interrupted Undo needs its original Activity record.")
            }
        } else if case .prepared = receipt.state {
            return folder
        } else {
            throw StorageError("The interrupted move needs its prepared receipt.")
        }
        return folder
    }
}

package struct FileCoordinator: Sendable {
    let repository: FolderRepository
    let files: any FileEffects

    package init(repository: FolderRepository, files: any FileEffects) {
        self.repository = repository
        self.files = files
    }

    package func exclusions(for folder: WatchedFolder) throws -> [WatchExclusion] {
        let previous = try repository.records.read().exclusions.filter { $0.folderID == folder.id }
        let current = try previous.filter { try files.isCurrent($0, in: folder) }
        if current.count != previous.count {
            try repository.records.transaction { state in
                state.exclusions.removeAll { previous.contains($0) && !current.contains($0) }
            }
        }
        return current
    }

    func stage(_ entry: Activity, source: Snapshot? = nil, reversing: Bool = false,
               expected: WatchedFolder? = nil, candidate: UUID? = nil) throws {
        try repository.records.transaction { state in
            guard state.intent == nil else { throw StorageError("A file operation still needs recovery.") }
            if let expected, !state.configuration.folders.contains(expected) {
                throw StorageError("The folder changed. Preview again.")
            }
            if reversing {
                guard state.history.contains(entry), entry.canUndo else { throw StorageError("Undo is no longer available.") }
            }
            if let candidate {
                let queue = state.work?.queues[entry.folderID]
                guard let file = queue?[entry.source],
                      file.id == candidate, file.observation == source, expected?.watching == true,
                      !state.exclusions.contains(where: {
                          $0.folderID == entry.folderID && $0.filename == entry.source && $0.matches(file.observation)
                      }) else { throw StorageError("Automatic file authorization changed.") }
            }
            state.intent = try JSONEncoder().encode(FileIntent(entry: entry, reversing: reversing,
                                                                stagingSource: source, candidate: candidate))
        }
    }

    private func promote(_ entry: Activity) throws {
        try repository.records.transaction { state in
            guard let prior = try FileIntent.read(state), prior.entry.id == entry.id,
                  prior.stagingSource != nil, !prior.reversing else {
                throw StorageError("The pending operation changed. Reopen Folder Rules.")
            }
            state.intent = try JSONEncoder().encode(FileIntent(entry: entry, reversing: false, candidate: prior.candidate))
        }
    }

    /// Do the live inspection outside the writer. The final transaction either
    /// publishes every consequence of the effect or leaves its intent intact.
    private func finish(_ entry: Activity, folder: WatchedFolder, reversing: Bool,
                        pause: Bool = false, retryAutomatic: Bool = false) throws {
        let protect = !pause && !retryAutomatic && (reversing ? entry.undoneAt != nil : entry.error != nil)
        let exclusion = protect ? try? files.exclusion(folder, name: entry.source, restored: reversing) : nil
        if protect && reversing && exclusion == nil {
            throw StorageError("Cannot verify the restored file. Reopen Folder Rules to reconcile it.")
        }
        try repository.records.transaction { state in
            guard let prior = try FileIntent.read(state), prior.entry.id == entry.id, prior.reversing == reversing else {
                throw StorageError("Unexpected pending operation. Reopen Folder Rules.")
            }
            var work = state.work ?? WorkLedger()
            let id = entry.folderID
            if pause {
                guard let index = state.configuration.folders.firstIndex(where: { $0.id == id }) else {
                    throw StorageError("Restore the original folder settings before continuing.")
                }
                state.configuration.folders[index].watching = false
                work.queues[id] = nil
                state.checkpoints.removeAll { $0.folderID == id }
            } else if !reversing || entry.undoneAt != nil {
                state.exclusions.removeAll { $0.folderID == id && $0.filename == entry.source }
                if let exclusion { state.exclusions.append(exclusion) }
                if state.exclusions.count > 500 {
                    var budget = 500
                    state.exclusions = state.exclusions.reversed().filter {
                        if $0.restored { return true }
                        budget -= 1
                        return budget >= 0
                    }.reversed()
                }
            }
            if reversing {
                guard let index = state.history.firstIndex(where: { $0.id == entry.id }) else {
                    throw StorageError("The original activity is no longer available.")
                }
                state.history[index] = entry
            } else if !retryAutomatic {
                state.history.insert(entry, at: 0)
                if state.history.count > 500 { state.history.removeLast(state.history.count - 500) }
            }
            if let candidate = prior.candidate, !retryAutomatic,
               work.queues[id]?[entry.source]?.id == candidate {
                work.queues[id]?[entry.source] = nil
            }
            if prior.candidate != nil || pause { state.work = work }
            state.intent = nil
        }
    }

    /// Reconcile by observing endpoints only. Never replay a prepared receipt.
    @discardableResult
    package func reconcile() throws -> Activity? {
        let state = try repository.records.read()
        guard let intent = try FileIntent.read(state) else { return nil }
        var entry = intent.entry
        let folder = try intent.recoveryFolder(in: state)
        if let original = intent.stagingSource {
            let unchanged = files.matches(original, entry.source, in: folder)
            entry.error = unchanged ? "Stopped before moving. An empty folder may remain."
                                    : "The source changed during preparation. Review both locations."
            try finish(entry, folder: folder, reversing: false, pause: !unchanged,
                       retryAutomatic: unchanged && intent.candidate != nil)
            return entry
        }
        guard let receipt = entry.receipt, receipt.matches(folder) else {
            throw StorageError("The interrupted operation needs its original location.")
        }
        var pause = false
        var retry = false
        do {
            if intent.reversing {
                if try files.recoveredUndo(receipt) {
                    entry.undoneAt = Date()
                    entry.undoError = nil
                } else { entry.undoError = "Undo was interrupted. Try again." }
            } else if let completed = try files.recover(receipt) {
                entry.receipt = completed
            } else {
                entry.error = "Move was interrupted. Preview again to retry."
                entry.receipt = nil
                retry = intent.candidate != nil
            }
        } catch {
            pause = true
            entry.error = "Review both locations in Finder. \(error.localizedDescription)"
            entry.receipt = nil
        }
        try finish(entry, folder: folder, reversing: intent.reversing, pause: pause, retryAutomatic: retry)
        return entry
    }

    // The durable slot is acquired before any I/O, including preparing a
    // destination directory. Other operations cannot replace it at an await.
    package func move(_ plan: Plan, in folder: WatchedFolder, batchID: UUID,
                      automatic: Bool, candidate: UUID? = nil) async throws -> Activity {
        guard plan.folderID == folder.id else { throw StorageError("Select the matching folder.") }
        var entry = Activity(folderID: folder.id, ruleName: plan.ruleName, source: plan.source.lastPathComponent,
                             destination: plan.displayDestination)
        entry.batchID = batchID
        entry.automatic = automatic
        entry.trashed = plan.trash ? true : nil
        try stage(entry, source: plan.original, expected: folder, candidate: candidate)
        let prepared: MoveReceipt
        do {
            prepared = try files.prepare(plan, in: folder)
        } catch {
            entry.error = error.localizedDescription
            try finish(entry, folder: folder, reversing: false)
            return entry
        }
        guard prepared.matches(folder) else { throw StorageError("The selected folder changed. Preview again.") }
        entry.receipt = prepared
        try promote(entry)
        do { entry.receipt = try await files.perform(prepared) }
        catch {
            entry.error = error.localizedDescription
            entry.receipt = nil
        }
        try finish(entry, folder: folder, reversing: false)
        return entry
    }

    package func undo(_ id: UUID, in folder: WatchedFolder) async throws -> Activity {
        guard var entry = try repository.history().first(where: { $0.id == id && $0.folderID == folder.id }),
              entry.canUndo, let receipt = entry.receipt, receipt.matches(folder) else {
            throw RuleError("This move can’t be undone. Check the original folder and Activity.")
        }
        try stage(entry, reversing: true, expected: folder)
        do {
            try await files.undo(receipt)
            entry.undoneAt = Date()
            entry.undoError = nil
        } catch { entry.undoError = error.localizedDescription }
        try finish(entry, folder: folder, reversing: true)
        return entry
    }
}
