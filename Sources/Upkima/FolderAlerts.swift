import AppKit
import Observation
import RuleCore
import UserNotifications

struct FolderAlert: Equatable, Sendable {
    static let category = "folder-rules"
    let folder: UUID
    var completed = 0
    var failed = 0
    var watch: WatchProblem?

    enum WatchProblem: String, Sendable {
        case disconnected = "Waiting for the original drive."
        case stalled = "A folder check has stalled."
        case unavailable = "A folder watch needs attention."
    }

    var body: String {
        var parts: [String] = []
        if let watch { parts.append(watch.rawValue) }
        if completed + failed > 0 { parts.append("\(completed) completed · \(failed) failed") }
        return parts.joined(separator: " ")
    }

    var identifier: String { "\(Self.category).\(folder.uuidString).\(watch == nil ? "activity" : "watch")" }

    static func route(_ identifier: String) -> (UUID, Bool)? {
        let parts = identifier.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == category, let id = UUID(uuidString: String(parts[1])),
              parts[2] == "activity" || parts[2] == "watch" else { return nil }
        return (id, parts[2] == "activity")
    }
}

@MainActor @Observable
final class FolderAlerts {
    struct Service {
        let request: @MainActor () async -> Bool
        let deliver: @MainActor (FolderAlert) async -> Bool
        let save: @MainActor (Bool) -> Void
    }

    private(set) var enabled: Bool
    private(set) var requesting = false
    private(set) var denied = false
    private(set) var latest: FolderAlert?
    @ObservationIgnored private let service: Service
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private var pending: [UUID: FolderAlert] = [:]
    @ObservationIgnored private var problems: [UUID: FolderAlert.WatchProblem] = [:]
    @ObservationIgnored private var batch: Task<Void, Never>?
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()

    init(enabled: Bool, service: Service, delay: Duration = .seconds(4)) {
        self.enabled = enabled
        self.service = service
        self.delay = delay
    }

    func setEnabled(_ value: Bool) async {
        guard !requesting, enabled != value else { return }
        if value {
            requesting = true
            enabled = await service.request()
            requesting = false
            denied = !enabled
        } else {
            enabled = false
            generation = UUID()
            monitor?.cancel()
            batch?.cancel()
            batch = nil
            pending.removeAll()
            problems.removeAll()
            latest = nil
        }
        service.save(enabled)
    }

    func record(_ entries: [Activity], in id: UUID) {
        guard enabled else { return }
        let failed = entries.filter { $0.error != nil }.count
        record(id, completed: entries.count - failed, failed: failed)
    }

    func record(_ id: UUID, completed: Int, failed: Int) {
        guard enabled, completed + failed > 0 else { return }
        pending[id, default: FolderAlert(folder: id)].completed += completed
        pending[id]?.failed += failed
        schedule()
    }

    func observe(_ id: UUID, problem: FolderAlert.WatchProblem?) {
        guard enabled, problems[id] != problem else { return }
        problems[id] = problem
        if let problem {
            pending[id, default: FolderAlert(folder: id)].watch = problem
            schedule()
        } else { pending[id]?.watch = nil }
    }

    func waitForScheduledDelivery() async { await batch?.value }

    private func schedule() {
        guard batch == nil else { return }
        let token = generation
        batch = Task { [weak self, delay] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, generation == token else { return }
            batch = nil
            let messages = pending.values
            pending.removeAll()
            for message in messages where !message.body.isEmpty {
                guard enabled, generation == token else { return }
                let sent = await service.deliver(message)
                guard generation == token else { return }
                if sent { latest = message }
                else {
                    await setEnabled(false)
                    denied = true
                    return
                }
            }
        }
    }

    func monitor(_ session: AppSession) {
        monitor?.cancel()
        guard enabled else { return }
        monitor = Task { [weak self, weak session] in
            while !Task.isCancelled {
                if let self, let session { self.refresh(session) }
                else { return }
                do { try await Task.sleep(for: .seconds(30), tolerance: .seconds(5)) } catch { return }
            }
        }
    }

    func refresh(_ session: AppSession) {
        guard enabled else { return }
        var current = Set<UUID>()
        for folder in session.config.folders {
            let id = folder.id
            current.insert(id)
            let sample = session.runtime?.health(id)
            if sample?.disconnected == true { observe(id, problem: .disconnected) }
            else if sample?.stopped == true { observe(id, problem: .unavailable) }
            else if sample?.isStalled(at: Date()) == true { observe(id, problem: .stalled) }
            else { observe(id, problem: nil) }
        }
        for id in problems.keys where !current.contains(id) { observe(id, problem: nil) }
    }

    static func make(testing: Bool) -> FolderAlerts {
        if testing {
            return FolderAlerts(enabled: false, service: Service(request: { true }, deliver: { _ in true }, save: { _ in }))
        }
        let key = "folderRuleAlertsEnabled"
        return FolderAlerts(enabled: UserDefaults.standard.bool(forKey: key), service: Service(request: {
            guard Bundle.main.bundleURL.pathExtension == "app" else { return false }
            return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) == true
        }, deliver: { message in
            guard Bundle.main.bundleURL.pathExtension == "app" else { return false }
            let center = UNUserNotificationCenter.current()
            let allowed = await withCheckedContinuation { continuation in
                center.getNotificationSettings { @Sendable settings in
                    continuation.resume(returning: [.authorized, .provisional].contains(settings.authorizationStatus))
                }
            }
            guard allowed, !Task.isCancelled else { return false }
            let content = UNMutableNotificationContent()
            content.title = "Folder rules"
            content.body = message.body
            content.categoryIdentifier = FolderAlert.category
            do {
                try await center.add(UNNotificationRequest(identifier: message.identifier, content: content, trigger: nil))
                return true
            } catch { return false }
        }, save: { UserDefaults.standard.set($0, forKey: key) }))
    }
}
