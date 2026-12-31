import AppKit
import HomebrewUpdate
import Observation
import RuleApplication

@Observable @MainActor
final class Updates {
    private static let repository = "Hollowvyn/Upkima"
    static let endpoint = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    static let releasePage = URL(string: "https://github.com/\(repository)/releases/latest")!
    private static let installedVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    static let version = installedVersion ?? "Development build"
    var status = ""
    var isChecking = false
    enum Offer: Equatable {
        case homebrew(String)
        case manual
    }
    var offer: Offer?
    var newer: Bool { offer != nil }
    private nonisolated static let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/UpkimaUpdater")
    @ObservationIgnored private var request: Task<Void, Never>?

    func stop() {
        request?.cancel()
        request = nil
        offer = nil
        isChecking = false
        status = ""
    }

    static func result(for tag: String, installed: String?) throws -> (newer: Bool, status: String) {
        let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard latest.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil else {
            throw URLError(.cannotParseResponse)
        }
        // A bare SwiftPM executable has no app bundle version to compare.
        guard let installed else { return (false, "Latest Upkima release: \(latest).") }
        if latest.compare(installed, options: .numeric) == .orderedDescending {
            return (true, "Upkima \(latest) is available.")
        }
        return (false, "Upkima \(installed) is up to date.")
    }

    func check() {
        guard !AppBuild.isDebug, !isChecking else { return }
        status = ""
        offer = nil
        isChecking = true
        request = Task {
            struct Release: Decodable { let tag_name: String }
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            do {
                var query = URLRequest(url: Self.endpoint, timeoutInterval: 15)
                query.setValue("Upkima", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await session.data(for: query)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let tag = try JSONDecoder().decode(Release.self, from: data).tag_name
                let result = try Self.result(for: tag, installed: Self.installedVersion)
                var available: Offer?
                if result.newer {
                    let release = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                    available = await Self.managedCopy() == nil ? .manual : .homebrew(release)
                }
                guard !Task.isCancelled else { return }
                status = result.status
                offer = available
            } catch {
                guard !Task.isCancelled else { return }
                status = "Couldn’t check releases. Check your connection and try again."
            }
            isChecking = false
        }
    }

    private nonisolated static func managedCopy() async -> HomebrewInstall? {
        let bundle = Bundle.main
        guard !AppBuild.isDebug, let install = HomebrewInstall.detect(app: bundle.bundleURL),
              install.version == bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
              FileManager.default.isExecutableFile(atPath: helper.path) else { return nil }
        return install
    }

    static func prepare(_ release: String) async throws {
        guard let install = await managedCopy() else { throw HomebrewInstall.Problem.changed }
        try await install.prepare(for: release)
    }

    static func startHelper(_ release: String) throws {
        guard !AppBuild.isDebug else { throw HomebrewInstall.Problem.changed }
        let process = Process()
        process.executableURL = helper
        process.arguments = [String(getpid()), release]
        try process.run()
    }
}

extension AppSession {
    func updateAndRestart() {
        guard !testing else { return }
        Task { await requestUpdate(prepare: Updates.prepare, quit: { NSApp.terminate(nil) }) }
    }

    func requestUpdate(prepare: (String) async throws -> Void, quit: () -> Void) async {
        guard canQuit, !busy, sheet == nil, let store, let runtime, pendingUpdate == nil,
              case let .homebrew(release) = updates.offer else { return }
        work = "Preparing the update with Homebrew…"
        do {
            guard try applicationProtection.allowsReplacement(at: Bundle.main.bundleURL.path) else {
                throw StorageError("This Upkima installation is in a protected folder. Review protected folders in Settings before updating.")
            }
            try runtime.prepareForQuit()
            try await prepare(release)
            guard failure == nil, self.runtime === runtime, self.store === store else {
                throw StorageError("Couldn’t verify local data. Upkima stayed open.")
            }
            guard try applicationProtection.allowsReplacement(at: Bundle.main.bundleURL.path) else {
                throw StorageError("This Upkima installation is in a protected folder. Upkima stayed open.")
            }
            // Keep arrivals queued until the normal quit checkpoint has saved them.
            work = nil
            pendingUpdate = release
            quit()
        } catch {
            runtime.resumeAfterCancelledQuit()
            tell(error.localizedDescription, error: true)
            completed()
        }
    }
}
