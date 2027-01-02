import AppKit
import FolderFeatures
import MacFileSystem
import RuleApplication
import RuleCore
import ServiceManagement

enum Sheet {
    case editor(Rule?)
    case restore(Backup)
    case copyRules(WatchedFolder, UUID?)
    case group(FolderGroup?)
}

extension AppSession {
    var destination: WorkspaceRouter.Destination { router.destination }
    var page: Page { router.page }
    var selection: UUID? { router.selection }
    var showCommands: Bool {
        get { router.palette }
        set { router.palette = newValue && !hasPresentation }
    }
    var sheet: Sheet? {
        get { presentedSheet?.value }
        set {
            if case .editor = newValue, let folder, let runtime {
                do {
                    let session = try runtime.beginEdit(folder)
                    editSession = session
                    if runtime.executing == folder.id {
                        work = "Finishing the current move…"
                        Task {
                            defer { completed() }
                            await runtime.waitForBoundary(in: folder.id)
                            guard self.runtime === runtime, editSession?.id == session.id else { return }
                            guard self.folder == folder, failure == nil else {
                                self.sheet = nil
                                return
                            }
                            self.sheet = newValue
                        }
                        return
                    }
                } catch { fail(error); return }
            } else if let session = editSession {
                runtime?.endEdit(session)
                editSession = nil
            }
            router.palette = false
            presentedSheet = newValue.map { (UUID(), $0) }
        }
    }

    func dismissSheet(_ id: UUID) {
        guard presentedSheet?.id == id else { return }
        sheet = nil
    }

    func dismissNotice() { notice = nil }

    func sheetClosed() {
        if router.pendingAppUpdates { showAppUpdates() }
    }

    func openFolder(_ id: UUID) {
        select(id, page: destination != .folder && selection == id ? page : .rules)
    }

    func select(_ id: UUID?, page next: Page = .rules) {
        guard !busy, !hasPresentation else { return }
        if let id, !config.folders.contains(where: { $0.id == id }) { return }
        if selection != id { review = nil }
        if page == .activity && next != .activity { activityModel.setFilter(ActivityFilter()) }
        router.select(id, page: next)
        activityModel.show(folder)
        notice = nil
        if next == .preview && review == nil && canPreview { preview() }
    }

    func showSettings() {
        guard !busy, !hasPresentation else { return }
        login = testing ? .notRegistered : SMAppService.mainApp.status
        activityModel.setFilter(ActivityFilter())
        router.settings()
        notice = nil
    }

    func closeSettings() {
        guard destination == .settings, !hasPresentation else { return }
        router.done(available: config.folders)
        activityModel.show(folder)
        notice = nil
    }

    func showAppUpdates() {
        router.pendingAppUpdates = busy || sheet != nil || appCleaner.confirmation != nil || appCleaner.duplicateRetention != nil || appCleaner.backupReview != nil || appCleaner.healthReview != nil
        guard !router.pendingAppUpdates else { return }
        router.updates()
        notice = nil
    }

    func showAppCleaner() {
        guard !busy, !hasPresentation else { return }
        let enteringCleaner = destination != .appCleaner
        router.cleaner()
        notice = nil
        if appCleaner.mode == .backups {
            if enteringCleaner { refreshBackups() }
        } else if appCleaner.mode == .health {
            if enteringCleaner && appCleaner.healthScan == nil { refreshHealth() }
        } else if !appCleaner.hasScanned || (enteringCleaner && appCleaner.review == nil) {
            refreshAppCleaner()
        }
    }

    func screen(for folder: WatchedFolder) -> FolderScreen {
        let token = editSession?.id
        let preview = review
        let sheetID = presentedSheet?.id
        let protected = config.effectiveProtectedDirectoryPaths
        return FolderScreen(folder: folder, page: page, watching: active.contains(folder.id),
                            health: { [weak self] in self?.runtime?.health(folder.id) },
                            issue: issues[folder.id], loading: work != nil, review: review,
                            activityModel: activityModel, send: { [weak self] action in
            guard let self, self.folder == folder else { return }
            if case .applySelection = action, self.review !== preview { return }
            if case .confirmImport = action, self.presentedSheet?.id != sheetID { return }
            self.send(action, in: folder)
        }, save: { [weak self] rule, mode in
            guard let self, let token, self.editSession?.id == token, self.presentedSheet?.id == sheetID,
                  try self.saveRule(rule, start: mode) else {
                throw StorageError("This editor is no longer current. Reopen the rule.")
            }
        }, chooseDestination: {
            let message = "Choose a folder on the same volume. Upkima needs access to move matches here and restore them on undo."
            guard let url = NSOpenPanel.chooseDirectory(prompt: "Use Destination", message: message) else { return nil }
            return try Destination.selected(path: url.resolvedDirectoryPath())
        }, sample: { try await DraftPreview.load(folder: $0, rule: $1, userProtectedDirectories: protected) })
    }

    private func send(_ action: FolderAction, in folder: WatchedFolder) {
        switch action {
        case .select(let page): select(folder.id, page: page)
        case .watch(let mode): toggleWatch(includingExisting: mode)
        case .reveal: NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder.path)])
        case .reselect: chooseFolder()
        case .requestFileSettings: requestFileSettings()
        case .removeFolder: removeFolder()
        case .recursionDepth(let depth): changeDepth(depth)
        case .archiveRetention(let days): changeArchiveRetention(days)
        case .newRule: newRule()
        case .edit(let rule): editRule(rule, in: folder.id)
        case .update(let rule, let index, let change):
            if change == .delete && !confirm("Delete \(rule.name)?", "Already moved files stay in place.", "Delete") { return }
            updateRule(rule, at: index, in: folder.id, change: change)
        case .template(let template): startTemplate(template)
        case .preview: preview()
        case .applySelection: applySelection()
        case .undoLast: undoLast()
        case .undo(let row): undo([row])
        case .copyRules(let rule): beginRuleCopy(rule)
        case .importRules: importRules()
        case .confirmImport(let index): confirmImport(source: index)
        }
    }
}
