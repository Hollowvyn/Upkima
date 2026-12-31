import Darwin
import Foundation

package struct CaskLink: Equatable, Sendable {
    package let brew: URL
    package let token: String
    package let installed: String
    package let path: String
    package let hasReceipt: Bool
    package let isSymbolicLink: Bool
    /// Verified for the exact local copy by the Homebrew target adapter.
    package let verified: Bool

    package init(brew: URL, token: String, installed: String, path: String, hasReceipt: Bool,
                 isSymbolicLink: Bool = true, verified: Bool = false) {
        self.brew = brew
        self.token = token
        self.installed = installed
        self.path = path
        self.hasReceipt = hasReceipt
        self.isSymbolicLink = isSymbolicLink
        self.verified = verified
    }

    func checking(_ verified: Bool) -> Self {
        Self(brew: brew, token: token, installed: installed, path: path, hasReceipt: hasReceipt,
             isSymbolicLink: isSymbolicLink, verified: verified)
    }
}

/// Retain incomplete and conflicting claims as evidence for review. A filename
/// alone never grants ownership or makes an update or cleanup eligible.
struct CaskLinks {
    let values: [String: [CaskLink]]
    let incomplete: Bool

    init(prefixes: [URL]) throws {
        let files = FileManager.default
        var readFailed = false
        func children(_ parent: URL, optional: Bool = false) -> [URL] {
            // Standard Homebrew prefixes and Caskroom may legitimately be absent.
            var status = stat()
            if lstat(parent.path, &status) != 0 {
                if !(optional && errno == ENOENT) { readFailed = true }
                return []
            }
            guard status.st_mode & S_IFMT == S_IFDIR,
                  let parent = canonicalMetadataURL(parent) else {
                readFailed = true
                return []
            }
            do {
                return try files.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                     options: .skipsHiddenFiles)
            } catch {
                readFailed = true
                return []
            }
        }
        func directory(_ url: URL) -> Bool {
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink == false else {
                readFailed = true
                return false
            }
            return values.isDirectory == true
        }
        var result: [String: [CaskLink]] = [:]
        for prefix in prefixes {
            let caskroom = prefix.appendingPathComponent("Caskroom")
            for candidate in children(caskroom, optional: true) where directory(candidate) {
                try Task.checkCancellation()
                guard let room = canonicalMetadataURL(candidate), let parent = canonicalMetadataURL(caskroom),
                      room.deletingLastPathComponent().path == parent.path else {
                    readFailed = true
                    continue
                }
                let file = room.appendingPathComponent(".metadata/INSTALL_RECEIPT.json")
                let receipt = readSmallMetadata(file).flatMap {
                    try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
                }
                let source = receipt?["source"] as? [String: Any]
                let installed = source?["version"] as? String
                let standardReceipt = source?["tap"] as? String == "homebrew/cask"
                var represented = Set<String>()
                let brew = prefix.appendingPathComponent("bin/brew")
                for candidate in children(room) where directory(candidate) {
                    guard let version = canonicalMetadataURL(candidate),
                          version.deletingLastPathComponent().path == room.path else {
                        readFailed = true
                        continue
                    }
                    for link in children(version) where link.pathExtension.lowercased() == "app" {
                        let hasReceipt = standardReceipt && installed == version.lastPathComponent
                        if hasReceipt { represented.insert(link.lastPathComponent) }
                        let isLink = (try? link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
                        result[link.lastPathComponent, default: []].append(CaskLink(
                            brew: brew, token: room.lastPathComponent,
                            installed: version.lastPathComponent, path: link.resolvingSymlinksInPath().path,
                            hasReceipt: hasReceipt, isSymbolicLink: isLink
                        ))
                    }
                }
                // An external upgrade can remove the installed-version
                // symlink temporarily without removing its receipt. Preserve
                // declared bundle names as ambiguous claims, never ownership.
                if standardReceipt, let installed {
                    for artifact in receipt?["uninstall_artifacts"] as? [[String: Any]] ?? [] {
                        for name in artifact["app"] as? [String] ?? [] where
                            ApplicationBundleMetadata.safeComponent(name) &&
                            name.lowercased().hasSuffix(".app") && !represented.contains(name) {
                            represented.insert(name)
                            result[name, default: []].append(CaskLink(
                                brew: brew, token: room.lastPathComponent, installed: installed,
                                path: artifact["target"] as? String ?? "", hasReceipt: true, isSymbolicLink: false
                            ))
                        }
                    }
                }
            }
        }
        values = result.mapValues { $0.sorted { ($0.brew.path, $0.token, $0.installed, $0.path) < ($1.brew.path, $1.token, $1.installed, $1.path) } }
        incomplete = readFailed
    }
}
