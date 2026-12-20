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
        var task: Task<Void, Never>?
        var known: Set<String> = []
        var pending: [String: Snapshot] = [:]
        var delivered: [String: Snapshot] = [:]

        init(folder: WatchedFolder) throws {
            root = try WatchRoot(folder: folder)
            watcher = try FileWatcher(path: folder.path)
        }

        deinit { task?.cancel() }

        /// Matching a name in two scans at least 1.5 seconds apart catches
        /// unfinished copies without reacting to edits of pre-existing files.
        func observe(_ files: [String: Snapshot]) -> Set<String> {
            known.formIntersection(files.keys)
            delivered = delivered.filter { files[$0.key] != nil }
            let candidates = files.filter { !known.contains($0.key) }
            let ready = Set(candidates.keys.filter { pending[$0] == candidates[$0] })
            for name in ready { delivered[name] = candidates[name] }
            known.formUnion(ready)
            pending = candidates.filter { !ready.contains($0.key) }
            return ready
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

    public func start(_ folder: WatchedFolder) async throws {
        let id = folder.id
        stop(id)
        let session = try Session(folder: folder)
        sessions[id] = session
        let root = session.root
        do {
            // Subscribe first so events during the initial scan are buffered.
            let files = try await Task.detached(priority: .utility) { try root.snapshot() }.value
            try Task.checkCancellation()
            guard sessions[id] === session else { throw CancellationError() }
            session.known = Set(files.keys)
        } catch {
            if sessions[id] === session { stop(id) }
            throw error
        }

        let changes = session.watcher.changes
        session.task = Task { [weak self, weak session] in
            do {
                for await _ in changes {
                    let files = try await Task.detached(priority: .utility) { try root.snapshot() }.value
                    guard let session, self?.sessions[id] === session else { return }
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

    /// Check after planning and immediately before applying. A file that
    /// changed since delivery must settle again before another attempt.
    public func isCurrent(folderID: UUID, filename: String) -> Bool {
        guard let session = sessions[folderID], let stamp = session.delivered[filename] else { return false }
        if (try? session.root.current(filename)) == stamp { return true }
        session.known.remove(filename)
        session.delivered.removeValue(forKey: filename)
        session.watcher.rescan()
        return false
    }

    /// FSEvents may combine our move and the next download into one signal.
    /// A successful move proves the previous name left even if we never saw a gap.
    public func didMove(folderID: UUID, names: Set<String>) {
        guard !names.isEmpty, let session = sessions[folderID] else { return }
        session.known.subtract(names)
        for name in names {
            session.pending.removeValue(forKey: name)
            session.delivered.removeValue(forKey: name)
        }
        session.watcher.rescan()
    }

    public func stop(_ id: UUID) {
        sessions.removeValue(forKey: id)?.task?.cancel()
    }
}
