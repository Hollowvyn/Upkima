import Foundation
import RuleCore
import RuleStorage

extension Workspace {
    func preview() {
        guard !busy, let folder, canPreview else { return }
        do { try config.validateRoutes(protectedPath: directory.path) }
        catch { fail(error); return }
        destination = .folder
        page = .preview
        review = nil
        notice = nil
        work = "Checking file names…"
        Task {
            defer { completed() }
            do {
                review = try await Task.detached {
                    await PreviewSelection.prepare(try Engine.review(folder))
                }.value
            } catch { fail(error) }
        }
    }

    func applySelection() {
        guard !busy, destination == .folder, page == .preview, let folder, let review, !review.showUnmatched else { return }
        let batch = review.selectedPlans
        guard batch.first?.folderID == folder.id else { return }
        let count = batch.lazy.filter(\.trash).count
        if count > 0 {
            let message = "This selection contains \(count) file\(count == 1 ? "" : "s") for macOS Trash and \(batch.count - count) for other folders."
            guard approveTrash("Move selected files?", message, "Move Selected Files") else { return }
        }
        work = "Moving \(batch.count) file\(batch.count == 1 ? "" : "s")…"
        Task {
            await execute(batch, in: folder, automatic: false)
            page = .activity
            completed()
        }
    }

    func processArrivals(_ names: Set<String>, in folder: WatchedFolder) async throws {
        let matches = try await Task.detached { try Engine.preview(folder, only: names) }.value
        let ready = matches.filter { watcher.isCurrent($0) }
        if !ready.isEmpty { await execute(ready, in: folder, automatic: true) }
    }

    private func execute(_ batch: [Plan], in current: WatchedFolder, automatic: Bool) async {
        guard let store else { return }
        let group = UUID()
        var moved: Set<String> = []
        var skipped: Set<String> = []
        var trashed = 0
        do {
            for plan in batch {
                // A long-running batch may outlive a volume or a settled file.
                if automatic && !watcher.isCurrent(plan) { continue }
                let result = try await store.move(plan, in: current, batchID: group, automatic: automatic)
                if result.error == nil {
                    moved.insert(result.source)
                    if result.trashed == true { trashed += 1 }
                } else {
                    skipped.insert(result.source)
                }
                if batch.count > 1 { progress = "Processed \(moved.count + skipped.count) of \(batch.count)…" }
            }
            history = try store.history()
        } catch { stopForRecovery(error); return }

        guard !moved.isEmpty || !skipped.isEmpty else { return }
        watcher.didMove(folderID: current.id, names: moved)
        if automatic { watcher.didFail(folderID: current.id, names: skipped) }
        if current.id == selection {
            if automatic { review?.removeFiles(named: moved.union(skipped)) }
            else { review = nil }
        }
        let count = moved.count
        let failed = skipped.count
        let result = "\(automatic ? "Automatically moved" : "Moved") \(count) file\(count == 1 ? "" : "s")."
            + (trashed > 0 ? " \(trashed) sent to Trash." : "")
        if !automatic || failed > 0 || (destination == .folder && current.id == selection) {
            tell(failed == 0 ? result : "\(current.title) · \(result) \(failed) skipped. See Activity for details.", error: failed > 0)
        }
    }

    // If the second database write fails, keep the encrypted intent intact.
    // Opening the store again reconciles the operation without repeating it.
    private func stopForRecovery(_ error: Error) {
        for id in Array(active) { pause(id) }
        review = nil
        store = nil
        failure = "Automation stopped. Check disk space and try again to verify the last action. \(error.localizedDescription)"
    }

    // MARK: - Activity and undo

    var activity: [Activity] {
        guard let selection else { return [] }
        return history.filter { $0.folderID == selection }
    }

    func canRestore(_ entry: Activity) -> Bool {
        guard entry.folderID == selection, entry.canUndo, let folder else { return false }
        return entry.receipt?.matches(folder) == true
    }

    var latestBatchID: UUID? { history.first { canRestore($0) }?.batchID }

    var latestBatch: [Activity] {
        guard let batch = latestBatchID else { return [] }
        return history.filter { $0.batchID == batch && canRestore($0) }
    }

    func undoLast() {
        guard destination == .folder else { return }
        undo(latestBatch)
    }

    func undo(_ requested: [Activity]) {
        guard !busy, let folder, let store, !requested.isEmpty, sheet == nil else { return }
        let entries = requested.filter { canRestore($0) }
        guard !entries.isEmpty else { return }
        let byName = Dictionary(grouping: entries) { $0.source.lowercased() }
        guard byName.values.allSatisfy({ $0.count == 1 }) else {
            tell("Two moves have the same original name. Undo one at a time.", error: true)
            return
        }
        work = "Restoring files…"
        destination = .folder
        page = .activity
        review = nil
        Task {
            defer { completed() }
            var restored = 0
            var blocked: String?
            do {
                for entry in entries {
                    let result = try await store.undo(entry.id, in: folder)
                    if result.undoneAt != nil {
                        restored += 1
                        didRestore(entry.source, in: folder.id)
                    } else { blocked = result.undoError }
                }
                history = try store.history()
                if let blocked {
                    tell(entries.count == 1 ? blocked : "Restored \(restored) of \(entries.count). See Activity for details.", error: true)
                } else {
                    tell("Restored \(restored) file\(restored == 1 ? "" : "s"). Restored files stay in place until you move them manually.")
                }
            } catch { stopForRecovery(error) }
        }
    }
}
