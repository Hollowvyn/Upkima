import Darwin
import Foundation

/// Folder rules never infer permission to move application data from a filename
/// or age match. App management may review individual, exclusively owned items
/// in application data locations under its separate authorization policy.
package enum ApplicationPathProtection {
    package enum Kind: Equatable, Sendable {
        case applicationBundle
        case applicationComponent
        case applicationData
        case sharedApplicationData
        case credentials
        case systemManaged
        case repository
        case deviceBackup
        case applicationBackup

        var reason: String {
            switch self {
            case .applicationBundle: "Protected application bundle. Use application management to review it."
            case .applicationComponent: "Protected application component. Folder rules leave widgets, plug-ins and preference panes in place."
            case .applicationData: "Protected application data. Folder rules leave settings and support files in place."
            case .sharedApplicationData: "Protected shared application data. Other apps may rely on these files."
            case .credentials: "Protected credentials or Keychain data."
            case .systemManaged: "Protected system-managed location."
            case .repository: "Protected source repository. Folder rules leave repository files in place."
            case .deviceBackup: "Protected device or Time Machine backup."
            case .applicationBackup: "Protected backup location."
            }
        }
    }

    private static let applicationDirectories: Set<String> = [
        "application support", "preferences", "caches", "logs", "saved application state",
        "containers", "launchagents", "launchdaemons", "httpstorages", "webkit",
        "application scripts", "preferences archives"
    ]
    private static let componentDirectories: Set<String> = [
        "widgets", "preferencepanes", "screen savers", "quicklook", "spotlight",
        "internet plug-ins", "contextual menu items", "colorpickers", "input methods",
        "extensions", "systemextensions", "frameworks", "components", "plug-ins", "plugins",
        "services", "automator", "scriptingadditions"
    ]
    private static let componentSuffixes: Set<String> = [
        "wdgt", "prefpane", "saver", "qlgenerator", "mdimporter", "plugin", "bundle",
        "component", "audiocomp", "vst", "vst3", "aaxplugin", "appex", "xpc", "framework",
        "kext", "systemextension", "dext", "driver", "service", "webplugin", "safariextension"
    ]
    private static let audioComponentDirectories: Set<String> = ["plug-ins", "midi drivers", "presets"]
    private static let credentialDirectories: Set<String> = ["keychains", ".ssh", ".gnupg"]
    private static let repositoryMarkers = [".git", ".hg", ".svn"]

    // Known system roots, excluding private temporary directories and user
    // storage under /private/var. The Data volume alias is normalized below.
    private static let systemRoots: [[String]] = [
        ["system"], ["library"], ["bin"], ["sbin"], ["usr"], ["dev"],
        ["etc"], ["private", "etc"], ["var", "db"], ["private", "var", "db"],
        ["var", "root"], ["private", "var", "root"], ["var", "vm"], ["private", "var", "vm"],
        ["var", "log"], ["private", "var", "log"], ["var", "run"], ["private", "var", "run"],
        ["var", "audit"], ["private", "var", "audit"], ["var", "spool"], ["private", "var", "spool"],
        ["opt", "homebrew"]
    ]

    /// Lexical and component-boundary checks only. Relative child names can be
    /// checked without repeatedly normalizing their already-validated parent.
    package static func kind(of path: String) -> Kind? {
        if !path.contains("/") {
            let component = path.precomposedStringWithCanonicalMapping.lowercased()
            return componentKind(component) ?? (component == "library" ? .applicationData : nil)
        }
        let components = pathComponents(path)
        if path.hasPrefix("/"), components.isEmpty || systemRoots.contains(where: { components.starts(with: $0) }) {
            return .systemManaged
        }
        let componentKinds = components.compactMap(componentKind)
        if componentKinds.contains(.credentials) { return .credentials }
        if componentKinds.contains(.repository) { return .repository }
        if componentKinds.contains(.deviceBackup) || containsPair("mobilesync", "backup", in: components) {
            return .deviceBackup
        }
        if containsPair("library", "backups", in: components) { return .applicationBackup }
        if containsPair("library", "group containers", in: components) { return .sharedApplicationData }
        // The outermost package boundary determines which object owns an
        // embedded component or helper. An app inside a preference pane, or
        // an independent extension inside an app, must not be treated as a
        // standalone installation at its nested path.
        for (index, component) in components.enumerated() {
            if let kind = componentKind(component), kind == .applicationBundle || kind == .applicationComponent {
                return kind
            }
            if component == "library", index + 1 < components.count {
                let directory = components[index + 1]
                if componentDirectories.contains(directory) { return .applicationComponent }
                if directory == "audio", index + 2 < components.count,
                   audioComponentDirectories.contains(components[index + 2]) { return .applicationComponent }
                if directory == "safari", index + 2 < components.count,
                   ["extensions", "plug-ins"].contains(components[index + 2]) { return .applicationComponent }
            }
        }
        for (parent, child) in zip(components, components.dropFirst()) where parent == "library" {
            if applicationDirectories.contains(child) { return .applicationData }
        }
        if components.last == "library" { return .applicationData }
        return nil
    }

    private static func componentKind(_ component: String) -> Kind? {
        if credentialDirectories.contains(component) || component.hasSuffix(".keychain") || component.hasSuffix(".keychain-db") {
            return .credentials
        }
        if repositoryMarkers.contains(component) { return .repository }
        if ["backups.backupdb", ".mobilebackups", ".timemachine"].contains(component) { return .deviceBackup }
        if component.hasSuffix(".app") { return .applicationBundle }
        if let dot = component.lastIndex(of: "."), componentSuffixes.contains(String(component[component.index(after: dot)...])) {
            return .applicationComponent
        }
        return nil
    }

    package static func reason(for path: String, userProtectedDirectories: [String] = []) -> String? {
        userProtectionReason(for: path, userProtectedDirectories: userProtectedDirectories) ?? kind(of: path)?.reason
    }

    package static func userProtectionReason(for path: String, userProtectedDirectories: [String]) -> String? {
        guard !userProtectedDirectories.isEmpty, path.hasPrefix("/") else { return nil }
        let components = pathComponents(path)
        let protected = userProtectedDirectories.contains {
            $0.hasPrefix("/") && components.starts(with: pathComponents($0))
        }
        return protected ? "Protected by your settings. Upkima leaves these files in place." : nil
    }

    /// Application cleanup can rename directories with descendants; a
    /// candidate containing a protected directory is also ineligible.
    package static func overlapsUserProtectedDirectory(_ path: String, protectedDirectories: [String]) -> Bool {
        guard !protectedDirectories.isEmpty, path.hasPrefix("/") else { return false }
        let components = pathComponents(path)
        return protectedDirectories.contains { directory in
            guard directory.hasPrefix("/") else { return false }
            let protected = pathComponents(directory)
            return components.starts(with: protected) || protected.starts(with: components)
        }
    }

    private static func containsPair(_ first: String, _ second: String, in components: [String]) -> Bool {
        zip(components, components.dropFirst()).contains { pair in pair.0 == first && pair.1 == second }
    }

    private static func pathComponents(_ path: String) -> [String] {
        var parts = [String]()
        for part in path.split(separator: "/") {
            if part == "." { continue }
            if part == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(part.precomposedStringWithCanonicalMapping.lowercased())
        }
        if parts.starts(with: ["system", "volumes", "data"]) { parts.removeFirst(3) }
        if path.hasPrefix("/"), let first = parts.first, ["var", "tmp", "etc"].contains(first) {
            parts.insert("private", at: 0)
        }
        return parts
    }

    /// Read only directory-entry metadata, including a worktree's .git file.
    /// A missing marker is distinct from a directory we could not inspect.
    /// Call this for a pinned, authorized directory, outside rule parsing.
    package static func repositoryReason(in directoryPath: String) -> String? {
        guard directoryPath.hasPrefix("/") else { return "Couldn’t verify the folder’s repository status." }
        var directory = URL(filePath: directoryPath, directoryHint: .isDirectory)
        while true {
            for marker in repositoryMarkers {
                var metadata = stat()
                if lstat(directory.appending(component: marker).path, &metadata) == 0 {
                    return Kind.repository.reason
                }
                guard errno == ENOENT else { return "Couldn’t verify that this folder is outside a source repository." }
            }
            guard directory.path != "/" else { return nil }
            directory.deleteLastPathComponent()
        }
    }
}
