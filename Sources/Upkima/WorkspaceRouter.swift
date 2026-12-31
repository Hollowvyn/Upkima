import Foundation
import FolderFeatures
import Observation
import RuleCore

/// This session survives releasing the hosting view. It never owns files,
/// database objects or the authorization to start an operation.
@MainActor @Observable
final class WorkspaceRouter {
    enum Destination { case folder, appUpdates, appCleaner, settings }
    enum Location: Equatable {
        case welcome, folder(UUID, Page), appUpdates, appCleaner
    }
    enum Route: Equatable {
        case workspace(Location)
        case settings(returnTo: Location)
    }

    private(set) var route: Route = .workspace(.welcome)
    private var lastFolder: Location = .welcome
    var palette = false
    var pendingAppUpdates = false
    private(set) var version: UInt64 = 0

    var destination: Destination {
        switch route {
        case .settings: .settings
        case .workspace(.appUpdates): .appUpdates
        case .workspace(.appCleaner): .appCleaner
        default: .folder
        }
    }
    var selection: UUID? {
        if case .folder(let id, _) = lastFolder { return id }
        return nil
    }
    var page: Page {
        if case .folder(_, let page) = lastFolder { return page }
        return .rules
    }

    func select(_ id: UUID?, page: Page = .rules) {
        lastFolder = id.map { .folder($0, page) } ?? .welcome
        navigate(to: .workspace(lastFolder))
    }

    func settings() {
        if case .workspace(let location) = route { navigate(to: .settings(returnTo: location)) }
    }

    func done(available: [WatchedFolder]) {
        guard case .settings(let origin) = route else { return }
        if let selected = selection, !available.contains(where: { $0.id == selected }) {
            lastFolder = available.first.map { .folder($0.id, .rules) } ?? .welcome
        }
        switch origin {
        case .appUpdates, .appCleaner: navigate(to: .workspace(origin))
        case .welcome, .folder: navigate(to: .workspace(lastFolder))
        }
    }

    func updates() { navigate(to: .workspace(.appUpdates)) }
    func cleaner() { navigate(to: .workspace(.appCleaner)) }

    private func navigate(to next: Route) {
        palette = false
        version &+= 1
        route = next
    }
}
