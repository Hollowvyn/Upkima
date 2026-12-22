import AppUpdates
import Foundation

struct AppBundle {
    let url: URL
    let id: String
    let version: String
    let build: String
    let fromStore: Bool
    let hasUpdater: Bool
    let hasExecutable: Bool

    // Bundle(url:) can return cached information from before an upgrade.
    init(_ url: URL) {
        self.url = url
        let info = url.appendingPathComponent("Contents/Info.plist")
        let files = FileManager.default
        var values: [String: Any] = [:]
        if let attrs = try? files.attributesOfItem(atPath: info.path),
           attrs[.type] as? FileAttributeType == .typeRegular,
           let size = attrs[.size] as? Int, size < 4 * 1024 * 1024,
           let data = try? Data(contentsOf: info),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            values = plist
        }
        id = values["CFBundleIdentifier"] as? String ?? ""
        version = values["CFBundleShortVersionString"] as? String ?? ""
        build = values["CFBundleVersion"] as? String ?? ""
        fromStore = files.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path)
        hasUpdater = values["SUFeedURL"] is String ||
            files.fileExists(atPath: url.appendingPathComponent("Contents/Frameworks/Sparkle.framework").path)
        let name = values["CFBundleExecutable"] as? String ?? ""
        let executable = url.appendingPathComponent("Contents/MacOS/\(name)")
        hasExecutable = !name.isEmpty && !name.contains("/") && files.isExecutableFile(atPath: executable.path)
            && (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    func row(_ route: UpdateRoute, _ note: String = "", available: String? = nil, major: Bool = false) -> InstalledApp {
        InstalledApp(
            url: url, bundleID: id, name: url.deletingPathExtension().lastPathComponent,
            version: version.isEmpty ? "Unknown" : version, build: build,
            available: available, route: route, note: note, isMajor: major
        )
    }
}

struct AppInventory {
    private(set) var bundles: [AppBundle] = []
    private(set) var incomplete = false

    init(roots: [URL]) throws {
        let files = FileManager.default
        var seen: Set<String> = []
        var readFailed = false
        for root in roots where files.fileExists(atPath: root.path) {
            guard let entries = files.enumerator(
                at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in readFailed = true; return true }
            ) else {
                readFailed = true
                continue
            }
            for case let url as URL in entries {
                try Task.checkCancellation()
                guard url.pathExtension.lowercased() == "app" else { continue }
                entries.skipDescendants()
                guard let properties = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      properties.isDirectory == true, properties.isSymbolicLink == false else { continue }
                let resolved = url.resolvingSymlinksInPath()
                if seen.insert(resolved.path).inserted { bundles.append(AppBundle(resolved)) }
            }
        }
        incomplete = readFailed
    }
}

struct CaskLink {
    let brew: URL
    let token: String
    let installed: String
    let path: String
    let hasReceipt: Bool

    // Only the symlink from the installed version directory can identify the
    // copy Homebrew would replace. A matching filename alone grants nothing.
    static func find(in prefixes: [URL]) throws -> [String: [CaskLink]] {
        let files = FileManager.default
        func children(_ parent: URL) -> [URL] {
            (try? files.contentsOfDirectory(
                at: parent, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles
            )) ?? []
        }
        func directory(_ url: URL) -> Bool {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return values?.isDirectory == true && values?.isSymbolicLink == false
        }
        var result: [String: [CaskLink]] = [:]
        for prefix in prefixes {
            for room in children(prefix.appendingPathComponent("Caskroom")) where directory(room) {
                try Task.checkCancellation()
                let file = room.appendingPathComponent(".metadata/INSTALL_RECEIPT.json")
                let source = (try? Data(contentsOf: file)).flatMap {
                    (try? JSONSerialization.jsonObject(with: $0) as? [String: Any])?["source"] as? [String: Any]
                }
                for version in children(room) where directory(version) {
                    for link in children(version) where link.pathExtension.lowercased() == "app" {
                        let receipt = source?["tap"] as? String == "homebrew/cask"
                            && source?["version"] as? String == version.lastPathComponent
                        result[link.lastPathComponent, default: []].append(CaskLink(
                            brew: prefix.appendingPathComponent("bin/brew"), token: room.lastPathComponent,
                            installed: version.lastPathComponent, path: link.resolvingSymlinksInPath().path,
                            hasReceipt: receipt
                        ))
                    }
                }
            }
        }
        return result
    }
}
