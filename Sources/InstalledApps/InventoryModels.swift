import Darwin
import Foundation

/// Device, inode and birth time distinguish a particular on-disk copy from
/// another bundle with the same name, identifier and version.
package struct ApplicationFileIdentity: Codable, Equatable, Hashable, Sendable {
    package let device: Int32
    package let inode: UInt64
    package let birthSeconds: Int
    package let birthNanoseconds: Int

    package init(device: Int32, inode: UInt64, birthSeconds: Int, birthNanoseconds: Int) {
        self.device = device
        self.inode = inode
        self.birthSeconds = birthSeconds
        self.birthNanoseconds = birthNanoseconds
    }

    package init(metadata: stat) {
        self.init(device: metadata.st_dev, inode: metadata.st_ino,
                  birthSeconds: metadata.st_birthtimespec.tv_sec, birthNanoseconds: metadata.st_birthtimespec.tv_nsec)
    }

    package var token: String {
        "\(device):\(inode):\(birthSeconds):\(birthNanoseconds)"
    }

    /// Read the object itself. An alias must not inherit its target's identity.
    package static func read(at url: URL) -> Self? {
        guard url.isFileURL else { return nil }
        var metadata = stat()
        var path = url.path
        while path.count > 1 && path.last == "/" { path.removeLast() }
        guard lstat(path, &metadata) == 0 else { return nil }
        let kind = metadata.st_mode & S_IFMT
        guard kind == S_IFREG || kind == S_IFDIR else { return nil }
        return Self(metadata: metadata)
    }
}

package enum InstallationSource: String, Codable, Sendable {
    case homebrew, appStore, vendorUpdater, manual, unknown, conflicting
}

package enum ApplicationLocation: String, Codable, Sendable {
    case applicationRoot, system, additional, approvedDrop, runningOutsideRoots
}

package struct DroppedApplicationApproval: Sendable {
    /// Canonical, unique app paths accepted for an exact-copy inventory scan.
    package let accepted: [URL]
    package let rejected: [URL]
}

package struct RunningApplicationFact: Equatable, Sendable {
    package let processID: Int32
    package let bundleID: String?
    package let url: URL?
    package let executableURL: URL?

    package init(processID: Int32, bundleID: String? = nil, url: URL? = nil, executableURL: URL? = nil) {
        self.processID = processID
        self.bundleID = bundleID
        self.url = url
        self.executableURL = executableURL
    }
}

/// Filesystem and receipt evidence. Local facts contain no catalog offers and
/// don't imply an app is eligible for installation, removal or data cleanup.
package struct InstalledApplication: Identifiable, Equatable, Sendable {
    package var id: String { url.path }
    package let url: URL
    package let bundleID: String
    package let name: String
    package let version: String
    package let build: String
    package let identity: ApplicationFileIdentity?
    package let executableURL: URL?
    package let fromStore: Bool
    package let hasUpdater: Bool
    package var hasExecutable: Bool { executableURL != nil }
    package let signingTeam: String?
    package let signingIdentifier: String?
    package let helperBundleIDs: Set<String>
    package let appGroups: Set<String>
    /// Exact paths suggested by bundle identity or declared group entitlements.
    /// Their existence and exclusive ownership still need independent review.
    package let knownSupportLocations: Set<URL>
    package let homebrewLinks: [CaskLink]
    package let source: InstallationSource
    /// Local ownership and permissions are evidence independent of updater type.
    package let isUserControlledCopy: Bool
    package let running: Bool
    package let discoveredAt: Date
    package let location: ApplicationLocation
    package let metadataComplete: Bool

    package init(
        url: URL, bundleID: String, name: String, version: String = "", build: String = "",
        identity: ApplicationFileIdentity? = nil, executableURL: URL? = nil, fromStore: Bool = false,
        hasUpdater: Bool = false, signingTeam: String? = nil, signingIdentifier: String? = nil,
        helperBundleIDs: Set<String> = [], appGroups: Set<String> = [], knownSupportLocations: Set<URL> = [],
        homebrewLinks: [CaskLink] = [], source: InstallationSource = .unknown, isUserControlledCopy: Bool = false,
        running: Bool = false,
        discoveredAt: Date = Date(), location: ApplicationLocation = .applicationRoot, metadataComplete: Bool = true
    ) {
        self.url = url
        self.bundleID = bundleID
        self.name = name
        self.version = version
        self.build = build
        self.identity = identity
        self.executableURL = executableURL
        self.fromStore = fromStore
        self.hasUpdater = hasUpdater
        self.signingTeam = signingTeam
        self.signingIdentifier = signingIdentifier
        self.helperBundleIDs = helperBundleIDs
        self.appGroups = appGroups
        self.knownSupportLocations = knownSupportLocations
        self.homebrewLinks = homebrewLinks
        self.source = source
        self.isUserControlledCopy = isUserControlledCopy
        self.running = running
        self.discoveredAt = discoveredAt
        self.location = location
        self.metadataComplete = metadataComplete
    }

    /// Re-read the exact copy even when marketing version and bundle ID match.
    /// Running state is deliberately independent: a reviewed app may safely quit.
    package func matchesReviewedCopy(_ other: Self) -> Bool {
        identity != nil && identity == other.identity && url.path == other.url.path &&
            bundleID == other.bundleID && version == other.version && build == other.build &&
            executableURL == other.executableURL && source == other.source && homebrewLinks == other.homebrewLinks &&
            isUserControlledCopy == other.isUserControlledCopy &&
            fromStore == other.fromStore && signingTeam == other.signingTeam && signingIdentifier == other.signingIdentifier &&
            helperBundleIDs == other.helperBundleIDs && appGroups == other.appGroups &&
            knownSupportLocations == other.knownSupportLocations && location == other.location &&
            metadataComplete && other.metadataComplete
    }
}

package struct InstalledAppsSnapshot: Sendable {
    package let applications: [InstalledApplication]
    package let runningApplications: [RunningApplicationFact]
    package let incomplete: Bool
    package let discoveredAt: Date
    package let unreadableRoots: [URL]
    package let caskLinks: [String: [CaskLink]]
    package let componentClaims: [String: [CaskLink]]
    package let componentClaimsComplete: Bool

    package init(
        applications: [InstalledApplication], runningApplications: [RunningApplicationFact] = [],
        incomplete: Bool = false, discoveredAt: Date = Date(), unreadableRoots: [URL] = [],
        caskLinks: [String: [CaskLink]] = [:], componentClaims: [String: [CaskLink]] = [:],
        componentClaimsComplete: Bool = true
    ) {
        self.applications = applications
        self.runningApplications = runningApplications
        self.incomplete = incomplete
        self.discoveredAt = discoveredAt
        self.unreadableRoots = unreadableRoots
        self.caskLinks = caskLinks
        self.componentClaims = componentClaims
        self.componentClaimsComplete = componentClaimsComplete
    }
}
