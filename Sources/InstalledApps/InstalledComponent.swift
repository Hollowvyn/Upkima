import FileSafety
import Foundation

package enum InstalledComponentKind: String, Codable, CaseIterable, Equatable, Sendable {
    case widget, plugIn

    package var title: String { self == .widget ? "Widget" : "Plug-in" }
}

package enum InstalledComponentFormat: String, Codable, CaseIterable, Equatable, Sendable {
    case legacyWidget, widgetExtension, appExtension, preferencePane, screenSaver
    case quickLookGenerator, spotlightImporter, internetPlugin, audioUnit, audioComponent
    case vst, vst3, genericPlugin, xpcService

    package var title: String {
        switch self {
        case .legacyWidget: "Dashboard Widget"
        case .widgetExtension: "Widget Extension"
        case .appExtension: "App Extension"
        case .preferencePane: "Preference Pane"
        case .screenSaver: "Screen Saver"
        case .quickLookGenerator: "Quick Look Generator"
        case .spotlightImporter: "Spotlight Importer"
        case .internetPlugin: "Internet Plug-in"
        case .audioUnit: "Audio Unit"
        case .audioComponent: "Audio Component"
        case .vst: "VST"
        case .vst3: "VST3"
        case .genericPlugin: "Plug-in Bundle"
        case .xpcService: "XPC Service"
        }
    }

    package var kind: InstalledComponentKind {
        self == .legacyWidget || self == .widgetExtension ? .widget : .plugIn
    }

    package var supportsStandaloneRemoval: Bool { self == .legacyWidget || self == .preferencePane }

    var fileExtension: String {
        switch self {
        case .legacyWidget: "wdgt"
        case .widgetExtension, .appExtension: "appex"
        case .preferencePane: "prefpane"
        case .screenSaver: "saver"
        case .quickLookGenerator: "qlgenerator"
        case .spotlightImporter: "mdimporter"
        case .internetPlugin: "plugin"
        case .audioUnit: "component"
        case .audioComponent: "audiocomp"
        case .vst: "vst"
        case .vst3: "vst3"
        case .genericPlugin: "bundle"
        case .xpcService: "xpc"
        }
    }

    static let knownExtensions = Set(Self.allCases.map(\.fileExtension) + ["aaxplugin"])

    static func atExtension(_ value: String) -> Self? {
        let extensionName = value.lowercased()
        // App extensions are classified as widgets only from metadata.
        return Self.allCases.first { $0 != .widgetExtension && $0.fileExtension == extensionName }
    }
}

package enum InstalledComponentLocation: String, Codable, CaseIterable, Equatable, Sendable {
    case embedded, userStandalone, shared, system

    package var title: String {
        switch self {
        case .embedded: "Embedded in an app"
        case .userStandalone: "User component"
        case .shared: "Shared component"
        case .system: "System component"
        }
    }
}

/// An allowed direct discovery directory, not a grant to inspect it.
package struct InstalledComponentDirectory: Identifiable, Equatable, Sendable {
    package var id: String { url.path }
    package let url: URL
    package let title: String
    package let location: InstalledComponentLocation
    package let formats: [InstalledComponentFormat]
}

/// A component is an exact bundle or protected bundle entry, never an
/// InstalledApplication or permission to change its containing application.
package struct InstalledComponent: Identifiable, Equatable, Sendable {
    package var id: String { url.path }
    package let url: URL
    package let identity: ApplicationDataIdentity?
    package let bundleID: String
    package let name: String
    package let version: String
    package let build: String
    package var kind: InstalledComponentKind { format.kind }
    package let format: InstalledComponentFormat
    package let location: InstalledComponentLocation
    package let host: InstalledApplication?
    package let root: URL
    package let rootIdentity: ApplicationDataIdentity?
    package let metadataComplete: Bool
    package let metadataFingerprint: String?
    package let managedClaim: Bool
    /// Targeted package receipt lookup is deferred until an explicit review.
    package let ownershipChecked: Bool
    package let protectionReason: String?

    package var canReviewRemoval: Bool {
        location == .userStandalone && format.supportsStandaloneRemoval && host == nil &&
            metadataComplete && !managedClaim && protectionReason == nil &&
            identity?.isDirectory == true && rootIdentity != nil
    }

    package init(url: URL, identity: ApplicationDataIdentity?, bundleID: String, name: String, version: String, build: String,
                 format: InstalledComponentFormat, location: InstalledComponentLocation, host: InstalledApplication? = nil,
                 root: URL, rootIdentity: ApplicationDataIdentity?, metadataComplete: Bool = true,
                 metadataFingerprint: String? = nil, managedClaim: Bool = false, ownershipChecked: Bool = false, protectionReason: String? = nil) {
        self.url = url
        self.identity = identity
        self.bundleID = bundleID
        self.name = name
        self.version = version
        self.build = build
        self.format = format
        self.location = location
        self.host = host
        self.root = root
        self.rootIdentity = rootIdentity
        self.metadataComplete = metadataComplete
        self.metadataFingerprint = metadataFingerprint
        self.managedClaim = managedClaim
        self.ownershipChecked = ownershipChecked
        self.protectionReason = protectionReason
    }

    package func matchesExactCopy(_ other: Self) -> Bool {
        guard let identity, identity == other.identity, let rootIdentity, let currentRoot = other.rootIdentity,
              rootIdentity.matchesDirectoryLocation(currentRoot) else { return false }
        return url.path == other.url.path && root.path == other.root.path && bundleID == other.bundleID &&
            name == other.name && version == other.version && build == other.build &&
            format == other.format && location == other.location && metadataComplete && other.metadataComplete &&
            metadataFingerprint == other.metadataFingerprint && host?.identity == other.host?.identity
    }

    package func matchesReviewedCopy(_ other: Self) -> Bool {
        matchesExactCopy(other) && managedClaim == other.managedClaim && ownershipChecked == other.ownershipChecked
    }

    func checkingReceipt(_ status: ComponentReceiptStatus) -> Self {
        let receiptReason: String?
        switch status {
        case .unclaimed: receiptReason = nil
        case .claimed: receiptReason = "A macOS package receipt claims this component. Use its supported removal method."
        case .unavailable: receiptReason = "Package ownership could not be checked. Review the installation before removal."
        }
        return Self(url: url, identity: identity, bundleID: bundleID, name: name, version: version, build: build,
                    format: format, location: location, host: host, root: root, rootIdentity: rootIdentity,
                    metadataComplete: metadataComplete, metadataFingerprint: metadataFingerprint,
                    managedClaim: managedClaim || status == .claimed, ownershipChecked: status == .unclaimed,
                    protectionReason: protectionReason ?? receiptReason)
    }

    /// Known host IDs and processes whose executable/bundle is inside this
    /// exact component are additional blocking evidence. Unsupported formats
    /// remain protected regardless of detected processes.
    package func relatedProcessIDs(in snapshot: InstalledAppsSnapshot) -> Set<Int32> {
        var related = Self.relatedProcessIDs(format: format, urls: [url], bundleID: bundleID,
                                            running: snapshot.runningApplications)
        if let host {
            related.formUnion(Self.relatedProcessIDs(format: format, urls: [host.url], bundleID: host.bundleID,
                                                     running: snapshot.runningApplications))
        }
        return related
    }

    package static func relatedProcessIDs(
        format: InstalledComponentFormat, urls: [URL], bundleID: String = "", running: [RunningApplicationFact]
    ) -> Set<Int32> {
        var identifiers = Set([bundleID.lowercased()].filter { !$0.isEmpty })
        if format == .preferencePane {
            identifiers.formUnion(["com.apple.systempreferences", "com.apple.systemsettings"])
        }
        return Set(running.compactMap { fact in
            if fact.bundleID.map({ identifiers.contains($0.lowercased()) }) == true { return fact.processID }
            let paths = [fact.url, fact.executableURL].compactMap { $0 }
            let contained = paths.contains {
                ApplicationPathProtection.userProtectionReason(for: $0.path, userProtectedDirectories: urls.map(\.path)) != nil
            }
            let settingsHost = format == .preferencePane && paths.contains {
                let components = $0.pathComponents.map { $0.lowercased() }
                return components.contains("system settings.app") || components.contains("system preferences.app")
            }
            return contained || settingsHost ? fact.processID : nil
        })
    }
}

package struct InstalledComponentsSnapshot: Sendable {
    package let components: [InstalledComponent]
    package let incomplete: Bool
    package let unreadableRoots: [URL]
    package let discoveredAt: Date

    package init(components: [InstalledComponent], incomplete: Bool = false, unreadableRoots: [URL] = [],
                 discoveredAt: Date = Date()) {
        self.components = components
        self.incomplete = incomplete
        self.unreadableRoots = unreadableRoots
        self.discoveredAt = discoveredAt
    }
}

enum ComponentDirectories {
    static func allowed(home: URL, includeSystem: Bool) -> [InstalledComponentDirectory] {
        let home = canonicalMetadataURL(home) ?? home
        let locations: [(String, String, [InstalledComponentFormat])] = [
            ("Widgets", "Widgets", [.legacyWidget]),
            ("PreferencePanes", "Preference Panes", [.preferencePane]),
            ("Screen Savers", "Screen Savers", [.screenSaver]),
            ("QuickLook", "Quick Look", [.quickLookGenerator]),
            ("Spotlight", "Spotlight", [.spotlightImporter]),
            ("Internet Plug-Ins", "Internet Plug-ins", [.internetPlugin, .genericPlugin]),
            ("Audio/Plug-Ins/Components", "Audio Units", [.audioUnit, .audioComponent]),
            ("Audio/Plug-Ins/VST", "VST", [.vst]),
            ("Audio/Plug-Ins/VST3", "VST3", [.vst3])
        ]
        var libraries: [(URL, InstalledComponentLocation)] = [(home.appendingPathComponent("Library"), .userStandalone)]
        if includeSystem {
            libraries += [(URL(fileURLWithPath: "/Library"), .shared),
                          (URL(fileURLWithPath: "/System/Library"), .system)]
        }
        var directories = libraries.flatMap { library, location in
            locations.map { relative, title, formats in
                InstalledComponentDirectory(url: library.appendingPathComponent(relative), title: title,
                                            location: location, formats: formats)
            }
        }
        if includeSystem {
            directories.append(InstalledComponentDirectory(url: URL(fileURLWithPath: "/System/Library/Components"),
                title: "System Audio Components", location: .system, formats: [.audioUnit, .audioComponent]))
        }
        return directories
    }

    static func matching(_ url: URL, in allowed: [InstalledComponentDirectory]) -> InstalledComponentDirectory? {
        guard url.isFileURL else { return nil }
        // Directory URLs supplied by Finder can use the alternate macOS
        // temporary path spelling, but arbitrary aliases remain unauthorized.
        let path = canonicalMetadataURL(url)?.path ?? url.path
        return allowed.first { $0.url.path == path }
    }
}
