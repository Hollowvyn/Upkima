import MacFileSystem
import RuleApplication
import FolderFeatures
import Foundation
import RuleCore

extension AppSession {
    func preview() {
        guard !busy, let folder, canPreview else { return }
        do { try config.validateRoutes(protectedPath: directory.path) }
        catch { fail(error); return }
        router.select(folder.id, page: .preview)
        review = nil
        notice = nil
        work = "Checking file names…"
        let request = router.version
        let protected = config.effectiveProtectedDirectoryPaths
        Task {
            defer { completed() }
            do {
                let report = try await readPreview(folder, protectedDirectories: protected, repository: repository)
                let waiting = runtime?.pendingTransfers(in: folder.id) ?? [:]
                let result = await PreviewSelection.prepare(report.holdingTransfers(waiting))
                guard request == router.version, self.folder == folder,
                      config.effectiveProtectedDirectoryPaths == protected else { return }
                review = result
            } catch { fail(error) }
        }
    }

    func applySelection() {
        guard !busy, destination == .folder, page == .preview, let folder, let review, !review.showUnmatched else { return }
        let batch = review.selectedPlans
        guard batch.first?.folderID == folder.id else { return }
        let count = batch.lazy.filter(\.trash).count
        if count > 0 {
            let message = "This selection contains \(count) file\(count == 1 ? "" : "s") for macOS Trash and \(batch.count - count) for other file actions."
            guard approveTrash("Move selected files?", message, "Move Selected Files") else { return }
        }
        work = "Moving \(batch.count) file\(batch.count == 1 ? "" : "s")…"
        let request = router.version
        Task {
            defer { completed() }
            guard let runtime, let repository else { return }
            do {
                let results = try await runtime.apply(batch, in: folder) { count in
                    if batch.count > 1 { self.progress = "Processed \(count) of \(batch.count)…" }
                }
                guard failure == nil else { return }
                history = try repository.history()
                folderAlerts.record(results, in: folder.id)
                guard router.version == request, self.folder == folder else { return }
                self.review = nil
                router.select(folder.id, page: .activity)
                let failed = results.filter { $0.error != nil }.count
                let trashed = results.filter { $0.error == nil && $0.trashed == true }.count
                let count = results.count - failed
                let suffix = (trashed > 0 ? " \(trashed) sent to Trash." : "")
                    + (failed > 0 ? " \(failed) skipped. See Activity for details." : "")
                let verb = batch.contains { !$0.actionPreview.isEmpty } ? "Processed" : "Moved"
                tell("\(verb) \(count) file\(count == 1 ? "" : "s")." + suffix, error: failed > 0)
            } catch is CancellationError {
                return
            } catch let error as RuleError {
                fail(error)
            } catch { stopForRecovery(error.localizedDescription) }
        }
    }

    private nonisolated func readPreview(_ folder: WatchedFolder, protectedDirectories: [String], repository: FolderRepository?) async throws -> PreviewReport {
        let direct = try Engine.review(folder, userProtectedDirectories: protectedDirectories)
        guard let repository, folder.archiveRetentionDays != nil else { return direct }
        let coordinator = FileCoordinator(repository: repository, files: LiveFileOperations(userProtectedDirectories: { protectedDirectories }))
        let archive = try coordinator.archivePreview(in: folder)
        return direct.mergingArchive(archive)
    }

    func undoLast() {
        guard destination == .folder else { return }
        undo(latestBatch)
    }

    func undo(_ requested: [Activity]) {
        guard !busy, let folder, let runtime, let repository, !requested.isEmpty, sheet == nil else { return }
        let entries = requested.filter { activityModel.canRestore($0) }
        guard !entries.isEmpty else { return }
        let byName = Dictionary(grouping: entries) { $0.source.lowercased() }
        guard byName.values.allSatisfy({ $0.count == 1 }) else {
            tell("Two moves have the same original name. Undo one at a time.", error: true)
            return
        }
        work = "Restoring files…"
        router.select(folder.id, page: .activity)
        review = nil
        Task {
            defer { completed() }
            var restored = 0
            var blocked: String?
            do {
                for result in try await runtime.undo(entries, in: folder) {
                    if result.undoneAt != nil {
                        restored += 1
                    } else { blocked = result.undoError }
                }
                guard failure == nil else { return }
                history = try repository.history()
                if let blocked {
                    tell(entries.count == 1 ? blocked : "Restored \(restored) of \(entries.count). See Activity for details.", error: true)
                } else {
                    if entries.contains(where: { $0.sequenceID != nil }) {
                        tell("Reversed \(restored) action\(restored == 1 ? "" : "s"). Restored files stay in place.")
                    } else {
                        tell("Restored \(restored) file\(restored == 1 ? "" : "s"). Restored files stay in place until you move them manually.")
                    }
                }
            } catch is CancellationError {
                return
            } catch let error as RuleError {
                fail(error)
            } catch { stopForRecovery(error.localizedDescription) }
        }
    }
}
