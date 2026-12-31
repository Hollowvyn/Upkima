import Foundation

package struct CaskOffer: Codable, Equatable, Sendable {
    package let brew: URL
    package let token: String
    package let installed: String
    package let release: String

    package init(brew: URL, token: String, installed: String, release: String) {
        self.brew = brew
        self.token = token
        self.installed = installed
        self.release = release
    }
}

package enum UpdateRoute: Codable, Equatable, Sendable {
    case homebrew(CaskOffer)
    case review
    case appStore
    case nativeAccess
    case openApp
    case current
    case unknown
    case selfUpdate
}

package struct InstalledApp: Identifiable, Codable, Equatable, Sendable {
    package var id: String { url.path }
    package let url: URL
    package let bundleID: String
    package let name: String
    package let version: String
    package let build: String
    package let available: String?
    package let route: UpdateRoute
    package let note: String
    package let isMajor: Bool
    /// Missing in records written before exact filesystem identity was captured.
    package let copyIdentity: String?

    package init(url: URL, bundleID: String, name: String, version: String, build: String,
                 available: String? = nil, route: UpdateRoute, note: String = "", isMajor: Bool = false,
                 copyIdentity: String? = nil) {
        self.url = url
        self.bundleID = bundleID
        self.name = name
        self.version = version
        self.build = build
        self.available = available
        self.route = route
        self.note = note
        self.isMajor = isMajor
        self.copyIdentity = copyIdentity
    }

    var release: UpdateRelease? {
        guard let available else { return nil }
        if case let .homebrew(offer) = route {
            return UpdateRelease(path: id, bundleID: bundleID, target: offer.release)
        }
        return UpdateRelease(path: id, bundleID: bundleID, target: available)
    }

    func matchesInstallation(_ other: Self) -> Bool {
        id == other.id && bundleID == other.bundleID && version == other.version && build == other.build
            && copyIdentity == other.copyIdentity
    }

    func showsCurrent(version: String, build: String = "") -> Self {
        Self(url: url, bundleID: bundleID, name: name, version: version, build: build, route: .current,
             copyIdentity: version == self.version && build == self.build ? copyIdentity : nil)
    }
}

struct UpdateRelease: Codable, Hashable, Sendable {
    let path: String
    let bundleID: String
    let target: String
}

package struct ScanResult: Sendable {
    package let apps: [InstalledApp]
    package let warning: String?

    package init(apps: [InstalledApp], warning: String? = nil) {
        self.apps = apps
        self.warning = warning
    }
}

package enum ScanCadence: String, Codable, CaseIterable, Sendable {
    case daily = "Daily"
    case weekly = "Weekly"
    case manual = "Manual"

    var interval: TimeInterval? {
        switch self {
        case .daily: 86_400
        case .weekly: 604_800
        case .manual: nil
        }
    }
}

package enum UpdateOutcome: Equatable, Sendable {
    case updated
    case current
    case skipped(String)
    case failed(String)
}

package struct AppQuitApproval: Sendable {
    package let id: UUID
    package let apps: [InstalledApp]

    package init(id: UUID = UUID(), apps: [InstalledApp]) {
        self.id = id
        self.apps = apps
    }
}

package struct AppUpdateRecord: Codable, Sendable {
    var cadence: ScanCadence = .daily
    var lastChecked: Date?
    var lastFailure: Date?
    var scanWarning: String?
    var apps: [InstalledApp] = []
    var announced: [UpdateRelease] = []
    var inProgress: InstalledApp?

    package init() {}
}
