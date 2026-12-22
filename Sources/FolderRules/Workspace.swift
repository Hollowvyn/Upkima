import AppUpdates
import Foundation
import Observation
import RuleCore
import RuleStorage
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
    enum Destination { case folder, appUpdates, settings }

    let directory: URL
    let testing: Bool
    let updates = Updates()
    let appUpdates: AppUpdatesViewModel
    var pendingUpdate: String?

    private(set) var config = Configuration()
    var history: [Activity] = []
    private(set) var selection: UUID?
    // A closed window can be recreated while the same activity page is open.
    var activityFilter = ActivityFilter()
    var page = Page.rules {
        didSet {
            if oldValue == .activity && page != .activity { activityFilter = ActivityFilter() }
        }
    }
    var destination = Destination.folder
    private var beforeSettings = Destination.folder
    private var pendingAppUpdates = false
    var sheet: Sheet?
    var notice: Notice?
    var failure: String?
    var work: String? = "Opening local database…"
    var progress: String?
    var review: PreviewSelection?
    private(set) var issues: [UUID: String] = [:]
    private(set) var active: Set<UUID> = []

    var showCommands = false
    var search = "" { didSet { selectedCommandID = nil } }
    var selectedCommandID: Command.ID?
    var hotkeyWorks = false
    var login = SMAppService.Status.notRegistered

    @ObservationIgnored var store: Store?
    @ObservationIgnored private var arrivals: [UUID: Set<String>] = [:]
    @ObservationIgnored private(set) lazy var watcher = ArrivalWatcher(
        onArrival: { [weak self] id, names in
            self?.arrivals[id, default: []].formUnion(names)
            self?.drain()
        },
        onIssue: { [weak self] id, reason in self?.watchFailed(id, reason) }
    )

    init(directory: URL, testing: Bool) {
        self.directory = directory
        self.testing = testing
        appUpdates = AppUpdateServices.makeModel(testing: testing)
    }

    var folder: WatchedFolder? {
        guard let selection else { return nil }
        return config.folders.first { $0.id == selection }
    }
    var busy: Bool { work != nil || failure != nil }
    var canQuit: Bool { work == nil && !appUpdates.isInstalling }
    var hasPresentation: Bool { sheet != nil || !appUpdates.runningPrompt.isEmpty }
    var canWatch: Bool { folder?.rules.contains { $0.enabled && $0.ignore != true } == true }
    var canPreview: Bool { folder?.rules.contains(where: \.enabled) == true }

    // MARK: - Storage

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
            AppUpdateServices.start(workspace: self)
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

    // MARK: - Navigation

    // Keep the previous folder and its preview while reviewing app updates.
    func openFolder(_ id: UUID) {
        select(id, page: destination != .folder && selection == id ? page : .rules)
    }

    func select(_ id: UUID?, page next: Page = .rules) {
        guard !busy, !hasPresentation else { return }
        destination = .folder
        notice = nil
        if selection != id {
            review = nil
            activityFilter = ActivityFilter()
        }
        selection = id
        page = next
        if next == .preview && review == nil && canPreview { preview() }
    }

    func showSettings() {
        guard !busy, !hasPresentation else { return }
        login = testing ? .notRegistered : SMAppService.mainApp.status
        activityFilter = ActivityFilter()
        if destination != .settings { beforeSettings = destination }
        destination = .settings
        notice = nil
    }

    func closeSettings() {
        guard destination == .settings, !hasPresentation else { return }
        destination = beforeSettings
        notice = nil
    }

    func showAppUpdates() {
        // A notification can arrive before the store opens or during a rule edit.
        pendingAppUpdates = busy || sheet != nil
        guard !pendingAppUpdates else { return }
        showCommands = false
        destination = .appUpdates
        notice = nil
    }

    // MARK: - Folders and rules

    func add(_ url: URL) {
        guard !busy else { return }
        var new: WatchedFolder
        do {
            let path = try url.resolvedDirectoryPath()
            guard path != "/", path.rangeOfCharacter(from: .controlCharacters) == nil,
                  path != directory.path, !path.hasPrefix(directory.path + "/") else {
                tell("Choose a specific folder outside the app’s data directory.", error: true)
                return
            }
            new = try .selected(path: path)
        } catch { fail(error); return }
        let path = new.path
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
                    review = nil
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
        if stop { pause(edited.id) }
        else { watcher.updateRules(edited) }
        review = nil
        page = .rules
        notice = nil
        return true
    }

    // MARK: - Automatic moves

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

    func pause(_ id: UUID) {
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

    func completed() {
        progress = nil
        work = nil
        if pendingAppUpdates { showAppUpdates() }
        drain()
    }

    // A single lane for preview and execution. Arrivals during a run wait here.
    private func drain() {
        guard !busy, sheet == nil else { return }
        while let (id, names) = arrivals.popFirst() {
            guard active.contains(id), let folder = config.folders.first(where: { $0.id == id }) else { continue }
            work = "Checking new arrivals…"
            Task {
                defer { completed() }
                do { try await processArrivals(names, in: folder) }
                catch { watchFailed(id, error.localizedDescription) }
            }
            return
        }
    }

    func sheetClosed() {
        if pendingAppUpdates { showAppUpdates() }
        drain()
    }

    func didRestore(_ name: String, in folderID: UUID) {
        watcher.didRestore(folderID: folderID, names: [name])
        arrivals[folderID]?.remove(name)
    }
}
