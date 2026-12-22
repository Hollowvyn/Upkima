import Foundation

extension HomebrewInstall {
    public enum Problem: LocalizedError {
        case changed, pinned, unavailable, refresh, upgrade

        public var errorDescription: String? {
            switch self {
            case .changed:
                "Homebrew couldn’t confirm this copy of Folder Rules. Open the copy it installed and try again."
            case .pinned:
                "Homebrew has pinned this version of Folder Rules. It will stay installed until you unpin it."
            case .unavailable:
                "Homebrew doesn’t have this release yet. Try again later."
            case .refresh:
                "Couldn’t refresh Homebrew. Check your connection and try again."
            case .upgrade:
                "Homebrew couldn’t install the update. Try again later."
            }
        }
    }

    /// Refresh while the app is open. Leave the watcher running if the tap isn't ready.
    public func prepare(for release: String) async throws {
        guard current == self else { throw Problem.changed }
        do { _ = try await BrewCommand.refresh.run(brew: brew) }
        catch { throw Problem.refresh }
        try await verifyOffer(release)
    }

    /// The helper calls this only after the original process has exited.
    public func upgrade(to release: String) async throws {
        try await verifyOffer(release)
        do { _ = try await BrewCommand.upgrade.run(brew: brew) }
        catch { throw Problem.upgrade }
        // Homebrew can also return success when it has nothing to do.
        guard current?.version == release else { throw Problem.upgrade }
    }

    public var current: HomebrewInstall? {
        Self.detect(app: app, prefixes: [brew.deletingLastPathComponent().deletingLastPathComponent()])
    }

    private func verifyOffer(_ release: String) async throws {
        let data: Data
        do { data = try await BrewCommand.info.run(brew: brew) }
        catch { throw Problem.refresh }
        guard current == self else { throw Problem.changed }
        try validate(data, release: release)
    }

    func validate(_ data: Data, release: String) throws {
        guard let casks = try? JSONDecoder().decode(Info.self, from: data).casks,
              casks.count == 1, let cask = casks.first,
              cask.full_token == Self.cask, cask.installed == version,
              let target = cask.artifacts.first(where: { $0.app == [app.lastPathComponent] })?.target,
              URL(fileURLWithPath: target).resolvingSymlinksInPath().path == app.resolvingSymlinksInPath().path
        else { throw Problem.changed }
        guard !cask.pinned else { throw Problem.pinned }
        guard cask.outdated, !cask.disabled, cask.version == release,
              release.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil,
              release.compare(version, options: .numeric) == .orderedDescending
        else { throw Problem.unavailable }
    }

    private struct Info: Decodable {
        let casks: [Cask]
        struct Cask: Decodable {
            let full_token: String
            let installed: String
            let version: String
            let pinned, outdated, disabled: Bool
            let artifacts: [Artifact]
        }
        struct Artifact: Decodable {
            let app: [String]?
            let target: String?
        }
    }
}
