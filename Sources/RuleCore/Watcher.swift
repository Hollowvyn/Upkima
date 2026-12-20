// Forel - A native macOS file-automation app
// Copyright (C) 2026  Lab421
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

// Modified for Folder Rules on 2026-12-19. Adapted Forel's WatcherCoordinator
// settling, catch-up and fingerprint checks for immediate regular files, with
// an optional full initial scan and explicit exclusions for restored files.

import Foundation

enum WatchFailure: LocalizedError {
    case unavailable, inaccessible

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "macOS couldn’t start file monitoring. Try again or run a manual preview."
        case .inaccessible:
            "The watched folder changed or can’t be read. Check access and select the folder again."
        }
    }
}

@MainActor
public final class ArrivalWatcher {
    private final class Session {
        let root: WatchRoot
        let watcher: FileWatcher
        let includingExisting: Bool
        var task: Task<Void, Never>?
        var baseline: [String: Snapshot] = [:]
        var pending: [String: Snapshot] = [:]
        var delivered: [String: Snapshot] = [:]
        var suppressed: [String: Snapshot] = [:]
        var exclusions: [String: WatchExclusion] = [:]
        var revision = 0

        init(folder: WatchedFolder, includingExisting: Bool, excluding: [WatchExclusion]) throws {
            root = try WatchRoot(folder: folder)
            watcher = try FileWatcher(path: folder.path)
            self.includingExisting = includingExisting
            for item in excluding where item.folderID == folder.id {
                exclusions[item.filename] = item
            }
        }

        deinit { task?.cancel() }

        /// Only deliveries that still identify the same unchanged file are
        /// suppressed. A new item under a recycled name gets another pass.
        func observe(_ files: [String: Snapshot]) -> Set<String> {
            var ready = Set<String>()
            var settling: [String: Snapshot] = [:]
            suppressed.removeAll(keepingCapacity: true)
            baseline = baseline.filter { name, old in
                guard let file = files[name] else { return false }
                return old.sameFile(as: file)
            }
            delivered = delivered.filter { name, old in
                guard let file = files[name] else { return false }
                return old.unchanged(as: file)
            }
            for (name, file) in files {
                if baseline[name] != nil || delivered[name] != nil { continue }
                if exclusions[name]?.matches(file) == true {
                    suppressed[name] = file
                    continue
                }
                if pending[name] == file {
                    delivered[name] = file
                    ready.insert(name)
                } else {
                    settling[name] = file
                }
            }
            pending = settling
            return ready
        }

        func invalidate(_ names: Set<String>) {
            revision &+= 1
            for name in names {
                baseline.removeValue(forKey: name)
                pending.removeValue(forKey: name)
                delivered.removeValue(forKey: name)
                suppressed.removeValue(forKey: name)
                exclusions.removeValue(forKey: name)
            }
            watcher.rescan()
        }
    }

    private var sessions: [UUID: Session] = [:]
    private let onArrival: @MainActor @Sendable (UUID, Set<String>) -> Void
    private let onIssue: @MainActor @Sendable (UUID, String) -> Void

    public init(onArrival: @escaping @MainActor @Sendable (UUID, Set<String>) -> Void,
                onIssue: @escaping @MainActor @Sendable (UUID, String) -> Void) {
        self.onArrival = onArrival
        self.onIssue = onIssue
    }

    public func start(_ folder: WatchedFolder, includingExisting: Bool = false,
                      excluding: [WatchExclusion] = [], restoring: WatchBaseline? = nil) async throws {
        let id = folder.id
        stop(id)
        let session = try Session(folder: folder, includingExisting: includingExisting, excluding: excluding)
        sessions[id] = session
        let root = session.root
        do {
            // Subscribe first so events during the initial scan are buffered.
            let (baseline, rescan) = try await Task.detached(priority: .utility) {
                let files = try root.snapshot()
                guard !includingExisting else { return ([String: Snapshot](), true) }
                guard let restoring, restoring.applies(to: id, stamp: root.stamp) else {
                    return (files, false)
                }
                let known = files.filter { restoring.contains($0.key, $0.value) }
                return (known, known.count != files.count)
            }.value
            try Task.checkCancellation()
            guard sessions[id] === session else { throw CancellationError() }
            session.baseline = baseline
            if rescan {
                // A rescan goes through exactly the same settling and readiness
                // pipeline as live arrivals. Don't act on startup's first read.
                session.watcher.rescan()
            }
        } catch {
            if sessions[id] === session { stop(id) }
            throw error
        }

        let changes = session.watcher.changes
        session.task = Task { [weak self, weak session] in
            do {
                for await _ in changes {
                    guard let revision = session?.revision else { return }
                    let files = try await Task.detached(priority: .utility) { try root.snapshot() }.value
                    guard let session, self?.sessions[id] === session else { return }
                    // A move, undo or rule change supersedes in-flight reads.
                    guard revision == session.revision else { continue }
                    let ready = session.observe(files)
                    if !ready.isEmpty { self?.onArrival(id, ready) }
                    if !session.pending.isEmpty {
                        try await Task.sleep(for: .milliseconds(1500))
                        session.watcher.rescan()
                    }
                }
            } catch {
                guard let session, self?.sessions[id] === session else { return }
                self?.stop(id)
                self?.onIssue(id, error.localizedDescription)
            }
        }
    }

    /// For a clean quit after any active work completes. Exclude arrivals
    /// queued by the UI so they and unsettled files get a pass next launch.
    /// Never enumerate the directory here. A late file hasn't been handled.
    public func checkpoint(folderID: UUID, excluding queued: Set<String> = []) -> WatchBaseline? {
        guard let session = sessions[folderID], session.task != nil, !session.includingExisting else { return nil }
        var observed = session.baseline
        for (name, file) in session.delivered where !queued.contains(name) { observed[name] = file }
        for (name, file) in session.suppressed { observed[name] = file }
        return WatchBaseline(folderID: folderID, stamp: session.root.stamp, observed: observed)
    }

    /// Re-evaluate the folder after its rules change, preserving user undos.
    /// New-arrivals-only sessions must never backfill their original baseline.
    public func rescan(folderID: UUID) {
        guard let session = sessions[folderID], session.includingExisting else { return }
        session.revision &+= 1
        session.pending.removeAll()
        session.delivered.removeAll()
        session.exclusions = session.exclusions.filter { $0.value.restored }
        session.watcher.rescan()
    }

    /// Check after planning and immediately before applying. A file that
    /// changed since delivery must settle again before another attempt.
    public func isCurrent(folderID: UUID, filename: String) -> Bool {
        guard let session = sessions[folderID], let stamp = session.delivered[filename] else { return false }
        if (try? session.root.current(filename)) == stamp { return true }
        session.invalidate([filename])
        return false
    }

    /// FSEvents may combine our move and the next download into one signal.
    /// A successful move proves the previous name left even if we never saw a gap.
    public func didMove(folderID: UUID, names: Set<String>) {
        guard !names.isEmpty else { return }
        sessions[folderID]?.invalidate(names)
    }

    /// Cancel pending or queued deliveries for a file returned by undo.
    /// An explicit preview remains available if the user wants to refile it.
    public func didRestore(folderID: UUID, names: Set<String>) {
        guard !names.isEmpty, let session = sessions[folderID] else { return }
        session.invalidate(names)
        do {
            for name in names {
                guard let item = try session.root.current(name, includeBusy: true) else { continue }
                session.suppressed[name] = item
                session.exclusions[name] = WatchExclusion(folderID: folderID, filename: name,
                                                           restored: true, fingerprint: item)
            }
        } catch {
            stop(folderID)
            onIssue(folderID, error.localizedDescription)
        }
    }

    public func stop(_ id: UUID) {
        sessions.removeValue(forKey: id)?.task?.cancel()
    }
}
