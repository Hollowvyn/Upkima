import Foundation
import Observation

@MainActor @Observable
package final class UpdateRuntime {
    package enum Action {
        case setCadence(ScanCadence)
        case checkNow
        case checkIfDue
        case install([InstalledApp])
        case confirmQuit(UUID, Set<String>)
        case cancelPrompt(UUID)
        case stopAfterCurrent
        case open(InstalledApp)
        case enableNotifications
    }

    package private(set) var apps: [InstalledApp] = []
    package private(set) var cadence = ScanCadence.daily
    package private(set) var lastChecked: Date?
    package private(set) var isScanning = false
    package private(set) var isInstalling = false
    package private(set) var progress: String?
    package private(set) var message: String?
    package private(set) var warning: String?
    package private(set) var quitApproval: AppQuitApproval?
    package private(set) var results: [String: UpdateOutcome] = [:]
    package private(set) var canRequestNotifications: Bool
    package var isBusy: Bool { isScanning || isInstalling }
    package var updateCount: Int { apps.count { $0.available != nil } }

    @ObservationIgnored private let operations: AppUpdateOperations
    @ObservationIgnored private let executor: UpdateExecutor
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let requiresCopyIdentity: Bool
    @ObservationIgnored private var record = AppUpdateRecord()
    @ObservationIgnored private var loadRecord: (() throws -> AppUpdateRecord)?
    @ObservationIgnored private var saveRecord: ((AppUpdateRecord) throws -> Void)?
    @ObservationIgnored private var pendingStorage: (() -> Void)?
    @ObservationIgnored private var lastFailure: Date?
    private var isStale = false
    private var storageBlocked = false
    @ObservationIgnored private var currentApps: [String: InstalledApp] = [:]
    @ObservationIgnored private var onOffersChanged: (([InstalledApp]) -> Void)?
    @ObservationIgnored private var onAttempted: ((InstalledApp) -> Void)?
    @ObservationIgnored private let scheduler = UpdateScheduler()
    @ObservationIgnored private var pending: [InstalledApp] = []
    @ObservationIgnored private var batchIDs: Set<String> = []
    @ObservationIgnored private var stopRequested = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var announcing = false
    @ObservationIgnored private var inventoryRevision: UInt64 = 0
    @ObservationIgnored private var inventoryRefreshPending = false

    package init(operations: AppUpdateOperations, notificationOption: Bool = true,
                 requiresCopyIdentity: Bool = false, now: @escaping @MainActor () -> Date = { Date() }) {
        self.operations = operations
        self.executor = UpdateExecutor(operations: operations)
        self.canRequestNotifications = notificationOption
        self.now = now
        self.requiresCopyIdentity = requiresCopyIdentity
    }

    package func observeOffers(
        change: @escaping ([InstalledApp]) -> Void, attempted: @escaping (InstalledApp) -> Void
    ) {
        onOffersChanged = change
        onAttempted = attempted
        change(apps)
    }

    package func start(load: @escaping () throws -> AppUpdateRecord, save: @escaping (AppUpdateRecord) throws -> Void,
                       automatic: Bool = true) {
        scheduler.cancel()
        pendingStorage = { [weak self] in
            guard let self else { return }
            loadRecord = load
            saveRecord = save
            started = false
            results = [:]
            message = nil
            guard prepareStore() else { return }
            if automatic { checkIfDue() }
        }
        if isInstalling { stopAfterCurrent() }
        bindPendingStorage()
    }

    package func detachStorage() {
        scheduler.cancel()
        pendingStorage = nil
        loadRecord = nil
        saveRecord = nil
        started = false
        stopAfterCurrent()
    }

    @discardableResult private func bindPendingStorage() -> Bool {
        guard !isBusy, !announcing, let bind = pendingStorage else { return false }
        pendingStorage = nil
        bind()
        return true
    }

    private func prepareStore() -> Bool {
        if started { return true }
        guard let loadRecord else { return false }
        let record: AppUpdateRecord
        do { record = try loadRecord() }
        catch {
            warning = "Couldn’t read saved App Updates data. Check local storage and try again."
            return false
        }
        started = true
        storageBlocked = false
        self.record = record
        cadence = record.cadence
        lastChecked = record.lastChecked
        lastFailure = record.lastFailure
        publish(record.apps, authoritative: true)
        let legacyOffers = requiresCopyIdentity && record.apps.contains { app in
            if case .homebrew = app.route { return app.copyIdentity == nil }
            return false
        }
        isStale = record.scanWarning != nil || legacyOffers
        warning = record.scanWarning ?? (legacyOffers ? "Check for updates again to verify the installed application copies." : nil)
        if let interrupted = record.inProgress {
            isStale = true
            warning = "An update for \(interrupted.name) was interrupted. Check the installed version before retrying."
        }
        return true
    }

    package func send(_ action: Action) {
        switch action {
        case .setCadence(let cadence): setCadence(cadence)
        case .checkNow: checkNow()
        case .checkIfDue: checkIfDue()
        case .install(let apps): begin(apps)
        case .confirmQuit(let id, let allowed): confirmQuit(id, allowed: allowed)
        case .cancelPrompt(let id): cancelPrompt(id)
        case .stopAfterCurrent: stopAfterCurrent()
        case .open(let app):
            if currentApps[app.id] == app { operations.open(app) }
        case .enableNotifications: enableNotifications()
        }
    }

    private func setCadence(_ value: ScanCadence) {
        guard started, pendingStorage == nil else { return }
        var next = record
        next.cadence = value
        if persist(next) { cadence = value }
        checkIfDue()
    }

    private func checkIfDue() {
        scheduler.cancel()
        guard started, !isBusy,
              let deadline = UpdateSchedule.deadline(cadence: cadence, lastSuccess: lastChecked,
                                                     lastFailure: lastFailure, now: now()) else { return }
        let delay = deadline.timeIntervalSince(now())
        if delay <= 0 {
            checkNow()
        } else {
            scheduler.replace(after: delay) { [weak self] in self?.checkIfDue() }
        }
    }

    /// A separate application-management operation changed local facts. Old
    /// offers must not become actionable while an earlier scan finishes.
    package func inventoryDidChange() {
        inventoryRevision &+= 1
        inventoryRefreshPending = true
        isStale = true
        warning = "Installed applications changed. Checking for updates again."
        if started {
            var next = record
            next.scanWarning = warning
            _ = persist(next)
        }
        if quitApproval != nil {
            message = "The installed applications changed. Select updates again after the check."
            finish(refresh: true)
        } else if !isBusy { checkNow() }
    }

    private func checkNow() {
        guard !isBusy, pendingStorage == nil, prepareStore() else { return }
        let revision = inventoryRevision
        inventoryRefreshPending = false
        isScanning = true
        scheduler.cancel()
        Task {
            do {
                let scan = try await operations.scan()
                if revision == inventoryRevision {
                    await receive(scan, revision: revision)
                    if revision == inventoryRevision, !isStale, !storageBlocked { await announceNewReleases() }
                }
            } catch {
                if revision == inventoryRevision {
                    recordFailedScan("Couldn’t check for updates. Showing the last results.")
                }
            }
            isScanning = false
            if !bindPendingStorage() {
                if inventoryRefreshPending { checkNow() }
                else { checkIfDue() }
            }
        }
    }

    package func canUpdate(_ app: InstalledApp) -> Bool {
        guard started, pendingStorage == nil, !isStale, !storageBlocked, app.available != nil,
              case .homebrew = app.route, currentApps[app.id] == app,
              !requiresCopyIdentity || app.copyIdentity != nil else { return false }
        return true
    }

    package func isRunning(_ app: InstalledApp) -> Bool { operations.running(app) }

    private func confirmQuit(_ id: UUID, allowed ids: Set<String>) {
        guard let prompt = quitApproval, prompt.id == id else { return }
        let skipped = prompt.apps.filter { !ids.contains($0.id) }
        let skippedIDs = Set(skipped.map(\.id))
        pending.removeAll { skippedIDs.contains($0.id) }
        for app in skipped {
            results[app.id] = .skipped("Skipped during approval. Choose the app again when you’re ready.")
            onAttempted?(app)
        }
        quitApproval = nil
        runPending(allowingQuit: ids.intersection(prompt.apps.map(\.id)))
    }

    private func cancelPrompt(_ id: UUID) {
        guard quitApproval?.id == id else { return }
        message = "Update canceled."
        finish(refresh: false)
    }

    private func stopAfterCurrent() {
        guard isInstalling else { return }
        if let quitApproval { cancelPrompt(quitApproval.id) }
        else { stopRequested = true }
    }

    private func enableNotifications() {
        Task {
            if await operations.requestNotifications() {
                canRequestNotifications = false
                if started, pendingStorage == nil, !isStale, !storageBlocked { await announceNewReleases() }
            } else {
                message = "Allow Upkima notifications in System Settings. The sidebar shows available updates."
            }
        }
    }

    private func receive(_ scan: ScanResult, revision: UInt64) async {
        guard revision == inventoryRevision else { return }
        let previous = currentApps
        let fresh = Dictionary(scan.apps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = fresh.values.map { app in
            if scan.warning != nil, let old = previous[app.id], old.available != nil, old.matchesInstallation(app) {
                return old
            }
            return app
        }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        if let issue = scan.warning {
            publish(rows, authoritative: false)
            recordFailedScan(issue)
            return
        }

        var recoveryMessage: String?
        if let interrupted = record.inProgress {
            let prefix: String
            switch await operations.inspect(interrupted) {
            case .target: prefix = "The selected version of \(interrupted.name) is installed."
            case .original: prefix = "\(interrupted.name) is still on its original version."
            case .changed: prefix = "Couldn’t verify the interrupted update for \(interrupted.name). Review the installed app."
            }
            recoveryMessage = "\(prefix) Any remaining update requires approval."
        }

        guard revision == inventoryRevision else { return }
        var next = record
        next.lastChecked = now()
        next.lastFailure = nil
        next.scanWarning = nil
        next.apps = rows
        next.inProgress = nil
        guard persist(next) else { return }

        lastChecked = next.lastChecked
        lastFailure = nil
        isStale = false
        storageBlocked = false
        warning = nil
        if let recoveryMessage { message = recoveryMessage }
        let ids = Set(rows.map(\.id))
        results = results.filter { ids.contains($0.key) }
        for app in rows where previous[app.id] != app && app.release != nil {
            results[app.id] = nil
        }
        publish(rows, authoritative: true)
    }

    private func publish(_ rows: [InstalledApp], authoritative: Bool) {
        currentApps = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        apps = rows
        if authoritative { onOffersChanged?(rows) }
    }

    private func recordFailedScan(_ issue: String) {
        isStale = true
        warning = issue
        lastFailure = now()
        var next = record
        next.scanWarning = issue
        next.lastFailure = lastFailure
        persist(next)
    }

    private func announceNewReleases() async {
        guard !announcing else { return }
        announcing = true
        defer { announcing = false; bindPendingStorage() }
        let seen = Set(record.announced)
        let new = apps.compactMap { app -> (UpdateRelease, String)? in
            guard let release = app.release, !seen.contains(release) else { return nil }
            return (release, app.name)
        }
        guard !new.isEmpty, await operations.notify(new.map(\.1)) else { return }
        var next = record
        next.announced = Array((next.announced + new.map(\.0)).suffix(4_096))
        canRequestNotifications = false
        persist(next)
    }

    private func begin(_ approved: [InstalledApp]) {
        guard !isBusy, !approved.isEmpty,
              Set(approved.map(\.id)).count == approved.count,
              approved.allSatisfy({ canUpdate($0) }) else { return }
        isInstalling = true
        stopRequested = false
        pending = []
        batchIDs = Set(approved.map(\.id))
        message = nil
        for app in approved { results[app.id] = nil }
        progress = "Checking selected updates…"
        Task {
            for app in approved {
                if stopRequested { break }
                if let outcome = await executor.inspectForBatch(app) {
                    await showOutcome(outcome, for: app)
                } else {
                    pending.append(app)
                }
            }
            if stopRequested || pending.isEmpty {
                summarize()
                finish(refresh: false)
                return
            }
            let running = pending.filter { operations.running($0) }
            if running.isEmpty {
                runPending(allowingQuit: [])
            } else {
                quitApproval = AppQuitApproval(apps: running)
                progress = nil
            }
        }
    }

    private func runPending(allowingQuit ids: Set<String>) {
        let batch = pending
        Task {
            for (index, app) in batch.enumerated() {
                if stopRequested || storageBlocked { break }
                progress = "Updating \(app.name) (\(index + 1) of \(batch.count))…"
                var started = record
                started.inProgress = app
                guard persist(started) else {
                    results[app.id] = .failed("Couldn’t save update progress. Try again after checking local storage.")
                    onAttempted?(app)
                    break
                }
                let outcome = await executor.execute(app, mayQuit: ids.contains(app.id))
                await showOutcome(outcome, for: app)
                var finished = record
                finished.apps = apps
                finished.inProgress = nil
                // If this write fails, the last committed marker still owns the
                // attempted update. A fresh scan must reconcile it before more work.
                guard persist(finished) else { break }
            }
            summarize()
            finish(refresh: !stopRequested && !storageBlocked)
        }
    }

    private func showOutcome(_ outcome: UpdateOutcome, for app: InstalledApp) async {
        results[app.id] = outcome
        onAttempted?(app)
        if case let .target(version, build) = await operations.inspect(app),
           let i = apps.firstIndex(where: { $0.id == app.id }) {
            var rows = apps
            rows[i] = app.showsCurrent(version: version, build: build)
            publish(rows, authoritative: true)
        }
    }

    private func summarize() {
        let outcomes = batchIDs.compactMap { results[$0] }
        let updated = outcomes.count { $0 == .updated }
        let current = outcomes.count { $0 == .current }
        let skipped = outcomes.count { if case .skipped = $0 { return true }; return false }
        let failed = outcomes.count { if case .failed = $0 { return true }; return false }
        let status = ["\(updated) updated", "\(current) already current", "\(skipped) skipped", "\(failed) failed"]
        message = (stopRequested ? "Stopped. " : "") + status.joined(separator: " · ")
    }

    private func finish(refresh: Bool) {
        pending = []
        batchIDs = []
        quitApproval = nil
        isInstalling = false
        progress = nil
        if bindPendingStorage() { return }
        if refresh || (inventoryRefreshPending && !storageBlocked) { checkNow() }
        else { checkIfDue() }
    }

    @discardableResult private func persist(_ next: AppUpdateRecord) -> Bool {
        do {
            guard let saveRecord else { return false }
            try saveRecord(next)
            record = next
            return true
        } catch {
            storageBlocked = true
            lastFailure = now()
            warning = "Couldn’t save App Updates data. Check local storage and try again."
            return false
        }
    }
}
