import Foundation

/// The host provides the OS actions. The worker never inherits permission from a saved record.
package struct AppUpdateOperations: Sendable {
    let scan: @Sendable () async throws -> ScanResult
    let inspect: @Sendable (InstalledApp) async -> InstallationState
    let preflight: @Sendable (InstalledApp) async throws -> Void
    let upgrade: @Sendable (InstalledApp) async throws -> Void
    let running: @MainActor @Sendable (InstalledApp) -> Bool
    let quit: @MainActor @Sendable (InstalledApp) async -> Bool
    let reopen: @MainActor @Sendable (InstalledApp) async -> Bool
    let open: @MainActor @Sendable (InstalledApp) -> Void
    let notify: @MainActor @Sendable ([String]) async -> Bool
    let requestNotifications: @MainActor @Sendable () async -> Bool
    let reserveMutation: @Sendable (InstalledApp) async -> UUID?
    let releaseMutation: @Sendable (UUID) async -> Void

    package init(
        scan: @escaping @Sendable () async throws -> ScanResult,
        inspect: @escaping @Sendable (InstalledApp) async -> InstallationState,
        preflight: @escaping @Sendable (InstalledApp) async throws -> Void,
        upgrade: @escaping @Sendable (InstalledApp) async throws -> Void,
        running: @escaping @MainActor @Sendable (InstalledApp) -> Bool,
        quit: @escaping @MainActor @Sendable (InstalledApp) async -> Bool,
        reopen: @escaping @MainActor @Sendable (InstalledApp) async -> Bool,
        open: @escaping @MainActor @Sendable (InstalledApp) -> Void,
        notify: @escaping @MainActor @Sendable ([String]) async -> Bool,
        requestNotifications: @escaping @MainActor @Sendable () async -> Bool,
        reserveMutation: @escaping @Sendable (InstalledApp) async -> UUID? = { _ in UUID() },
        releaseMutation: @escaping @Sendable (UUID) async -> Void = { _ in }
    ) {
        self.scan = scan
        self.inspect = inspect
        self.preflight = preflight
        self.upgrade = upgrade
        self.running = running
        self.quit = quit
        self.reopen = reopen
        self.open = open
        self.notify = notify
        self.requestNotifications = requestNotifications
        self.reserveMutation = reserveMutation
        self.releaseMutation = releaseMutation
    }
}

package enum InstallationState: Equatable, Sendable {
    case original
    case target(version: String, build: String)
    case changed
}

struct UpdateExecutor: Sendable {
    let operations: AppUpdateOperations

    func inspectForBatch(_ app: InstalledApp) async -> UpdateOutcome? {
        switch await operations.inspect(app) {
        case .target: return .current
        case .changed: return .skipped("The installed copy changed. Check again and review the new offer.")
        case .original: break
        }
        do {
            try await operations.preflight(app)
            return nil
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func execute(_ app: InstalledApp, mayQuit: Bool) async -> UpdateOutcome {
        guard let ticket = await operations.reserveMutation(app) else {
            return .skipped("Another application operation is in progress. Try again when it finishes.")
        }
        let outcome = await executeReserved(app, mayQuit: mayQuit)
        await operations.releaseMutation(ticket)
        return outcome
    }

    private func executeReserved(_ app: InstalledApp, mayQuit: Bool) async -> UpdateOutcome {
        if let outcome = await inspectForBatch(app) { return outcome }

        var closed = false
        if await operations.running(app) {
            guard mayQuit else { return .skipped("Still running. Choose Quit & Update when you’re ready.") }
            closed = await operations.quit(app)
            guard closed else { return .skipped("The app stayed open. Save your work and try again.") }
        }

        // Re-read the bundle after a normal quit. An app may finish its own update on exit.
        let outcome: UpdateOutcome
        switch await operations.inspect(app) {
        case .target: outcome = .current
        case .changed: outcome = .skipped("The installed copy changed. Check again and review the new offer.")
        case .original:
            if await operations.running(app) {
                outcome = .skipped("The app opened again. Close it before retrying.")
            } else {
                do {
                    try await operations.upgrade(app)
                    if case .target = await operations.inspect(app) {
                        outcome = .updated
                    } else {
                        outcome = .failed("Homebrew finished. The selected version could not be verified.")
                    }
                } catch {
                    outcome = .failed(error.localizedDescription)
                }
            }
        }

        if closed {
            guard await operations.inspect(app) != .changed else {
                return .failed("The app could not be verified after the update. Review its location in Finder.")
            }
            if !(await operations.running(app)), !(await operations.reopen(app)) {
                switch outcome {
                case .current, .updated:
                    return .failed("The selected version is installed. Open the app from Finder to finish.")
                case let .failed(reason), let .skipped(reason):
                    return .failed(reason + " Open the app from Finder.")
                }
            }
        }
        return outcome
    }
}
