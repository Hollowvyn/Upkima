import Foundation

package enum ApplicationDataCategory: String, Codable, CaseIterable, Sendable {
    case applicationBundle = "Application"
    case componentBundle = "Widget or plug-in"
    case preferences = "Preferences"
    case applicationSupport = "Application support"
    case cache = "Caches"
    case logs = "Logs"
    case savedState = "Saved state"
    case container = "Containers"
    case sharedContainer = "Shared containers"
    case backgroundComponent = "Background components"
    case websiteData = "Website data"
    case versionSpecific = "Version-specific leftovers"
    case protectedUserData = "Protected user data"
    case unknownOwnership = "Unknown ownership"
}

package enum ApplicationDataEvidence: String, Codable, Hashable, Sendable {
    case exactApplicationCopy = "Exact reviewed application copy"
    case exactComponentCopy = "Exact reviewed component copy"
    case standaloneOwnershipVerified = "Verified standalone component without a managed installation claim"
    case exactBundleIdentifier = "Exact bundle identifier in the expected data location"
    case helperBundleIdentifier = "Exact identifier of an embedded helper"
    case declaredSupportLocation = "Location indicated by application metadata"
    case declaredSharedContainer = "Group container indicated by application metadata"
    case displayName = "Exact application name only"
    case versionSpecificName = "Version-specific application name only"
    case vendorNamespace = "Vendor namespace only"
}

struct ApplicationDataClaim {
    let url: URL
    let category: ApplicationDataCategory
    var evidence: Set<ApplicationDataEvidence>

    var exclusiveEvidence: Bool {
        evidence.contains(.exactBundleIdentifier) || evidence.contains(.helperBundleIdentifier)
    }
}

/// Discover metadata for paths derived from the selected application and an
/// explicitly authorized Library. Do not enumerate arbitrary Library siblings
/// and do not infer ownership from substring matches.
package enum ApplicationDataDiscovery {
    private struct Location {
        let directory: String
        let category: ApplicationDataCategory
        let suffix: String
        let acceptsName: Bool
    }

    private static let locations: [Location] = [
        .init(directory: "Application Support", category: .applicationSupport, suffix: "", acceptsName: true),
        .init(directory: "Preferences", category: .preferences, suffix: ".plist", acceptsName: false),
        .init(directory: "Caches", category: .cache, suffix: "", acceptsName: true),
        .init(directory: "Logs", category: .logs, suffix: "", acceptsName: true),
        .init(directory: "Saved Application State", category: .savedState, suffix: ".savedState", acceptsName: false),
        .init(directory: "Containers", category: .container, suffix: "", acceptsName: false),
        .init(directory: "Group Containers", category: .sharedContainer, suffix: "", acceptsName: false),
        .init(directory: "LaunchAgents", category: .backgroundComponent, suffix: ".plist", acceptsName: false),
        .init(directory: "HTTPStorages", category: .websiteData, suffix: "", acceptsName: false),
        .init(directory: "WebKit", category: .websiteData, suffix: "", acceptsName: false)
    ]

    static func claims(for app: InstalledApplication, library: URL) -> [ApplicationDataClaim] {
        guard library.isFileURL, library.lastPathComponent.lowercased() == "library" else { return [] }
        let root = library.standardizedFileURL
        var result: [String: ApplicationDataClaim] = [:]
        func add(_ url: URL, category: ApplicationDataCategory, evidence: ApplicationDataEvidence) {
            let path = url.path
            if var existing = result[path] {
                existing.evidence.insert(evidence)
                result[path] = existing
            } else {
                result[path] = ApplicationDataClaim(url: url, category: category, evidence: [evidence])
            }
        }
        func add(_ name: String, location: Location, evidence: ApplicationDataEvidence,
                 category: ApplicationDataCategory? = nil) {
            guard safeComponent(name) else { return }
            let url = root.appendingPathComponent(location.directory, isDirectory: true)
                .appendingPathComponent(name + location.suffix)
            add(url, category: category ?? location.category, evidence: evidence)
        }

        let ids = app.helperBundleIDs.filter(validIdentifier)
        let ownID = validIdentifier(app.bundleID) ? app.bundleID : nil
        let names = Set([app.name, app.url.deletingPathExtension().lastPathComponent, familyName(app.name)])
        let major = app.version.split(separator: ".").first.map(String.init)
        for location in locations where location.category != .sharedContainer {
            if let ownID { add(ownID, location: location, evidence: .exactBundleIdentifier) }
            for id in ids where id != ownID { add(id, location: location, evidence: .helperBundleIdentifier) }
            guard location.acceptsName else { continue }
            for name in names where safeComponent(name) {
                add(name, location: location, evidence: .displayName)
            }
            if let major, !major.isEmpty, major.allSatisfy(\.isNumber) {
                let base = familyName(app.name)
                add("\(base) \(major)", location: location, evidence: .versionSpecificName,
                    category: .versionSpecific)
                add("\(base)-\(major)", location: location, evidence: .versionSpecificName,
                    category: .versionSpecific)
            }
            if location.category == .applicationSupport, let vendor = vendorName(app.bundleID) {
                add(vendor, location: location, evidence: .vendorNamespace, category: .unknownOwnership)
            }
        }
        if let groupLocation = locations.first(where: { $0.category == .sharedContainer }) {
            for group in app.appGroups where safeComponent(group) {
                add(group, location: groupLocation, evidence: .declaredSharedContainer)
            }
        }
        // Additional metadata claims are only accepted within a recognized
        // direct category root; a claim cannot authorize a new directory.
        for url in app.knownSupportLocations where url.isFileURL {
            let parent = url.deletingLastPathComponent().standardizedFileURL
            guard safeComponent(url.lastPathComponent),
                  let location = locations.first(where: {
                      parent.path == root.appendingPathComponent($0.directory, isDirectory: true).path
                  }) else { continue }
            let evidence: ApplicationDataEvidence = location.category == .sharedContainer
                ? .declaredSharedContainer : .declaredSupportLocation
            add(url.standardizedFileURL, category: location.category, evidence: evidence)
        }
        return result.values.sorted { $0.url.path < $1.url.path }
    }

    static func validIdentifier(_ value: String) -> Bool {
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        return components.count >= 2 && safeComponent(value) && components.allSatisfy {
            !$0.isEmpty && $0.utf8.allSatisfy { byte in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45 || byte == 95
            }
        }
    }

    static func safeComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.hasPrefix(".") &&
            !value.contains("/") && !value.utf8.contains(0) && value.utf8.count <= 240
    }

    // Name and namespace similarities may protect a candidate but can never
    // prove exclusive ownership or identify the application being removed.
    static func familyName(_ name: String) -> String {
        var parts = name.split(whereSeparator: { $0 == " " || $0 == "-" }).map(String.init)
        while parts.count > 1, let last = parts.last,
              last.allSatisfy(\.isNumber) || ["stable", "beta", "canary", "preview", "nightly", "dev"].contains(last.lowercased()) {
            parts.removeLast()
        }
        return parts.joined(separator: " ")
    }

    static func vendorName(_ bundleID: String) -> String? {
        guard validIdentifier(bundleID) else { return nil }
        let parts = bundleID.split(separator: ".")
        guard parts.count > 2 else { return nil }
        return String(parts[1])
    }

    static func vendorNamespace(_ bundleID: String) -> String? {
        guard vendorName(bundleID) != nil else { return nil }
        return bundleID.split(separator: ".").prefix(2).joined(separator: ".").lowercased()
    }
}
