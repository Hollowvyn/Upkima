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
    var canPreview: Bool { folder?.rules.contains(where: \.enabled) == true }
    var selectedPlans: [Plan] { (plans ?? []).filter { $0.blockedReason == nil && !excluded.contains($0.id) } }
    var activity: [Activity] { history.filter { $0.folderID == selection } }

    func open() async {
        work = "Opening local database…"
        failure = nil
        defer { completed() }
        do {
            let connection = try Store(directory: directory, testing: testing)
            let configuration = try connection.load()
            history = try connection.history()
            store = connection
            config = configuration
            selection = config.folders.first?.id
            if config.checkUpdates && !testing { updates.check() }
            for folder in configuration.folders where folder.watching {
                work = "Starting \(folder.title)…"
                do {
                    try await watcher.start(folder)
                    active.insert(folder.id)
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
        let stop = !next.folders[index].rules.contains(where: \.enabled)
        if stop { next.folders[index].watching = false }
        guard save(next) else { return false }
        if stop { pause(next.folders[index].id) }
        resetPreview()
        page = .rules
        notice = nil
        return true
    }

    private func resetPreview() {
        plans = nil
        excluded = []
    }

    func toggleWatch() {
        guard !busy, canPreview, let folder,
              let index = config.folders.firstIndex(where: { $0.id == folder.id }) else { return }
        if active.contains(folder.id) {
            var next = config
            next.folders[index].watching = false
            if save(next) { pause(folder.id); tell("Watching paused. Manual previews still work.") }
            return
        }
        work = "Starting watcher…"
        Task {
            defer { completed() }
            do {
                try await watcher.start(folder)
                var next = config
                next.folders[index].watching = true
                guard save(next) else { pause(folder.id); return }
                active.insert(folder.id)
                issues.removeValue(forKey: folder.id)
                tell("Watching new arrivals. Use Preview for files already here.")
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
        settings = false
        page = .preview
        resetPreview()
        notice = nil
        work = "Checking file names…"
        Task {
            defer { completed() }
            do { plans = try await Task.detached { try Engine.preview(folder) }.value }
            catch { fail(error) }
        }
    }

    func applySelection() {
        guard !busy, !settings, page == .preview else { return }
        let batch = selectedPlans
        guard !batch.isEmpty else { return }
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
                let ready = matches.filter { watcher.isCurrent(folderID: id, filename: $0.source.lastPathComponent) }
                if !ready.isEmpty { await execute(ready, automatic: true) }
            } catch { watchFailed(id, error.localizedDescription) }
        }
    }

    func sheetClosed() { drain() }

    private func execute(_ batch: [Plan], automatic: Bool) async {
        guard let store else { return }
        let entries = await Task.detached {
            batch.map { plan in
                var problem: String?
                do { try Engine.apply(plan) }
                catch { problem = error.localizedDescription }
                return Activity(folderID: plan.folderID, ruleName: plan.ruleName, source: plan.source.lastPathComponent,
                                destination: plan.destination.deletingLastPathComponent().lastPathComponent + "/" +
                                    plan.destination.lastPathComponent, error: problem)
            }
        }.value
        if let first = batch.first {
            watcher.didMove(folderID: first.folderID, names: Set(entries.filter { $0.error == nil }.map(\.source)))
        }
        if let first = batch.first, first.folderID == selection {
            if automatic {
                let changed = Set(batch.map(\.id))
                plans?.removeAll { changed.contains($0.id) }
            } else { resetPreview() }
        }
        history = Array((entries.reversed() + history).prefix(500))
        do { try store.append(entries) }
        catch {
            for id in Array(active) { watchFailed(id, "History could not be saved. Check disk space before restarting.") }
            tell("Moves were attempted but the log could not be saved. Check Activity before quitting. \(error.localizedDescription)", error: true)
            return
        }
        let failed = entries.filter { $0.error != nil }.count
        let count = entries.count - failed
        if !automatic || failed > 0 {
            let title = config.folders.first(where: { $0.id == entries.first?.folderID })?.title ?? ""
            let result = "Moved \(count) file\(count == 1 ? "" : "s")."
            tell(failed == 0 ? result : "\(title) · \(result) \(failed) skipped. See Activity for details.", error: failed > 0)
        }
    }
}
