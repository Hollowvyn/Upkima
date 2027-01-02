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

    package func archivePreview(in folder: WatchedFolder, now: Date = Date()) throws -> PreviewReport {
        guard folder.archiveRetentionDays != nil else { return PreviewReport(plans: [], unmatched: []) }
        let state = try repository.records.read()
        let tracked = (state.work?.archives ?? [:]).values.filter { $0.folderID == folder.id }
        return try files.archivePreview(folder, members: Array(tracked), now: now)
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
            if !reversing, let memberID = entry.archiveMemberID {
                guard candidate == nil, let expected, let days = expected.archiveRetentionDays,
                      let member = state.work?.archives?[memberID], member.folderID == expected.id,
                      member.relativePath == entry.source, member.transfer.result == source,
                      member.isDue(days: days, now: Date()), (entry.automatic != true || expected.watching),
                      expected.rules.contains(where: { $0.enabled && $0.id == member.ruleID && $0.datedArchive == true
                          && $0.destination == member.transfer.datedArchiveBase }) else {
                    throw RuleError("The archive review is no longer authorized. Preview again.")
                }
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
                throw StorageError("The pending operation changed. Reopen Upkima.")
            }
            state.intent = try JSONEncoder().encode(FileIntent(entry: entry, reversing: false, candidate: prior.candidate))
        }
    }

    /// Do the live inspection outside the writer. The final transaction either
    /// publishes every consequence of the effect or leaves its intent intact.
    private func finish(_ entry: Activity, folder: WatchedFolder, reversing: Bool,
                        pause: Bool = false, retryAutomatic: Bool = false, archiveCompletedAt: Date? = nil,
                        deferred: MoveRetry? = nil) throws {
        let protect = entry.archiveMemberID == nil && !pause && !retryAutomatic && (reversing ? entry.undoneAt != nil : entry.error != nil)
        let exclusion = protect ? try? files.exclusion(folder, name: entry.source, restored: reversing) : nil
        if protect && reversing && exclusion == nil {
            throw StorageError("Cannot verify the restored file. Reopen Upkima to reconcile it.")
        }
        try repository.records.transaction { state in
            guard let prior = try FileIntent.read(state), prior.entry.id == entry.id, prior.reversing == reversing else {
                throw StorageError("Unexpected pending operation. Reopen Upkima.")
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
                if !reversing, entry.error == nil, let receipt = entry.receipt, receipt.copied == true {
                    // The original remains eligible by name. Suppress only this identity across restarts.
                    var kept = WatchExclusion(folderID: id, filename: entry.source, restored: false, fingerprint: receipt.original)
                    kept.renamed = true
                    state.exclusions.append(kept)
                }
                // Journal the output identity with completion, including after a crash.
                // A new file at the same path must still be eligible.
                if entry.ordinaryRename == true, let receipt = entry.receipt, receipt.isInPlace == true {
                    let outputName = (receipt.nested?.prefix ?? "") + receipt.target
                    state.exclusions.removeAll { $0.folderID == id && $0.filename == outputName && $0.renamed == true }
                    if !reversing, entry.error == nil {
                        // Even if post-rename metadata was busy, the original identity
                        // protects only this file and never a replacement at the path.
                        let result = receipt.result ?? receipt.original
                        var output = WatchExclusion(folderID: id, filename: outputName, restored: false, fingerprint: result)
                        output.renamed = true
                        state.exclusions.append(output)
                        if work.queues[id]?[outputName]?.observation.sameFile(as: result) == true {
                            work.queues[id]?[outputName] = nil
                            state.work = work
                        }
                    }
                }
                if state.exclusions.count > 500 {
                    var budget = 500
                    state.exclusions = state.exclusions.reversed().filter {
                        if $0.restored || $0.renamed == true { return true }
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
                // A verified reversal may advance ctime. Update only its immediate
                // predecessor, never an unrelated move with the same name.
                if let sequence = entry.sequenceID, entry.undoneAt != nil, let restored = exclusion?.fingerprint,
                   let previous = state.history.indices.first(where: { $0 > index && state.history[$0].sequenceID == sequence }),
                   let receipt = state.history[previous].receipt,
                   state.history[previous].destination == entry.source,
                   receipt.result?.matchesAcrossRename(restored) == true {
                    state.history[previous].receipt = receipt.completed(restored)
                }
                if entry.undoneAt != nil, entry.archiveRuleID != nil { work.archives?[entry.id] = nil }
            } else if !retryAutomatic {
                state.history.insert(entry, at: 0)
                if state.history.count > 500 { state.history.removeLast(state.history.count - 500) }
                if entry.error == nil {
                    if let memberID = entry.archiveMemberID { work.archives?[memberID] = nil }
                    if let ruleID = entry.archiveRuleID, let receipt = entry.receipt,
                       receipt.datedArchiveBase != nil, receipt.result != nil {
                        let member = ArchiveMember(id: entry.id, folderID: id, ruleID: ruleID,
                                                   archivedAt: archiveCompletedAt ?? Date(), transfer: receipt)
                        work.archives = work.archives ?? [:]
                        work.archives?[entry.id] = member
                    }
                }
            }
            if let deferred, let candidate = prior.candidate,
               work.queues[id]?[entry.source]?.id == candidate {
                work.queues[id]?[entry.source]?.retry = deferred
            }
            if let candidate = prior.candidate, !retryAutomatic,
               work.queues[id]?[entry.source]?.id == candidate {
                work.queues[id]?[entry.source] = nil
            }
            if prior.candidate != nil || pause || entry.archiveMemberID != nil || entry.archiveRuleID != nil { state.work = work }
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
            let unchanged: Bool
            if let memberID = entry.archiveMemberID, let member = state.work?.archives?[memberID] {
                unchanged = files.archiveSourceMatches(member, in: folder)
            } else { unchanged = files.matches(original, entry.source, in: folder) }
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
        try finish(entry, folder: folder, reversing: intent.reversing, pause: pause, retryAutomatic: retry,
                   archiveCompletedAt: recoveredArchiveTime(entry))
        return entry
    }

    // The durable slot is acquired before any I/O, including preparing a
    // destination directory. Other operations cannot replace it at an await.
    package func move(_ plan: Plan, in folder: WatchedFolder, batchID: UUID,
                      automatic: Bool, candidate: UUID? = nil) async throws -> Activity {
        let sequence = plan.outputs.isEmpty ? nil : UUID()
        var step = plan
        var result = try await moveOne(plan, in: folder, batchID: batchID, automatic: automatic,
                                       candidate: candidate, sequence: sequence)
        for output in plan.outputs.dropFirst() {
            guard result.error == nil, let receipt = result.receipt, receipt.result != nil else { break }
            step = try step.following(receipt, to: output)
            // Only the first effect can consume or retry the original queued arrival.
            result = try await moveOne(step, in: folder, batchID: batchID, automatic: automatic,
                                       candidate: nil, sequence: sequence)
        }
        return result
    }

    private func moveOne(_ plan: Plan, in folder: WatchedFolder, batchID: UUID, automatic: Bool,
                         candidate: UUID?, sequence: UUID?) async throws -> Activity {
        guard plan.folderID == folder.id else { throw StorageError("Select the matching folder.") }
        var entry = Activity(folderID: folder.id, ruleName: plan.ruleName, source: plan.displaySource,
                             destination: plan.stepDestination)
        entry.sequenceID = sequence
        entry.batchID = batchID
        entry.automatic = automatic
        entry.trashed = plan.trash ? true : nil
        entry.archiveRuleID = plan.datedArchiveBase == nil ? nil : plan.ruleID
        if plan.renameInPlace && folder.rules.contains(where: { $0.id == plan.ruleID && $0.captureKind == nil }) {
            entry.ordinaryRename = true
        }
        entry.archiveMemberID = plan.archiveSource?.id
        let prior = candidate == nil ? nil : try repository.queue(for: folder.id)?[entry.source]?.retry
        try stage(entry, source: plan.original, expected: folder, candidate: candidate)
        func deferIfSafe(_ error: Error, entry: Activity) throws {
            guard automatic, candidate != nil, (error as? RuleError)?.temporary == true,
                  let retry = MoveRetry(after: prior, plan: plan),
                  files.matches(plan.original, plan.displaySource, in: folder) else { return }
            try finish(entry, folder: folder, reversing: false, retryAutomatic: true, deferred: retry)
            throw retry
        }
        let prepared: MoveReceipt
        do {
            if let prior, !prior.permits(plan) {
                throw RuleError("The destination changed during retry. Preview again.")
            }
            prepared = try files.prepare(plan, in: folder)
        } catch {
            try deferIfSafe(error, entry: entry)
            entry.error = error.localizedDescription
            try finish(entry, folder: folder, reversing: false)
            return entry
        }
        guard prepared.matches(folder) else { throw StorageError("The selected folder changed. Preview again.") }
        entry.receipt = prepared
        try promote(entry)
        do { entry.receipt = try await files.perform(prepared) }
        catch {
            if automatic, candidate != nil, (error as? RuleError)?.temporary == true {
                // Never retry a rename whose result is unknown. Reconcile both
                // endpoints first and retain the intent if inspection fails.
                if let completed = try files.recover(prepared) {
                    entry.receipt = completed
                    try finish(entry, folder: folder, reversing: false, archiveCompletedAt: Date())
                    return entry
                }
                try deferIfSafe(error, entry: entry)
            }
            entry.error = error.localizedDescription
            entry.receipt = nil
        }
        if sequence != nil, entry.error == nil, entry.receipt?.result == nil {
            entry.error = "Action stopped. The output could not be verified. Check both locations."
            try finish(entry, folder: folder, reversing: false, pause: true)
            return entry
        }
        try finish(entry, folder: folder, reversing: false, archiveCompletedAt: Date())
        return entry
    }

    /// A recovered move may predate a restart by days. An advanced ctime at
    /// the verified endpoint is filesystem evidence of the rename or a later
    /// change. If it is unavailable, start the interval at recovery instead.
    private func recoveredArchiveTime(_ entry: Activity) -> Date? {
        guard let receipt = entry.receipt, receipt.datedArchiveBase != nil,
              let result = receipt.result, result.changed > receipt.original.changed else { return nil }
        let changed = Date(timeIntervalSince1970: Double(result.changed.seconds) + Double(result.changed.nanoseconds) / 1_000_000_000)
        guard changed >= entry.date, changed <= Date() else { return nil }
        return changed
    }

    func undoOrder(_ entries: [Activity], in folder: WatchedFolder) throws -> [Activity] {
        guard entries.contains(where: { $0.sequenceID != nil }) else { return entries }
        let history = try repository.history()
        var seen = Set<UUID>()
        return entries.flatMap { entry -> [Activity] in
            guard let sequence = entry.sequenceID else { return [entry] }
            guard seen.insert(sequence).inserted else { return [] }
            return history.filter { $0.folderID == folder.id && $0.sequenceID == sequence && $0.canUndo }
        }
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
