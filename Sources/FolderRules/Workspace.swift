import AppKit
import Observation
import RuleCore
import ServiceManagement

enum Page: String, CaseIterable {
    case rules = "Rules", preview = "Preview", activity = "Activity"
}


enum Sheet: Identifiable {
    case editor(Rule?)
    case restore(Backup)
    var id: String {
        switch self {
        case .editor(let rule): rule?.id.uuidString ?? "new"
        case .restore: "restore"
        }
    }
}

@MainActor @Observable
final class Workspace {
    let directory: URL
    let testing: Bool
    let updates = Updates()
    var config = Configuration()
    var history: [Activity] = []
    var selection: UUID?
    var page = Page.rules
    var settings = false
    var sheet: Sheet?
    var notice: Notice?
    var failure: String?
    var work: String? = "Opening local database…"
    var plans: [Plan]?
    var unmatched: [UnmatchedFile] = []
    var showUnmatched = false
    var excluded: Set<String> = []
    var issues: [UUID: String] = [:]
    var active: Set<UUID> = []
    var showCommands = false
    var search = ""
    var commandIndex = 0
    var hotkeyWorks = false
    var login = SMAppService.Status.notRegistered

    @ObservationIgnored var store: Store?
    @ObservationIgnored private var arrivals: [UUID: Set<String>] = [:]
    @ObservationIgnored private lazy var watcher = ArrivalWatcher(
        onArrival: { [weak self] id, names in
            self?.arrivals[id, default: []].formUnion(names)
            self?.drain()
        },
        onIssue: { [weak self] id, reason in self?.watchFailed(id, reason) }
    )

    init(directory: URL, testing: Bool) {
        self.directory = directory
        self.testing = testing
    }

    var folder: WatchedFolder? { config.folders.first { $0.id == selection } }
    var busy: Bool { work != nil || failure != nil }
    var canWatch: Bool { folder?.rules.contains { $0.enabled && $0.ignore != true } == true }
    var canPreview: Bool { folder?.rules.contains(where: \.enabled) == true }
    var selectedPlans: [Plan] { (plans ?? []).filter { $0.blockedReason == nil && !excluded.contains($0.id) } }
    var activity: [Activity] { history.filter { $0.folderID == selection } }

    func open() async {
        work = "Opening local database…"
        failure = nil
        defer { completed() }
        do {
            let connection = try Store(directory: directory, testing: testing)
            if let recovered = try connection.reconcile() {
                let reason = recovered.error ?? recovered.undoError
                tell(reason ?? "Recovered the last file operation. See Activity.", error: reason != nil)
            }
            var configuration = try connection.load()
            do { try configuration.validateRoutes(protectedPath: directory.path) }
            catch {
                // Keep legacy settings editable even when a route no longer passes safety checks.
                for i in configuration.folders.indices { configuration.folders[i].watching = false }
                try connection.save(configuration)
                tell("Automatic moves paused. \(error.localizedDescription)", error: true)
            }
            let checkpoints = try connection.takeCheckpoints()
            history = try connection.history()
            store = connection
            config = configuration
            selection = config.folders.first?.id
            if config.checkUpdates && !testing { updates.check() }
            for folder in configuration.folders where folder.watching {
                work = "Starting \(folder.title)…"
                do {
                    let checkpoint = checkpoints.first { $0.folderID == folder.id }
                    try await start(folder, restoring: checkpoint)
                    active.insert(folder.id)
                    if checkpoint?.overflow == true {
                        tell("\(folder.title) exceeded the 10,000-file catch-up limit. Use Preview for files added while the app was closed.")
                    }
                } catch { watchFailed(folder.id, error.localizedDescription) }
            }
        } catch { failure = error.localizedDescription }
    }

    func tell(_ message: String, error: Bool = false) { notice = Notice(text: message, error: error) }
    func fail(_ error: Error) { tell(error.localizedDescription, error: true) }

    @discardableResult
    func save(_ next: Configuration) -> Bool {
        guard let store else { return false }
        do {
            try next.validateRoutes(protectedPath: directory.path)
            try store.save(next)
            config = next
            return true
        } catch { fail(error); return false }
    }

    func select(_ id: UUID?, page next: Page = .rules) {
        guard !busy else { return }
        settings = false
        notice = nil
        if selection != id { resetPreview() }
        selection = id
        page = next
        if next == .preview && plans == nil && canPreview { preview() }
    }

    func showSettings() {
        guard !busy else { return }
        login = testing ? .notRegistered : SMAppService.mainApp.status
        settings = true
        notice = nil
    }

    func add(_ url: URL) {
        guard !busy else { return }
        guard let resolved = realpath(url.path, nil) else {
            tell("Couldn’t open that folder. Check access and try again.", error: true)
            return
        }
        defer { free(resolved) }
        let path = String(cString: resolved)
        guard path != "/", path.rangeOfCharacter(from: .controlCharacters) == nil,
              path != directory.path, !path.hasPrefix(directory.path + "/") else {
            tell("Choose a specific folder outside the app’s data directory.", error: true)
            return
        }
        var new: WatchedFolder
        do { new = try .selected(path: path) }
        catch { fail(error); return }
        for (index, old) in config.folders.enumerated() {
            if old.path == path {
                select(old.id)
                guard !old.hasSameSelection(as: new) else { return }
                guard confirm("Use the replacement folder?", "This is a different folder at the same path. Keep your existing rules and start paused.", "Use Folder") else { return }
                var replacement = config
                new.id = old.id
                new.rules = old.rules
                replacement.folders[index] = new
                if save(replacement) {
                    pause(old.id)
                    issues.removeValue(forKey: old.id)
                    resetPreview()
                    tell("Folder updated. Preview your rules before starting the watcher.")
                }
                return
            }
            if path.hasPrefix(old.path + "/") || old.path.hasPrefix(path + "/") {
                tell("That folder overlaps \(old.title). Choose a separate folder so a file only runs once.", error: true)
                return
            }
        }
        var next = config
        next.folders.append(new)
        if save(next) { select(new.id) }
    }

    func removeFolder() {
        guard !busy, let folder,
              confirm("Remove \(folder.title)?", "This stops watching and removes its rules. Your files stay where they are. Activity stays in local history until cleared.", "Remove")
        else { return }
        var next = config
        next.folders.removeAll { $0.id == folder.id }
        if save(next) {
            pause(folder.id)
            issues.removeValue(forKey: folder.id)
            select(next.folders.first?.id)
        }
    }

    @discardableResult
    func changeRules(_ mutate: (inout [Rule]) -> Void) -> Bool {
        guard !busy, let index = config.folders.firstIndex(where: { $0.id == selection }) else { return false }
        var next = config
        mutate(&next.folders[index].rules)
        let edited = next.folders[index]
        let stop = !edited.rules.contains { $0.enabled && $0.ignore != true }
        if !stop && active.contains(edited.id) && edited.rules != config.folders[index].rules,
           !approveAutomaticTrash(edited) {
            tell("No changes saved. Pause automatic moves to edit and preview the rules first.", error: true)
            return false
        }
        if stop { next.folders[index].watching = false }
        guard save(next) else { return false }
        if stop { pause(next.folders[index].id) }
        else { watcher.updateRules(next.folders[index]) }
        resetPreview()
        page = .rules
        notice = nil
        return true
    }

    private func resetPreview() {
        plans = nil
        unmatched = []
        showUnmatched = false
        excluded = []
    }

    private func start(_ folder: WatchedFolder, restoring checkpoint: WatchBaseline? = nil) async throws {
        let excluded = try store?.exclusions(for: folder) ?? []
        try await watcher.start(folder, includingExisting: folder.includeExisting == true,
                                excluding: excluded, restoring: checkpoint)
    }

    func checkpointBeforeQuit() throws {
        guard !busy, let store else { return }
        try store.saveCheckpoints(active.compactMap { id in
            watcher.checkpoint(folderID: id, excluding: arrivals[id] ?? [])
        })
    }

    private func approveAutomaticTrash(_ folder: WatchedFolder) -> Bool {
        let rules = folder.rules.filter { $0.enabled && $0.trash == true }
        guard !rules.isEmpty else { return true }
        let scope = folder.includeExisting == true ? "existing and new files" : "new arrivals"
        let list = rules.prefix(5).map(\.name).joined(separator: ", ")
        let more = rules.count > 5 ? " and \(rules.count - 5) more" : ""
        return approveTrash("Allow automatic moves to Trash in \(folder.title)?",
            "These rules can send \(scope) to macOS Trash without another prompt, including as files age.\n\n\(list)\(more)",
            "Allow Automatic Trash")
    }

    private func approveTrash(_ title: String, _ detail: String, _ action: String) -> Bool {
        // A debug UI test must never grant permission to use the real Trash.
        guard !testing else { return false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail + "\n\nFolder Rules never empties Trash. Undo needs the original item to remain there. macOS or another app may empty it."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: action)
        return alert.runModal() == .alertSecondButtonReturn
    }

    func toggleWatch(includingExisting: Bool? = nil) {
        guard !busy, canWatch, let folder,
              let index = config.folders.firstIndex(where: { $0.id == folder.id }) else { return }
        if active.contains(folder.id), includingExisting == nil {
            var next = config
            next.folders[index].watching = false
            if save(next) { pause(folder.id); tell("Watching paused. Manual previews still work.") }
            return
        }
        var selected = folder
        if let includingExisting { selected.includeExisting = includingExisting }
        selected.watching = true
        guard approveAutomaticTrash(selected) else { return }
        work = "Starting automatic moves…"
        Task {
            defer { completed() }
            do {
                try await start(selected)
                var next = config
                next.folders[index] = selected
                guard save(next) else { pause(folder.id); return }
                active.insert(folder.id)
                issues.removeValue(forKey: folder.id)
                tell(selected.includeExisting == true
                     ? "Checking existing files. New matches will also move automatically."
                     : "New matches move automatically, including arrivals while quit. Pause to skip catch-up.")
            } catch { watchFailed(folder.id, error.localizedDescription) }
        }
    }

    private func pause(_ id: UUID) {
        watcher.stop(id)
        active.remove(id)
        arrivals.removeValue(forKey: id)
    }

    private func watchFailed(_ id: UUID, _ message: String) {
        pause(id)
        issues[id] = message
        if let index = config.folders.firstIndex(where: { $0.id == id }) {
            var next = config
            next.folders[index].watching = false
            _ = save(next)
        }
    }

    func preview() {
        guard !busy, let folder, canPreview else { return }
        do { try config.validateRoutes(protectedPath: directory.path) }
        catch { fail(error); return }
        settings = false
        page = .preview
        resetPreview()
        notice = nil
        work = "Checking file names…"
        Task {
            defer { completed() }
            do {
                let review = try await Task.detached { try Engine.review(folder) }.value
                plans = review.plans
                unmatched = review.unmatched
            } catch { fail(error) }
        }
    }

    func applySelection() {
        guard !busy, !settings, !showUnmatched, page == .preview else { return }
        let batch = selectedPlans
        guard !batch.isEmpty else { return }
        let trash = batch.filter(\.trash)
        if !trash.isEmpty {
            let count = trash.count
            let message = "This selection contains \(count) file\(count == 1 ? "" : "s") for macOS Trash and \(batch.count - count) for other folders."
            guard approveTrash("Move selected files?", message, "Move Selected Files") else { return }
        }
        work = "Moving \(batch.count) file\(batch.count == 1 ? "" : "s")…"
        Task {
            await execute(batch, automatic: false)
            page = .activity
            completed()
        }
    }

    private func completed() {
        work = nil
        drain()
    }

    // A single lane for preview and execution. Arrivals during a run wait here.
    private func drain() {
        guard !busy, sheet == nil, let (id, names) = arrivals.first else { return }
        arrivals.removeValue(forKey: id)
        guard active.contains(id), let current = config.folders.first(where: { $0.id == id }) else { drain(); return }
        work = "Checking new arrivals…"
        Task {
            defer { completed() }
            do {
                let matches = try await Task.detached { try Engine.preview(current, only: names) }.value
                let ready = matches.filter { watcher.isCurrent($0) }
                if !ready.isEmpty { await execute(ready, automatic: true) }
            } catch { watchFailed(id, error.localizedDescription) }
        }
    }

    func sheetClosed() { drain() }

    private func execute(_ batch: [Plan], automatic: Bool) async {
        guard let store, let first = batch.first,
              let current = config.folders.first(where: { $0.id == first.folderID }) else { return }
        let group = UUID()
        var entries: [Activity] = []
        do {
            for plan in batch {
                // A long-running batch may outlive a volume or a settled file.
                if automatic && !watcher.isCurrent(plan) { continue }
                let result = try await store.move(plan, in: current, batchID: group, automatic: automatic)
                entries.append(result)
                if batch.count > 1 { work = "Processed \(entries.count) of \(batch.count)…" }
            }
            history = try store.history()
        } catch { stopForRecovery(error); return }

        guard !entries.isEmpty else { return }
        watcher.didMove(folderID: current.id, names: Set(entries.filter { $0.error == nil }.map(\.source)))
        if automatic {
            watcher.didFail(folderID: current.id, names: Set(entries.filter { $0.error != nil }.map(\.source)))
        }
        if first.folderID == selection {
            if automatic {
                let changed = Set(entries.map(\.source))
                plans?.removeAll { changed.contains($0.source.lastPathComponent) }
                unmatched.removeAll { changed.contains($0.name) }
                if unmatched.isEmpty { showUnmatched = false }
            } else { resetPreview() }
        }
        let failed = entries.filter { $0.error != nil }.count
        let count = entries.count - failed
        let trashed = entries.filter { $0.error == nil && $0.trashed == true }.count
        let result = "\(automatic ? "Automatically moved" : "Moved") \(count) file\(count == 1 ? "" : "s")."
            + (trashed > 0 ? " \(trashed) sent to Trash." : "")
        if !automatic || failed > 0 || current.id == selection {
            tell(failed == 0 ? result : "\(current.title) · \(result) \(failed) skipped. See Activity for details.", error: failed > 0)
        }
    }

    // If the second database write fails, keep the encrypted intent intact.
    // Opening the store again reconciles the operation without repeating it.
    private func stopForRecovery(_ error: Error) {
        for id in Array(active) { pause(id) }
        resetPreview()
        store = nil
        failure = "Automation stopped. Check disk space and try again to verify the last action. \(error.localizedDescription)"
    }

    func canRestore(_ entry: Activity) -> Bool {
        guard let folder, entry.folderID == folder.id, entry.canUndo else { return false }
        return entry.receipt?.matches(folder) == true
    }

    var latestBatch: [Activity] {
        guard let last = activity.first(where: { canRestore($0) }), let batch = last.batchID else { return [] }
        return activity.filter { $0.batchID == batch && canRestore($0) }
    }

    func undoLast() { undo(latestBatch) }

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
        settings = false
        page = .activity
        resetPreview()
        Task {
            defer { completed() }
            var restored = 0
            var blocked: String?
            do {
                for entry in entries {
                    let result = try await store.undo(entry.id, in: folder)
                    if result.undoneAt != nil {
                        restored += 1
                        watcher.didRestore(folderID: folder.id, names: [entry.source])
                        arrivals[folder.id]?.remove(entry.source)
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
