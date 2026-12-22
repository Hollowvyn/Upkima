import AppKit
import AppUpdates
import Foundation
import Observation

@MainActor @Observable
package final class AppUpdatesViewModel {
    package enum Action {
        case searchChanged(String)
        case tabChanged(Bool)
        case select(InstalledApp, Bool)
        case install([InstalledApp])
        case confirmQuit(UUID, Set<String>)
        case cancelPrompt(UUID)
        case checkNow
        case setCadence(ScanCadence)
        case stopAfterCurrent
        case open(InstalledApp)
        case enableNotifications
    }

    private let runtime: UpdateRuntime
    private var chosen: [String: InstalledApp] = [:]
    @ObservationIgnored private var offered: [String: InstalledApp] = [:]
    package private(set) var showingAll = false
    package private(set) var search = ""

    let icon: @MainActor (String) -> NSImage?

    package init(runtime: UpdateRuntime, icon: @escaping @MainActor (String) -> NSImage? = { _ in nil }) {
        self.icon = icon
        self.runtime = runtime
        runtime.observeOffers(change: { [weak self] in self?.refreshOffers($0) },
                              attempted: { [weak self] in self?.clearAttempted($0) })
    }

    package var apps: [InstalledApp] { runtime.apps }
    package var selected: Set<String> { Set(chosen.keys) }
    package var cadence: ScanCadence { runtime.cadence }
    package var lastChecked: Date? { runtime.lastChecked }
    package var isScanning: Bool { runtime.isScanning }
    package var isInstalling: Bool { runtime.isInstalling }
    package var progress: String? { runtime.progress }
    package var message: String? { runtime.message }
    package var warning: String? { runtime.warning }
    package var quitApproval: AppQuitApproval? { runtime.quitApproval }
    package var runningPrompt: [InstalledApp] { quitApproval?.apps ?? [] }
    package var results: [String: UpdateOutcome] { runtime.results }
    package var canRequestNotifications: Bool { runtime.canRequestNotifications }
    package var isBusy: Bool { runtime.isBusy }
    package var updateCount: Int { runtime.updateCount }

    var selectedOffers: [InstalledApp] {
        apps.filter { chosen[$0.id] == $0 && canUpdate($0) }
    }

    package func send(_ action: Action) {
        switch action {
        case .searchChanged(let query): search = query
        case .tabChanged(let showingAll): self.showingAll = showingAll
        case .select(let app, let selected):
            guard !isBusy, canUpdate(app) else { return }
            chosen[app.id] = selected ? app : nil
        case .install(let apps): runtime.send(.install(apps))
        case .confirmQuit(let prompt, let allowed): runtime.send(.confirmQuit(prompt, allowed))
        case .cancelPrompt(let prompt): runtime.send(.cancelPrompt(prompt))
        case .checkNow: runtime.send(.checkNow)
        case .setCadence(let cadence): runtime.send(.setCadence(cadence))
        case .stopAfterCurrent: runtime.send(.stopAfterCurrent)
        case .open(let app): runtime.send(.open(app))
        case .enableNotifications: runtime.send(.enableNotifications)
        }
    }

    package func checkNow() { send(.checkNow) }
    package func updateSelected() { send(.install(selectedOffers)) }

    package func cancelPrompt() {
        if let quitApproval { send(.cancelPrompt(quitApproval.id)) }
    }

    func canUpdate(_ app: InstalledApp) -> Bool { runtime.canUpdate(app) }
    package func isRunning(_ app: InstalledApp) -> Bool { runtime.isRunning(app) }
    func isSelected(_ app: InstalledApp) -> Bool { chosen[app.id] == app }

    private func refreshOffers(_ apps: [InstalledApp]) {
        var current: [String: InstalledApp] = [:]
        var selection: [String: InstalledApp] = [:]
        for app in apps {
            guard app.available != nil else { continue }
            current[app.id] = app
            guard case .homebrew = app.route else { continue }
            // New apps can start selected. An offer replacing an earlier
            // one at the same path requires a fresh selection.
            if offered[app.id] == nil || chosen[app.id] == app {
                selection[app.id] = app
            }
        }
        offered = current
        chosen = selection
    }

    private func clearAttempted(_ app: InstalledApp) {
        if chosen[app.id] == app { chosen.removeValue(forKey: app.id) }
    }
}
