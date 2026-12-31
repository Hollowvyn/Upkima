import Darwin
import Foundation
import Security

/// Foundation's directory enumerators can use /private/var/... while
/// resolvingSymlinksInPath returns /var/... for the same file. Accept only
/// the known macOS spelling equivalence and confirm both names identify the
/// same object. Other redirected paths are not part of the approved scan.
func canonicalMetadataURL(_ url: URL) -> URL? {
    guard url.isFileURL else { return nil }
    let resolved = url.resolvingSymlinksInPath()
    if url.path == resolved.path { return resolved }
    let aliases = ["/var", "/tmp", "/etc"]
    guard aliases.contains(where: { resolved.path == $0 || resolved.path.hasPrefix($0 + "/") }),
          url.path == "/private" + resolved.path,
          let original = ApplicationFileIdentity.read(at: url),
          ApplicationFileIdentity.read(at: resolved) == original else { return nil }
    return resolved
}

/// A bounded, uncached read of bundle or receipt metadata. Never open a leaf
/// symlink, directory or special file, or deliberately traverse a redirected path.
func readSmallMetadata(_ url: URL) -> Data? {
    guard let url = canonicalMetadataURL(url),
          let components = ApplicationDataIdentity.physicalComponents(of: url) else { return nil }
    // The approved macOS /var spelling is normalized to its root-owned
    // physical directory. No arbitrary ancestor or leaf symlink may redirect
    // a metadata read between the path check and open.
    let descriptor = open("/" + components.joined(separator: "/"), O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? handle.close() }
    var metadata = stat()
    let limit = 4 * 1024 * 1024
    guard fstat(descriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
          metadata.st_size >= 0, metadata.st_size <= limit else { return nil }
    guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
    return data
}

/// Read a single app's Info.plist without Foundation Bundle's stale cache.
package struct ApplicationBundleMetadata: Sendable {
    package let url: URL
    package let identity: ApplicationFileIdentity
    package let bundleID: String
    package let name: String
    package let version: String
    package let build: String
    package let fromStore: Bool
    package let hasUpdater: Bool
    package let executableURL: URL?
    package var hasExecutable: Bool { executableURL != nil }
    package let metadataComplete: Bool
    let claimedHelperIDs: Set<String>

    package init?(at url: URL) {
        guard let url = canonicalMetadataURL(url), url.pathExtension.lowercased() == "app" else { return nil }
        var before = stat()
        guard lstat(url.path, &before) == 0, before.st_mode & S_IFMT == S_IFDIR else { return nil }
        let identity = ApplicationFileIdentity(metadata: before)
        let info = url.appendingPathComponent("Contents/Info.plist")
        let values = readSmallMetadata(info).flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
        }
        let bundleID = values?["CFBundleIdentifier"] as? String ?? ""
        let name = (values?["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (values?["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? url.deletingPathExtension().lastPathComponent
        let files = FileManager.default
        let executableName = values?["CFBundleExecutable"] as? String ?? ""
        let executable = url.appendingPathComponent("Contents/MacOS/\(executableName)")
        let executableURL: URL? = Self.safeComponent(executableName) &&
            executable.resolvingSymlinksInPath().path.hasPrefix(url.path + "/") &&
            files.isExecutableFile(atPath: executable.path) &&
            (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true ? executable : nil
        let receipt = url.appendingPathComponent("Contents/_MASReceipt/receipt")
        let sparkle = url.appendingPathComponent("Contents/Frameworks/Sparkle.framework")
        let fromStore = files.fileExists(atPath: receipt.path)
        let hasUpdater = values?["SUFeedURL"] is String || files.fileExists(atPath: sparkle.path)
        let helpers = (values?["SMPrivilegedExecutables"] as? [String: Any])?.keys ?? [:].keys
        // An app may disappear or be replaced during an update. The new copy must
        // not inherit the metadata we just read from the old one.
        guard ApplicationFileIdentity.read(at: url) == identity else { return nil }
        self.url = url
        self.identity = identity
        self.bundleID = bundleID
        self.name = name
        version = values?["CFBundleShortVersionString"] as? String ?? ""
        build = values?["CFBundleVersion"] as? String ?? ""
        self.fromStore = fromStore
        self.hasUpdater = hasUpdater
        self.executableURL = executableURL
        metadataComplete = values != nil && Self.safeComponent(bundleID)
        claimedHelperIDs = Set(helpers.filter(Self.safeComponent))
    }

    static func safeComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.utf8.contains(0)
    }

    /// Exact bundle/group identifiers are possible support locations, never a
    /// reason on their own to remove data. Discovery does not read these paths.
    func knownSupport(in home: URL, appGroups: Set<String>) -> Set<URL> {
        let library = home.appendingPathComponent("Library")
        func path(_ category: String, _ name: String) -> URL {
            library.appendingPathComponent(category).appendingPathComponent(name)
        }
        var result = Set<URL>()
        if Self.safeComponent(bundleID) {
            for category in ["Application Support", "Caches", "Logs", "Containers", "HTTPStorages", "WebKit"] {
                result.insert(path(category, bundleID))
            }
            result.insert(path("Preferences", bundleID + ".plist"))
            result.insert(path("Saved Application State", bundleID + ".savedState"))
            result.insert(path("LaunchAgents", bundleID + ".plist"))
        }
        for group in appGroups where Self.safeComponent(group) {
            result.insert(path("Group Containers", group))
        }
        return result
    }

    /// Inspect only conventional bundle helper locations, with no general
    /// application crawl. Running processes inside the bundle are also evidence.
    func helperBundleIDs() throws -> Set<String> {
        let locations = ["Contents", "Contents/Helpers", "Contents/Library/LoginItems",
                         "Contents/Library/LaunchServices", "Contents/PlugIns", "Contents/XPCServices"]
        let files = FileManager.default
        var result = claimedHelperIDs
        for location in locations {
            try Task.checkCancellation()
            let directory = url.appendingPathComponent(location)
            guard directory.resolvingSymlinksInPath().path == directory.path,
                  let children = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                                              options: .skipsHiddenFiles) else { continue }
            for child in children where ["app", "xpc", "appex"].contains(child.pathExtension.lowercased()) {
                try Task.checkCancellation()
                guard let child = canonicalMetadataURL(child),
                      child.deletingLastPathComponent().path == directory.path else { continue }
                let info = child.appendingPathComponent("Contents/Info.plist")
                guard let data = readSmallMetadata(info),
                      let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let identifier = values["CFBundleIdentifier"] as? String,
                      Self.safeComponent(identifier) else { continue }
                result.insert(identifier)
            }
        }
        return result
    }
}

struct ApplicationSigningEvidence {
    let team: String?
    let identifier: String?
    let appGroups: Set<String>

    init(at url: URL) {
        var code: SecStaticCode?
        var result: CFDictionary?
        // Read reported signing metadata only. This is not a trust decision or
        // proof that a vendor's shared data belongs exclusively to this app.
        if SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &code) == errSecSuccess,
           let code,
           SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &result) == errSecSuccess,
           let values = result as? [String: Any] {
            team = values[kSecCodeInfoTeamIdentifier as String] as? String
            identifier = values[kSecCodeInfoIdentifier as String] as? String
            let entitlements = values[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
            let groups = entitlements?["com.apple.security.application-groups"] as? [String] ?? []
            appGroups = Set(groups.filter(ApplicationBundleMetadata.safeComponent))
        } else {
            team = nil
            identifier = nil
            appGroups = []
        }
    }
}
