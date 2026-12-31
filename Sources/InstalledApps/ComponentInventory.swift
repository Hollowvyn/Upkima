import CryptoKit
import Darwin
import FileSafety
import Foundation

struct ComponentBundleFacts {
    let bundleID, name, version, build: String
    let format: InstalledComponentFormat
    let complete: Bool
    let fingerprint: String?
    let receiptPaths: [URL]

    init(url: URL, format initial: InstalledComponentFormat) {
        let standard = url.appendingPathComponent("Contents/Info.plist")
        let choices = initial == .legacyWidget ? [url.appendingPathComponent("Info.plist"), standard] : [standard]
        var info: [String: Any]?
        var infoURL: URL?
        var infoData: Data?
        for file in choices {
            guard let before = ApplicationDataIdentity.read(at: file), !before.isDirectory,
                  let data = readSmallMetadata(file),
                  let value = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  ApplicationDataIdentity.read(at: file) == before else { continue }
            info = value
            infoURL = file
            infoData = data
            break
        }
        let identifier = info?["CFBundleIdentifier"] as? String ?? ""
        bundleID = identifier
        name = (info?["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (info?["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? url.deletingPathExtension().lastPathComponent
        version = info?["CFBundleShortVersionString"] as? String ?? ""
        build = info?["CFBundleVersion"] as? String ?? ""

        let extensionInfo = info?["NSExtension"] as? [String: Any]
        let extensionPoint = extensionInfo?["NSExtensionPointIdentifier"] as? String
        let extensionAttributes = info?["EXAppExtensionAttributes"] as? [String: Any]
        let extensionKitPoint = extensionAttributes?["EXExtensionPointIdentifier"] as? String
        let widgetPoints: Set<String> = ["com.apple.widgetkit-extension", "com.apple.widget-extension",
                                        "com.apple.notificationcenter.widget"]
        if initial == .appExtension, [extensionPoint, extensionKitPoint].compactMap({ $0 }).contains(where: widgetPoints.contains) {
            format = .widgetExtension
        } else {
            format = initial
        }

        var paths = [url]
        if let infoURL { paths.append(infoURL) }
        let executable = (info?["CFBundleExecutable"] as? String).flatMap { name -> URL? in
            guard ApplicationBundleMetadata.safeComponent(name) else { return nil }
            return Self.regularChild("Contents/MacOS/" + name, in: url)
        }
        if let executable { paths.append(executable) }

        // A renamed arbitrary directory is not a supported component merely
        // because its path has a familiar suffix. Inspect metadata and the
        // required resource/executable paths without reading their contents.
        let supportedMetadata: Bool
        switch format {
        case .legacyWidget:
            let html = (info?["MainHTML"] as? String).flatMap { Self.regularChild($0, in: url) }
            if let html { paths.append(html) }
            supportedMetadata = html.map { ["html", "htm"].contains($0.pathExtension.lowercased()) } == true
        case .preferencePane:
            supportedMetadata = executable.map { FileManager.default.isExecutableFile(atPath: $0.path) } == true &&
                (info?["NSPrincipalClass"] as? String).map { !$0.isEmpty } == true
        default:
            supportedMetadata = true
        }
        let stamp = infoData.flatMap { Self.fingerprint(info: $0, paths: paths) }
        fingerprint = stamp
        complete = info != nil && ApplicationDataDiscovery.validIdentifier(identifier) && supportedMetadata && stamp != nil
        receiptPaths = paths
    }

    private static func fingerprint(info: Data, paths: [URL]) -> String? {
        // Bind the review to critical metadata and resource identities. Do
        // not read executable, HTML or other component contents.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var digest = SHA256()
        digest.update(data: info)
        // The outer bundle and its parent are independently pinned in the
        // review/receipt. Their stamps change after a verified Trash rename;
        // child metadata identity remains valid across that rename.
        for path in paths.dropFirst() {
            guard let identity = ApplicationDataIdentity.read(at: path),
                  let encoded = try? encoder.encode(identity) else { return nil }
            digest.update(data: encoded)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func regularChild(_ relative: String, in url: URL) -> URL? {
        let components = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !relative.hasPrefix("/"), !components.isEmpty,
              components.allSatisfy({ ApplicationBundleMetadata.safeComponent(String($0)) }),
              let child = canonicalMetadataURL(url.appendingPathComponent(relative)),
              child.path.hasPrefix(url.path + "/"),
              let identity = ApplicationDataIdentity.read(at: child), !identity.isDirectory else { return nil }
        return child
    }
}

struct ComponentInspection {
    let component: InstalledComponent
    let receiptPaths: [URL]
}

struct ComponentInventoryScanner: Sendable {
    let apps: InstalledAppsSnapshot
    let home: URL
    let allowed: [InstalledComponentDirectory]

    /// Direct entries in explicit component directories, plus direct known
    /// extension directories of already-discovered host applications only.
    func scan(approvedRoots: [URL]) throws -> InstalledComponentsSnapshot {
        var results: [InstalledComponent] = []
        var seen = Set<String>()
        var unreadable = Set(apps.unreadableRoots)

        for host in apps.applications {
            try Task.checkCancellation()
            // A running app outside approved roots was discovered to protect
            // its data. That process fact does not approve its plug-in tree.
            guard host.location != .runningOutsideRoots else { continue }
            guard host.metadataComplete, host.identity != nil,
                  ApplicationFileIdentity.read(at: host.url) == host.identity else {
                unreadable.insert(host.url)
                continue
            }
            for relative in ["Contents/PlugIns", "Contents/Extensions", "Contents/XPCServices", "Contents/Library/LoginItems"] {
                let directory = host.url.appendingPathComponent(relative)
                switch ApplicationDataIdentity.probe(directory) {
                case .missing: continue
                case .unsafe: unreadable.insert(directory); continue
                case .found(let rootIdentity):
                    guard rootIdentity.isDirectory else { unreadable.insert(directory); continue }
                    let descriptor = InstalledComponentDirectory(url: directory, title: host.name, location: .embedded,
                                                                 formats: InstalledComponentFormat.allCases)
                    if let entries = try list(descriptor, identity: rootIdentity, host: host) {
                        for entry in entries where seen.insert(entry.id).inserted { results.append(entry) }
                    } else {
                        unreadable.insert(directory)
                    }
                }
            }
        }

        var approvedPaths = Set<String>()
        for selected in approvedRoots {
            try Task.checkCancellation()
            guard let directory = ComponentDirectories.matching(selected, in: allowed),
                  approvedPaths.insert(directory.id).inserted else {
                if ComponentDirectories.matching(selected, in: allowed) == nil { unreadable.insert(selected) }
                continue
            }
            guard let identity = directoryIdentity(directory),
                  let entries = try list(directory, identity: identity, host: nil) else {
                unreadable.insert(directory.url)
                continue
            }
            for entry in entries where seen.insert(entry.id).inserted { results.append(entry) }
        }
        try Task.checkCancellation()
        let sorted = results.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
        return InstalledComponentsSnapshot(components: sorted, incomplete: apps.incomplete || !apps.componentClaimsComplete || !unreadable.isEmpty,
                                           unreadableRoots: unreadable.sorted { $0.path < $1.path }, discoveredAt: apps.discoveredAt)
    }

    func directoryIdentity(_ directory: InstalledComponentDirectory) -> ApplicationDataIdentity? {
        Self.directoryIdentity(directory, home: home)
    }

    static func directoryIdentity(_ directory: InstalledComponentDirectory, home: URL) -> ApplicationDataIdentity? {
        guard let canonical = canonicalMetadataURL(directory.url), canonical.path == directory.url.path,
              let stamp = ApplicationDataIdentity.read(at: canonical), stamp.isDirectory else { return nil }
        if directory.location == .userStandalone {
            let library = home.appendingPathComponent("Library")
            guard directory.url.path.hasPrefix(library.path + "/"),
                  let owner = ApplicationDataIdentity.read(at: library), owner.isDirectory, owner.owner == geteuid(),
                  stamp.owner == geteuid() else { return nil }
        }
        return stamp
    }

    private func list(
        _ directory: InstalledComponentDirectory, identity: ApplicationDataIdentity, host: InstalledApplication?
    ) throws -> [InstalledComponent]? {
        guard let current = ApplicationDataIdentity.read(at: directory.url), identity.matchesDirectoryLocation(current),
              let components = ApplicationDataIdentity.physicalComponents(of: directory.url) else { return nil }
        let fd = open("/" + components.joined(separator: "/"), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, ApplicationFileIdentity(metadata: metadata) == identity.file,
              metadata.st_mode == identity.mode, metadata.st_uid == identity.owner, metadata.st_gid == identity.group,
              let stream = fdopendir(fd) else {
            close(fd)
            return nil
        }
        defer { closedir(stream) }
        var results: [InstalledComponent] = []
        let extensions = Set(directory.formats.map(\.fileExtension))
        var visited = 0
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { return nil }
                break
            }
            visited += 1
            guard visited <= 10_000 else { return nil }
            let length = Int(entry.pointee.d_namlen)
            guard let name = withUnsafeBytes(of: &entry.pointee.d_name, { String(bytes: $0.prefix(length), encoding: .utf8) }),
                  ApplicationBundleMetadata.safeComponent(name),
                  extensions.contains(URL(fileURLWithPath: name).pathExtension.lowercased()) else { continue }
            // Enumerate the authorized descriptor, not an absolute path that
            // a simultaneous directory replacement could redirect elsewhere.
            var childMetadata = stat()
            guard fstatat(fd, name, &childMetadata, AT_SYMLINK_NOFOLLOW) == 0,
                  let current = ApplicationDataIdentity.read(at: directory.url),
                  identity.matchesDirectoryLocation(current) else { return nil }
            let child = directory.url.appendingPathComponent(name, isDirectory: childMetadata.st_mode & S_IFMT == S_IFDIR)
            guard let inspected = inspect(child, directory: directory, rootIdentity: identity, host: host) else { return nil }
            if childMetadata.st_mode & S_IFMT == S_IFDIR,
               inspected.component.identity?.file != ApplicationFileIdentity(metadata: childMetadata) { return nil }
            results.append(inspected.component)
        }
        guard let after = ApplicationDataIdentity.read(at: directory.url),
              identity.matchesDirectoryLocation(after),
              host.map({ ApplicationFileIdentity.read(at: $0.url) == $0.identity }) ?? true else { return nil }
        return results
    }

    func inspect(
        _ entry: URL, directory: InstalledComponentDirectory, rootIdentity: ApplicationDataIdentity,
        host: InstalledApplication? = nil
    ) -> ComponentInspection? {
        guard let format = InstalledComponentFormat.atExtension(entry.pathExtension),
              directory.formats.contains(format) else { return nil }
        let url = canonicalMetadataURL(entry)
        let identity = url.flatMap { ApplicationDataIdentity.read(at: $0) }
        let exact = url?.deletingLastPathComponent().path == directory.url.path && identity?.isDirectory == true
        let metadata = exact ? url.map { ComponentBundleFacts(url: $0, format: format) } : nil
        let componentURL = url ?? entry
        let claimed = hasManagedClaim(componentURL)
        let resolvedFormat = metadata?.format ?? format
        let complete = metadata?.complete == true
        let reason: String?
        if let host {
            reason = "This component is embedded in \(host.name). Review the containing app to manage it."
        } else if directory.location == .system || directory.location == .shared {
            reason = "System and shared components require their supported installer or administrative removal."
        } else if !exact || identity == nil {
            reason = "This entry is redirected, inaccessible or not a standalone component bundle."
        } else if !resolvedFormat.supportsStandaloneRemoval {
            reason = "This component may be loaded by another application or service. Use its supported removal method."
        } else if !complete {
            reason = "The component's expected bundle metadata and resources could not be verified."
        } else if claimed {
            reason = "Homebrew has an installation claim for this component. Review its managed removal method."
        } else if apps.incomplete || !apps.componentClaimsComplete {
            reason = "Application or Homebrew ownership evidence is incomplete. Scan again before removal."
        } else if identity?.owner != geteuid() ||
                    !FileManager.default.isWritableFile(atPath: componentURL.path) ||
                    !FileManager.default.isWritableFile(atPath: directory.url.path) ||
                    ApplicationPathProtection.repositoryReason(in: directory.url.path) != nil {
            reason = "This component is not in a verified user-controlled location."
        } else if !InstalledComponent.relatedProcessIDs(format: resolvedFormat, urls: [componentURL],
                     bundleID: metadata?.bundleID ?? "", running: apps.runningApplications).isEmpty {
            reason = "A known host or related component process is running. Close it safely and scan again."
        } else {
            reason = nil
        }
        // Recheck exact component and root metadata after reading the bundle.
        guard let after = ApplicationDataIdentity.read(at: directory.url),
              rootIdentity.matchesDirectoryLocation(after) else { return nil }
        let unchanged = exact && url.flatMap { ApplicationDataIdentity.read(at: $0) } == identity
        let component = InstalledComponent(
            url: componentURL, identity: unchanged ? identity : nil, bundleID: metadata?.bundleID ?? "",
            name: metadata?.name ?? componentURL.deletingPathExtension().lastPathComponent,
            version: metadata?.version ?? "", build: metadata?.build ?? "", format: resolvedFormat,
            location: directory.location, host: host, root: directory.url, rootIdentity: rootIdentity,
            metadataComplete: unchanged && complete, metadataFingerprint: unchanged ? metadata?.fingerprint : nil,
            managedClaim: claimed,
            protectionReason: unchanged ? reason : "The component changed or could not be verified."
        )
        return ComponentInspection(component: component, receiptPaths: metadata?.receiptPaths ?? [])
    }

    func hasManagedClaim(_ url: URL) -> Bool {
        apps.componentClaims.contains { name, claims in
            !claims.isEmpty && (name.caseInsensitiveCompare(url.lastPathComponent) == .orderedSame ||
                claims.contains { $0.path == url.path })
        }
    }
}
