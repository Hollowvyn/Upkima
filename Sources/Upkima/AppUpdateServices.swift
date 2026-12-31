import AppKit
import AppUpdates
import FileSafety
import HomebrewUpdate
import InstalledApps
import LocalStore
import RuleApplication
import MacAppUpdates
import UserNotifications

/// Reads the currently committed protection list without capturing an incompletely
/// initialized AppSession or keeping a failed local store alive.
@MainActor
final class ApplicationProtectionSource {
    weak var store: Store?

    func allowsReplacement(at path: String) throws -> Bool {
        guard let store else { throw CocoaError(.fileReadUnknown) }
        let records = try store.read()
        if let management = records.applicationManagement {
            let appRecord = try JSONDecoder().decode(ApplicationManagementRecord.self, from: management)
            guard !appRecord.hasPendingOperation else {
                throw StorageError("Review the interrupted application operation in App Cleaner before updating.")
            }
        }
        let protected = records.configuration.effectiveProtectedDirectoryPaths
        return !ApplicationPathProtection.overlapsUserProtectedDirectory(path, protectedDirectories: protected)
    }
}

/// System adapters and persistence wiring for the App Updates feature.
@MainActor
enum AppUpdateServices {
    private static let notifications = AppUpdateNotifications()
    private static var wakeObserver: NSObjectProtocol?

    static func makeRuntime(testing: Bool, inventory: InstalledAppsService,
                            registry: ApplicationOperationRegistry, protection: ApplicationProtectionSource) -> UpdateRuntime {
        if testing || AppBuild.isDebug {
            let archiveOffer: (@Sendable () async -> InstalledApp?)?
            if testing {
                archiveOffer = {
                    guard let snapshot = await inventory.cachedSnapshot(),
                          let app = snapshot.applications.first(where: { $0.bundleID == "org.fixture.archive" }),
                          let identity = app.identity else { return nil }
                    let offer = CaskOffer(brew: URL(fileURLWithPath: "/Demo/brew"), token: "archive-probe",
                                          installed: app.version, release: "2.0")
                    return InstalledApp(url: app.url, bundleID: app.bundleID, name: app.name, version: app.version, build: app.build,
                                        available: offer.release, route: .homebrew(offer), isMajor: true, copyIdentity: identity.token)
                }
            } else { archiveOffer = nil }
            return UpdateRuntime(operations: AppUpdateDemo(registry: registry, archiveOffer: archiveOffer).operations, notificationOption: false)
        }
        let discovery = AppDiscovery(inventory: inventory)
        return UpdateRuntime(
            operations: AppUpdateOperations(
                scan: { try await discovery.scan() },
                inspect: { inspectInstalledCopy($0) },
                preflight: { app in
                    guard hasReviewedCopy(app) else { throw ServiceError.staleCopy }
                    guard try await protection.allowsReplacement(at: app.id) else { throw ServiceError.protectedLocation }
                    try await target(for: app).preflight()
                },
                upgrade: { app in
                    try await target(for: app).upgrade(validateCopy: {
                        // This runs after Homebrew's network preflight. A copy
                        // installed during that delay must invalidate the review.
                        let snapshot = try await inventory.freshSnapshot()
                        guard !snapshot.incomplete,
                              let copy = snapshot.applications.first(where: { $0.url.path == app.id }),
                              copy.identity?.token == app.copyIdentity, copy.source == .homebrew,
                              snapshot.applications.count(where: {
                                  $0.bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame
                              }) == 1 else { throw ServiceError.staleCopy }
                        let running = await inventory.currentRunningApplications()
                        guard !copy.running, !hasRunningProcess(copy, in: running),
                              !helpersRunning(copy.helperBundleIDs) else { throw ServiceError.activeHelper }
                        guard try await protection.allowsReplacement(at: app.id) else { throw ServiceError.protectedLocation }
                        return hasReviewedCopy(app)
                    })
                },
                running: { !runningCopies(of: $0).isEmpty },
                quit: { await quit($0) },
                reopen: { await reopen($0) },
                open: { open($0) },
                notify: { await notifications.deliver($0) },
                requestNotifications: { await notifications.authorize() },
                reserveMutation: { app in
                    await registry.reserve(kind: .update, url: app.url, bundleID: app.bundleID, copyIdentity: app.copyIdentity)
                },
                releaseMutation: { await registry.release($0) }
            ),
            notificationOption: AppUpdateNotifications.available,
            requiresCopyIdentity: true
        )
    }

    static func start(session: AppSession) {
        guard let store = session.store else { return }
        let runtime = session.appUpdateRuntime
        if session.testing || AppBuild.isDebug {
            runtime.start(load: { AppUpdateRecord() }, save: { _ in }, automatic: false)
            runtime.send(.checkNow)
            return
        }
        runtime.start(load: { [weak store] in
            guard let store else { throw ServiceError.storageUnavailable }
            guard let data = try store.loadAppUpdates() else { return AppUpdateRecord() }
            return try JSONDecoder().decode(AppUpdateRecord.self, from: data)
        }, save: { [weak store] record in
            guard let store else { throw ServiceError.storageUnavailable }
            try store.saveAppUpdates(JSONEncoder().encode(record))
        })
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak runtime] _ in
                Task { @MainActor in runtime?.send(.checkIfDue) }
            }
        }
    }

    static func prepareNotifications() {
        if !AppBuild.isDebug && AppUpdateNotifications.available {
            UNUserNotificationCenter.current().delegate = notifications
        }
    }

    nonisolated private static func hasReviewedCopy(_ app: InstalledApp) -> Bool {
        guard let identity = app.copyIdentity else { return false }
        return ApplicationFileIdentity.read(at: app.url)?.token == identity && inspectInstalledCopy(app) == .original
    }

    nonisolated private static func hasRunningProcess(_ copy: InstalledApplication, in running: [RunningApplicationFact]) -> Bool {
        let path = copy.url.path
        return running.contains { process in
            if let id = process.bundleID, copy.helperBundleIDs.contains(id) { return true }
            return process.url?.path == path || process.url?.path.hasPrefix(path + "/") == true
                || process.executableURL?.path.hasPrefix(path + "/") == true
        }
    }

    nonisolated private static func helpersRunning(_ bundleIDs: Set<String>) -> Bool {
        bundleIDs.contains { id in
            NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { !$0.isTerminated }
        }
    }

    nonisolated private static func target(for app: InstalledApp) throws -> CaskTarget {
        guard case let .homebrew(offer) = app.route else { throw ServiceError.noOffer }
        return CaskTarget(
            brew: offer.brew, token: offer.token, app: app.url,
            installed: offer.installed, release: offer.release, bundleID: app.bundleID, current: app.version
        )
    }

    private static func runningCopies(of app: InstalledApp) -> [NSRunningApplication] {
        let path = app.url.resolvingSymlinksInPath().path
        return NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).filter {
            !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == path
        }
    }

    private static func quit(_ app: InstalledApp) async -> Bool {
        let copies = runningCopies(of: app)
        guard copies.count == 1, let running = copies.first, running.terminate() else { return false }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(12)
        while !running.isTerminated, clock.now < deadline {
            do { try await clock.sleep(for: .milliseconds(150)) }
            catch { return false }
        }
        // The worker separately checks whether the app reopened.
        return running.isTerminated
    }

    private static func reopen(_ app: InstalledApp) async -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        do {
            _ = try await NSWorkspace.shared.openApplication(at: app.url, configuration: configuration)
            return true
        } catch {
            return false
        }
    }

    private static func open(_ app: InstalledApp) {
        let workspace = NSWorkspace.shared
        switch app.route {
        case .appStore:
            if let url = URL(string: "macappstore://showUpdatesPage"), workspace.open(url) { return }
            if let store = workspace.urlForApplication(withBundleIdentifier: "com.apple.AppStore") {
                workspace.open(store)
            }
        case .nativeAccess:
            if let manager = workspace.urlForApplication(withBundleIdentifier: "com.native-instruments.nativeaccess2") {
                workspace.open(manager)
            } else {
                workspace.activateFileViewerSelecting([app.url])
            }
        case .openApp, .review:
            workspace.open(app.url)
        case .unknown, .current:
            workspace.activateFileViewerSelecting([app.url])
        case .homebrew, .selfUpdate:
            break
        }
    }

    private enum ServiceError: LocalizedError {
        case storageUnavailable, noOffer, staleCopy, activeHelper, protectedLocation

        var errorDescription: String? {
            switch self {
            case .storageUnavailable: "Local storage is unavailable."
            case .noOffer: "Homebrew hasn’t confirmed an update for this copy."
            case .staleCopy: "The reviewed application inventory changed or couldn’t be verified. Check for updates again before installing."
            case .activeHelper: "The application or a helper is still running. Quit it before updating."
            case .protectedLocation: "This application is inside a protected folder. Review protected folders in Settings before updating."
            }
        }
    }
}

@MainActor
private final class AppUpdateNotifications: NSObject, UNUserNotificationCenterDelegate {
    static var available: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }
    private nonisolated static let category = "app-updates"

    func authorize() async -> Bool {
        guard Self.available else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) ?? false
    }

    func deliver(_ names: [String]) async -> Bool {
        guard Self.available, !names.isEmpty else { return false }
        let center = UNUserNotificationCenter.current()
        // Read settings on the callback queue and send only the authorization decision to the main actor.
        let authorized = await withCheckedContinuation { continuation in
            center.getNotificationSettings { @Sendable settings in
                let status = settings.authorizationStatus
                continuation.resume(returning: status == .authorized || status == .provisional)
            }
        }
        guard authorized else { return false }
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = Self.category
        content.title = names.count == 1 ? "1 new app update" : "\(names.count) new app updates"
        let listed = names.prefix(3).formatted(.list(type: .and))
        content.body = names.count > 3 ? "\(listed), and \(names.count - 3) more" : listed
        do {
            try await center.add(UNNotificationRequest(identifier: Self.category, content: content, trigger: nil))
            return true
        } catch {
            return false
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.notification.request.content.categoryIdentifier == Self.category,
              response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        await MainActor.run { (NSApp.delegate as? AppDelegate)?.showAppUpdates() }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.content.categoryIdentifier == Self.category ? [.banner, .list] : []
    }
}

/// A self-contained UI fixture. It cannot invoke Homebrew, scan installed apps or touch Launch Services.
@MainActor
private final class AppUpdateDemo {
    private let registry: ApplicationOperationRegistry
    private let archiveOffer: (@Sendable () async -> InstalledApp?)?

    init(registry: ApplicationOperationRegistry, archiveOffer: (@Sendable () async -> InstalledApp?)? = nil) {
        self.registry = registry
        self.archiveOffer = archiveOffer
    }

    private let initial: [InstalledApp] = [
        app("Notion", "7.46.1", "7.48.0", token: "notion"),
        app("Postman", "11.9.0", "12.41.3", token: "postman", major: true),
        app("Discord", "0.0.427", "0.0.428", token: "discord"),
        app("Visual Studio Code", "1.150.0", "1.151.1", token: "visual-studio-code"),
        InstalledApp(url: URL(fileURLWithPath: "/Demo/Docker.app"), bundleID: "demo.docker", name: "Docker Desktop",
                     version: "4.102.0", build: "", available: "4.103.0", route: .review, note: "Needs administrator review."),
        InstalledApp(url: URL(fileURLWithPath: "/Demo/Kontakt 7.app"), bundleID: "demo.kontakt7", name: "Kontakt 7",
                     version: "7.10.9", build: "", route: .nativeAccess)
    ]
    private var updated: Set<String> = []
    private var running: Set<String> = ["Notion", "Discord"]

    private static func app(_ name: String, _ installed: String, _ release: String, token: String, major: Bool = false) -> InstalledApp {
        let offer = CaskOffer(brew: URL(fileURLWithPath: "/Demo/brew"), token: token, installed: installed, release: release)
        return InstalledApp(url: URL(fileURLWithPath: "/Demo/\(name).app"), bundleID: "demo.\(token)", name: name,
                            version: installed, build: "", available: release, route: .homebrew(offer), isMajor: major)
    }

    private func apps() async -> ScanResult {
        let archive = await archiveOffer?()
        return ScanResult(apps: (initial + [archive].compactMap { $0 }).map { app in
            guard updated.contains(app.id), let version = app.available else { return app }
            return InstalledApp(url: app.url, bundleID: app.bundleID, name: app.name, version: version, build: "", route: .current)
        })
    }

    private func inspect(_ app: InstalledApp) -> InstallationState {
        if updated.contains(app.id), let target = app.available { return .target(version: target, build: "") }
        return .original
    }

    var operations: AppUpdateOperations {
        AppUpdateOperations(
            scan: { await self.apps() },
            inspect: { await self.inspect($0) },
            preflight: { _ in },
            upgrade: { await self.markUpdated($0) },
            running: { self.running.contains($0.name) },
            quit: { self.running.remove($0.name) != nil },
            reopen: { self.running.insert($0.name); return true },
            open: { _ in },
            notify: { _ in false },
            requestNotifications: { false },
            reserveMutation: { app in
                await self.registry.reserve(kind: .update, url: app.url, bundleID: app.bundleID, copyIdentity: app.copyIdentity)
            },
            releaseMutation: { await self.registry.release($0) }
        )
    }

    private func markUpdated(_ app: InstalledApp) { updated.insert(app.id) }
}
