import AppKit
import AppUpdates
import AppUpdatesFeature
import AppCleanerFeature
import FolderFeatures
import InstalledApps
import LocalStore
import MacFileSystem
import Observation
import RuleApplication
import RuleCore
import ServiceManagement
import SharedUI

/// Composition and lifetime for one menu bar application, independent of NSWindow.
@MainActor @Observable
final class AppSession {
    let directory: URL
    let testing: Bool
    let folderAlerts: FolderAlerts
    @ObservationIgnored var pendingFolderAlert: String?
    let router = WorkspaceRouter()
    let activityModel = ActivityViewModel()
    let updates = Updates()
    let installedApps: InstalledAppsService
    let applicationOperations: ApplicationOperationRegistry
    let applicationProtection: ApplicationProtectionSource
    let appUpdateRuntime: UpdateRuntime
    let appUpdates: AppUpdatesViewModel
    let appCleaner = AppCleanerViewModel()
    let cleanerFixtureRoot: URL?
    #if DEBUG
    let healthFixtureProcesses: HealthFixtureProcesses?
    #endif
    // Payloads live only in the window session. A presentation identity
    // distinguishes two successive edits of the same rule.
    var presentedSheet: (id: UUID, value: Sheet)?
    var pendingUpdate: String?
    @ObservationIgnored private var retryNotice: (UUID, Notice)?
    var restoreReview: ConfigurationReview?
    var restoreUndo: ConfigurationUndo?
    var notice: Notice?
    var failure: String?
    var work: String? = "Opening local database…"
    var progress: String?
    var review: PreviewSelection?
    var search = "" { didSet { selectedCommandID = nil } }
    var selectedCommandID: Command.ID?
    var hotkeyWorks = false
    var login = SMAppService.Status.notRegistered
    var config = Configuration() {
        didSet {
            activityModel.show(folder)
            appCleaner.updateProtectedDirectories(config.effectiveProtectedDirectoryPaths)
            if oldValue.effectiveProtectedDirectoryPaths != config.effectiveProtectedDirectoryPaths { refreshSmartDelete() }
        }
    }
    @ObservationIgnored private var reconnecting: Set<UUID> = []
    var runtime: AutomationRuntime?
    @ObservationIgnored var duplicateSizeTask: Task<Void, Never>?
    @ObservationIgnored var duplicateSizeGeneration = UUID()
    @ObservationIgnored var smartDeleteMonitor: SmartDeleteMonitor?
    @ObservationIgnored var smartDeleteGeneration = UUID()
    @ObservationIgnored var smartDeleteRevision: UInt64 = 0
    @ObservationIgnored var cleanerJournal: ApplicationCleanupJournal?
    @ObservationIgnored var cleanerService: ApplicationCleanerService?
    @ObservationIgnored var backupService: ApplicationBackupService?
    @ObservationIgnored var backupJournal: ApplicationBackupJournal?
    @ObservationIgnored var healthService: ApplicationHealthService?
    @ObservationIgnored var cleanerTask: Task<Void, Never>?
    @ObservationIgnored var cleanerManagedReview: ApplicationCleanerManagedReview?
    @ObservationIgnored var store: Store?
    @ObservationIgnored var repository: FolderRepository?
    @ObservationIgnored var rules: RuleService?
    @ObservationIgnored var editSession: EditSession?
    @ObservationIgnored private var opening = false

    init(directory: URL, testing: Bool) {
        self.directory = directory
        self.testing = testing
        folderAlerts = FolderAlerts.make(testing: testing)
        let fixture = testing || AppBuild.isDebug ? directory.appending(component: "CleanerFixture") : nil
        cleanerFixtureRoot = fixture
        let fixtureRunning: InstalledAppsService.RunningApplications
        #if DEBUG
        let testProcesses = testing ? HealthFixtureProcesses() : nil
        healthFixtureProcesses = testProcesses
        if let testProcesses { fixtureRunning = { await testProcesses.current() } }
        else { fixtureRunning = { [] } }
        #else
        fixtureRunning = { [] }
        #endif
        let inventory = fixture.map {
            InstalledAppsService(roots: [$0.appending(component: "Applications")], supportHome: $0.appending(component: "Home"), runningApplications: fixtureRunning,
                                 componentReceiptCheck: { _ in .unclaimed },
                                 duplicateVolumeProbe: { app in DuplicateVolumeEvidence(kind: .internalVolume, readOnly: false, device: app.identity?.device) })
        } ?? InstalledAppsService()
        let registry = ApplicationOperationRegistry()
        let protection = ApplicationProtectionSource()
        installedApps = inventory
        applicationOperations = registry
        applicationProtection = protection
        let updates = AppUpdateServices.makeRuntime(testing: testing, inventory: inventory, registry: registry,
                                                    protection: protection)
        appUpdateRuntime = updates
        appUpdates = AppUpdatesViewModel(runtime: updates) { path in
            guard !testing, FileManager.default.fileExists(atPath: path) else { return nil }
            return NSWorkspace.shared.icon(forFile: path)
        }
    }

    var folder: WatchedFolder? { config.folders.first { $0.id == selection } }
    var active: Set<UUID> { runtime?.active ?? [] }
    var issues: [UUID: String] { runtime?.issues ?? [:] }
    var busy: Bool { work != nil || failure != nil }
    var canChangeProtectedDirectories: Bool { !busy && !appUpdates.isInstalling && !appCleaner.isMutating && !appCleaner.hasPendingApplicationOperation }
    var canQuit: Bool { work == nil && runtime?.executing == nil && runtime?.manual == nil && !appUpdates.isInstalling && !appCleaner.isMutating }
    var hasPresentation: Bool { restoreReview != nil || sheet != nil || appUpdates.quitApproval != nil || appCleaner.confirmation != nil || appCleaner.duplicateRetention != nil || appCleaner.backupReview != nil || appCleaner.healthReview != nil }
    var canWatch: Bool { folder?.rules.contains { $0.enabled && $0.ignore != true } == true }
    var canPreview: Bool {
        guard let folder else { return false }
        return folder.archiveRetentionDays != nil || folder.rules.contains(where: \.enabled)
    }
    var history: [Activity] {
        get { activityModel.history }
        set { activityModel.refresh(newValue) }
    }
    var latestBatchID: UUID? { activityModel.latestBatchID }
    var latestBatch: [Activity] { activityModel.latestBatch }

    private nonisolated static func bootstrap(directory: URL, testing: Bool) async throws -> (Store, Activity?) {
        let store = try Store(directory: directory, testing: testing)
        let coordinator = FileCoordinator(repository: FolderRepository(store), files: LiveFileOperations())
        let recovered = try coordinator.reconcile()
        try store.retireLegacyArchiveAfterVerifiedRestart()
        return (store, recovered)
    }

    func open(files: (any FileEffects)? = nil) async {
        guard !opening, !appCleaner.isMutating else { return }
        opening = true
        applicationProtection.store = nil
        work = "Opening local database…"
        await stopSmartDelete()
        cancelDuplicateSize()
        runtime?.shutdown()
        await runtime?.waitForCurrentFile()
        runtime = nil
        failure = nil
        review = nil
        defer {
            opening = false
            completed()
        }
        do {
            let (connection, recovered) = try await Self.bootstrap(directory: directory, testing: testing)
            let repository = FolderRepository(connection)
            let readProtectedDirectories: @Sendable () throws -> [String] = {
                try repository.load().effectiveProtectedDirectoryPaths
            }
            let effects = files ?? LiveFileOperations(userProtectedDirectories: readProtectedDirectories)
            let coordinator = FileCoordinator(repository: repository, files: effects)
            let watcher = ArrivalWatcher(
                userProtectedDirectories: readProtectedDirectories,
                onInvalidation: { [weak self] id, names in self?.runtime?.invalidate(id, names: names) },
                onArrival: { [weak self] id, names in self?.runtime?.receive(id, names: names) },
                onIssue: { [weak self] id, message in self?.watchProblem(id, message: message) }
            )
            let runtime = AutomationRuntime(repository: repository, coordinator: coordinator, watcher: watcher) {
                [weak self] event in self?.receive(event)
            }
            if let recovered {
                let reason = recovered.error ?? recovered.undoError
                tell(reason ?? "Recovered the last file operation. See Activity.", error: reason != nil)
            }
            var configuration = try repository.load()
            do { try configuration.validateRoutes(protectedPath: directory.path) }
            catch {
                let previous = configuration
                for i in configuration.folders.indices { configuration.folders[i].watching = false }
                try repository.commit(configuration, replacing: previous)
                tell("Automatic moves paused. \(error.localizedDescription)", error: true)
            }
            let checkpoints = try connection.read().checkpoints
            history = try repository.history()
            self.store = connection
            applicationProtection.store = connection
            self.repository = repository
            self.rules = RuleService(repository: repository, protectedPath: directory.path)
            self.runtime = runtime
            config = configuration
            await attachAppCleaner(connection)
            router.select(configuration.folders.first?.id)
            activityModel.show(folder)
            AppUpdateServices.start(session: self)
            if config.checkUpdates && !testing { updates.check() }
            for folder in configuration.folders where folder.watching {
                guard failure == nil else { return }
                if folder.volumeIsOffline { runtime.waitForVolume(folder.id); continue }
                work = "Starting \(folder.title)…"
                do {
                    let checkpoint = checkpoints.first { $0.folderID == folder.id }
                    try await runtime.start(folder, checkpoint: checkpoint)
                    if checkpoint?.overflow == true {
                        tell("\(folder.title) exceeded the 10,000-file catch-up limit. Use Preview for files added while the app was closed.")
                    }
                } catch { watchProblem(folder.id, message: error.localizedDescription) }
            }
            folderAlerts.monitor(self)
        } catch { failure = error.localizedDescription }
    }

    private func watchProblem(_ id: UUID, message: String) {
        if let folder = config.folders.first(where: { $0.id == id && $0.watching }), folder.volumeIsOffline {
            runtime?.waitForVolume(id)
            folderAlerts.refresh(self)
        } else { runtime?.failed(id, message: message) }
    }

    func volumesChanged(ejecting path: String? = nil) {
        guard let runtime, let repository, failure == nil else { return }
        defer { folderAlerts.refresh(self) }
        for folder in config.folders where folder.watching && folder.volumeMount != nil {
            let id = folder.id
            if folder.volumeMount == path || folder.volumeIsOffline {
                runtime.waitForVolume(id)
                continue
            }
            guard runtime.waiting.contains(id), reconnecting.insert(id).inserted else { continue }
            Task {
                defer { reconnecting.remove(id); folderAlerts.refresh(self) }
                await runtime.waitForBoundary(in: id)
                guard self.runtime === runtime, runtime.waiting.contains(id),
                      config.folders.contains(folder), !folder.volumeIsOffline else { return }
                do {
                    try await runtime.start(folder, checkpoint: repository.checkpoint(for: id))
                } catch {
                    guard self.runtime === runtime, runtime.waiting.contains(id), !folder.volumeIsOffline,
                          !(error is CancellationError) else { return }
                    runtime.stop(id)
                    runtime.failed(id, message: "Cannot resume \(folder.title). Review and reselect the original folder. \(error.localizedDescription)")
                }
            }
        }
    }

    private func receive(_ event: AutomationRuntime.Event) {
        guard failure == nil else { return }
        switch event {
        case .changed(let id, let entries):
            folderAlerts.record(entries, in: id)
            if retryNotice?.0 == id, notice == retryNotice?.1, runtime?.health(id)?.retries == 0 {
                notice = nil
                retryNotice = nil
            }
            do {
                history = try repository?.history() ?? []
                if selection == id { review?.removeFiles(named: Set(entries.map(\.source))) }
                if entries.contains(where: { $0.error != nil }) {
                    tell("Some automatic moves were blocked. See Activity.", error: true)
                }
            } catch { stopForRecovery(error.localizedDescription) }
        case .retrying(let id, let attempt):
            if selection == id {
                tell("File temporarily unavailable. Automatic retry \(attempt) of 3 is scheduled.")
                if let notice { retryNotice = (id, notice) }
            }
        case .unavailable(let id, let message):
            folderAlerts.observe(id, problem: .unavailable)
            if let repository, let index = config.folders.firstIndex(where: { $0.id == id }) {
                var next = config
                next.folders[index].watching = false
                do {
                    try repository.commit(next, replacing: config)
                    config = next
                } catch {
                    stopForRecovery(error.localizedDescription)
                    return
                }
            }
            tell(message, error: true)
        case .recovery(let message): stopForRecovery(message)
        }
    }

    func stopForRecovery(_ message: String) {
        guard failure == nil else { return }
        runtime?.shutdown()
        sheet = nil
        review = nil
        store = nil
        applicationProtection.store = nil
        cancelSmartDeleteForTermination()
        cancelDuplicateSize()
        cleanerTask?.cancel()
        appCleaner.dismissBackupReview()
        appCleaner.dismissHealthReview()
        appUpdateRuntime.detachStorage()
        repository = nil
        rules = nil
        failure = "Automation stopped. Try again to verify the last action. \(message)"
    }

    func checkpointBeforeQuit() throws {
        if pendingUpdate != nil, busy || runtime == nil || store == nil {
            throw StorageError("Upkima could not verify the watcher state.")
        }
        guard !busy else { return }
        try runtime?.checkpoint()
    }

    func tell(_ message: String, error: Bool = false) { notice = Notice(text: message, error: error) }
    func fail(_ error: Error) { tell(error.localizedDescription, error: true) }

    @discardableResult
    func save(_ next: Configuration) -> Bool {
        guard let rules else { return false }
        do {
            try rules.commit(next, replacing: config)
            config = next
            return true
        } catch { fail(error); return false }
    }

    func completed() {
        progress = nil
        work = nil
        if let alert = pendingFolderAlert {
            pendingFolderAlert = nil
            openAlert(alert)
        } else if router.pendingAppUpdates { showAppUpdates() }
    }
}
