import Foundation
import Observation

@MainActor @Observable
package final class AppUpdatesViewModel {
    package private(set) var apps: [InstalledApp] = []
    package var selected: Set<String> = []
    package var showingAll = false
    package var search = ""
    package private(set) var cadence = ScanCadence.daily
    package private(set) var lastChecked: Date?
    package private(set) var isScanning = false
    package private(set) var isInstalling = false
    package private(set) var progress: String?
    package private(set) var message: String?
    package private(set) var warning: String?
    package private(set) var runningPrompt: [InstalledApp] = []
    package private(set) var results: [String: UpdateOutcome] = [:]
    package private(set) var canRequestNotifications: Bool
    package var isBusy: Bool { isScanning || isInstalling }
    package var updateCount: Int { apps.count { $0.available != nil } }

    @ObservationIgnored private let operations: AppUpdateOperations
    @ObservationIgnored private let executor: UpdateExecutor
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var record = AppUpdateRecord()
    @ObservationIgnored private var saveRecord: ((AppUpdateRecord) throws -> Void)?
    @ObservationIgnored private var lastFailure: Date?
    private var isStale = false
    @ObservationIgnored private let scheduler = UpdateScheduler()
    @ObservationIgnored private var pending: [InstalledApp] = []
    @ObservationIgnored private var batchIDs: Set<String> = []
    @ObservationIgnored private var stopRequested = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var announcing = false

    package init(operations: AppUpdateOperations, notificationOption: Bool = true,
                 now: @escaping @MainActor () -> Date = { Date() }) {
        self.operations = operations
        self.executor = UpdateExecutor(operations: operations)
        self.canRequestNotifications = notificationOption
        self.now = now
    }

    package func start(record: AppUpdateRecord, save: @escaping (AppUpdateRecord) throws -> Void,
                       automatic: Bool = true) {
        guard !started else { return }
        started = true
        self.record = record
        saveRecord = save
        cadence = record.cadence
        lastChecked = record.lastChecked
        lastFailure = record.lastFailure
        apps = record.apps
        selected = Set(apps.filter { canUpdate($0) }.map(\.id))
        isStale = record.scanWarning != nil
        warning = record.scanWarning
        if let interrupted = record.inProgress {
            isStale = true
            warning = "An update for \(interrupted.name) was interrupted. Check the installed version before retrying."
        }
        if automatic { checkIfDue() }
    }

    package func setCadence(_ value: ScanCadence) {
        cadence = value
        record.cadence = value
        persist()
        checkIfDue()
    }

    package func showStorageError() {
        warning = "Couldn’t read saved App Updates data. Check local storage and try again."
    }

    package func checkIfDue() {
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

    package func checkNow() {
        guard !isBusy else { return }
        isScanning = true
        scheduler.cancel()
        Task {
            do {
                receive(try await operations.scan())
                if !isStale { await announceNewReleases() }
            } catch {
                setScanWarning("Couldn’t check for updates. Showing the last results.")
                persist()
            }
            isScanning = false
            checkIfDue()
        }
    }

    package func canUpdate(_ app: InstalledApp) -> Bool {
        guard saveRecord != nil, !isStale, app.available != nil, case .homebrew = app.route else { return false }
        return true
    }

    package func isRunning(_ app: InstalledApp) -> Bool { operations.running(app) }

    package func updateSelected() {
        begin(apps.filter { selected.contains($0.id) && canUpdate($0) })
    }

    package func quitAndUpdate(_ app: InstalledApp) {
        guard apps.contains(app), canUpdate(app) else { return }
        begin([app])
    }

    package func confirmQuit(_ ids: Set<String>) {
        guard !runningPrompt.isEmpty else { return }
        let allow = ids.intersection(runningPrompt.map(\.id))
        runningPrompt = []
        runPending(allowingQuit: allow)
    }

    package func cancelPrompt() {
        guard !runningPrompt.isEmpty else { return }
        message = "Update canceled."
        finish(refresh: false)
    }

    package func stopAfterCurrent() {
        if runningPrompt.isEmpty {
            stopRequested = true
        } else {
            cancelPrompt()
        }
    }

    package func open(_ app: InstalledApp) { operations.open(app) }

    package func enableNotifications() {
        Task {
            if await operations.requestNotifications() {
                canRequestNotifications = false
                if !isStale { await announceNewReleases() }
            } else {
                message = "Allow Folder Rules notifications in System Settings. The sidebar shows available updates."
            }
        }
    }

    private func receive(_ scan: ScanResult) {
        let previous = Dictionary(apps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        setScanWarning(scan.warning)
        let fresh = Dictionary(scan.apps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = fresh.values.map { app in
            if isStale, let old = previous[app.id], old.available != nil, old.matchesInstallation(app) {
                return old
            }
            return app
        }
        apps = rows.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        if !isStale {
            lastChecked = now()
            record.lastChecked = lastChecked
            record.apps = apps
            if let interrupted = record.inProgress {
                message = "Reviewed \(interrupted.name) after an interrupted update. Any remaining update requires approval."
                record.inProgress = nil
            }
        }
        persist()
        let ids = Set(apps.map(\.id))
        results = results.filter { ids.contains($0.key) }
        for app in apps where previous[app.id]?.release != app.release && app.release != nil {
            results[app.id] = nil
            selected.insert(app.id)
        }
        // Keep a selection across an offline check. The button consults canUpdate.
        selected.formIntersection(apps.compactMap { app in
            if case .homebrew = app.route { return app.id }
            return nil
        })
    }

    private func setScanWarning(_ issue: String?) {
        isStale = issue != nil
        warning = issue
        lastFailure = isStale ? now() : nil
        record.scanWarning = issue
        record.lastFailure = lastFailure
    }

    private func announceNewReleases() async {
        guard !announcing else { return }
        announcing = true
        defer { announcing = false }
        let seen = Set(record.announced)
        let new = apps.compactMap { app -> (UpdateRelease, String)? in
            guard let release = app.release, !seen.contains(release) else { return nil }
            return (release, app.name)
        }
        guard !new.isEmpty, await operations.notify(new.map(\.1)) else { return }
        record.announced = Array((record.announced + new.map(\.0)).suffix(4_096))
        canRequestNotifications = false
        persist()
    }

    private func begin(_ approved: [InstalledApp]) {
        guard !isBusy, !approved.isEmpty else { return }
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
            runningPrompt = pending.filter { operations.running($0) }
            if runningPrompt.isEmpty { runPending(allowingQuit: []) }
            else { progress = nil }
        }
    }

    private func runPending(allowingQuit ids: Set<String>) {
        let batch = pending
        Task {
            for (index, app) in batch.enumerated() {
                if stopRequested { break }
                progress = "Updating \(app.name) (\(index + 1) of \(batch.count))…"
                record.inProgress = app
                guard persist() else {
                    record.inProgress = nil
                    results[app.id] = .failed("Couldn’t save update progress. Try again after checking local storage.")
                    break
                }
                let outcome = await executor.execute(app, mayQuit: ids.contains(app.id))
                await showOutcome(outcome, for: app)
                record.inProgress = nil
                persist()
            }
            summarize()
            finish(refresh: !stopRequested)
        }
    }

    private func showOutcome(_ outcome: UpdateOutcome, for app: InstalledApp) async {
        results[app.id] = outcome
        selected.remove(app.id)
        if case let .target(version, build) = await operations.inspect(app),
           let i = apps.firstIndex(where: { $0.id == app.id }) {
            apps[i] = app.showsCurrent(version: version, build: build)
            record.apps = apps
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
        runningPrompt = []
        isInstalling = false
        progress = nil
        if refresh { checkNow() }
        else { checkIfDue() }
    }

    @discardableResult private func persist() -> Bool {
        do {
            guard let saveRecord else { return false }
            try saveRecord(record)
            return true
        } catch {
            warning = "Couldn’t save App Updates data. Check local storage and try again."
            return false
        }
    }
}
