import AppKit
import Darwin
import Foundation

/// The copy and the release that were reviewed. The Homebrew receipt and the
/// app's own version can differ if an app has updated itself.
package struct CaskTarget: Sendable {
    let brew: URL
    let token: String
    let app: URL
    let installed: String
    let release: String
    let bundleID: String
    let current: String

    package init(brew: URL, token: String, app: URL, installed: String, release: String, bundleID: String, current: String) {
        self.brew = brew
        self.token = token
        self.app = app
        self.installed = installed
        self.release = release
        self.bundleID = bundleID
        self.current = current
    }

    enum Problem: LocalizedError {
        case changed, unavailable, unsafe, running, failed, unverified

        var errorDescription: String? {
            switch self {
            case .changed: "The app or its Homebrew installation changed. Check for updates again."
            case .unavailable: "Homebrew couldn’t confirm the selected release. Check for updates again."
            case .unsafe: "This update needs a manual review of its permissions or installation steps."
            case .running: "The app is still open. Quit it before updating."
            case .failed: "Homebrew couldn’t install the update. Check the installed app before retrying."
            case .unverified: "Homebrew finished, but the installed version could not be verified."
            }
        }
    }

    package func preflight() async throws {
        try await preflight(root: URL(fileURLWithPath: "/"))
    }

    package func upgrade(validateCopy: @escaping @Sendable () async throws -> Bool = { true }) async throws {
        try await upgrade(root: URL(fileURLWithPath: "/"), isRunning: {
            !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        }, validateCopy: validateCopy)
    }

    // A synthetic root lets tests use a fake Caskroom and command without touching Homebrew.
    func preflight(root: URL) async throws {
        try Task.checkCancellation()
        guard let target = Self.version(release),
              let receipt = Self.version(installed),
              Self.version(current) == current,
              target.compare(receipt, options: .numeric) == .orderedDescending,
              target.compare(current, options: .numeric) == .orderedDescending,
              matches(root: root, receipt: installed, version: current) else { throw Problem.changed }
        var cask = try await details()
        if cask["version"] as? String != release {
            // Named info can reuse old metadata for days. Revalidate the API
            // cache once for this token without updating Homebrew or its taps.
            let check = try await read(.caskCheck(token))
            guard check["name"] as? String == token, check["pinned"] as? Bool == false,
                  check["installed_versions"] as? [String] == [installed],
                  check["current_version"] as? String == release else { throw Problem.unavailable }
            cask = try await details()
        }
        try validate(cask)
        guard matches(root: root, receipt: installed, version: current) else { throw Problem.changed }
    }

    func upgrade(root: URL, isRunning: () -> Bool, validateCopy: () async throws -> Bool = { true }) async throws {
        try await preflight(root: root)
        guard !isRunning() else { throw Problem.running }
        // The network-backed preflight may have taken time. Refresh relevant
        // app evidence, then recheck the receipt and running state before brew.
        guard try await validateCopy(), matches(root: root, receipt: installed, version: current) else { throw Problem.changed }
        guard !isRunning() else { throw Problem.running }
        try Task.checkCancellation()
        do {
            let command = BrewCommand.caskUpgrade(token, directory: app.deletingLastPathComponent().path)
            _ = try await command.run(brew: brew)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Problem.failed
        }
        // Homebrew can return success for a no-op. Re-read the plist without Bundle's cache.
        guard let target = Self.version(release), matches(root: root, receipt: release, version: target)
        else { throw Problem.unverified }
    }

    private func matches(root: URL, receipt: String, version: String) -> Bool {
        let files = FileManager.default
        guard Self.owns(brew: brew, token: token, app: app, installed: receipt, root: root),
              !bundleID.isEmpty, bundleID != "local.FolderRules.app",
              !files.fileExists(atPath: app.appendingPathComponent("Contents/_MASReceipt/receipt").path),
              let data = Self.readFile(app.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListDecoder().decode(AppInfo.self, from: data),
              info.CFBundleIdentifier == bundleID, info.CFBundleShortVersionString == version,
              !info.CFBundleExecutable.isEmpty, !info.CFBundleExecutable.contains("/")
        else { return false }
        let executable = app.appendingPathComponent("Contents/MacOS/\(info.CFBundleExecutable)")
        return files.isExecutableFile(atPath: executable.path)
            && (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            && executable.resolvingSymlinksInPath().path.hasPrefix(app.path + "/")
    }

    private struct AppInfo: Decodable {
        let CFBundleIdentifier, CFBundleShortVersionString, CFBundleExecutable: String
    }

    private static func version(_ value: String) -> String? {
        guard value.utf8.count <= 128,
              value.wholeMatch(of: /[0-9]+(\.[0-9]+)*(,[a-zA-Z0-9._-]+)?/) != nil else { return nil }
        return String(value.prefix { $0 != "," })
    }

    private func read(_ command: BrewCommand) async throws -> [String: Any] {
        let data: Data
        do { data = try await command.run(brew: brew) }
        catch {
            try Task.checkCancellation()
            throw Problem.unavailable
        }
        guard let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let casks = result["casks"] as? [[String: Any]], casks.count == 1, let cask = casks.first
        else { throw Problem.unavailable }
        return cask
    }

    private func details() async throws -> [String: Any] {
        let cask = try await read(.caskInfo(token))
        guard cask["tap"] as? String == "homebrew/cask", cask["token"] as? String == token,
              cask["full_token"] as? String == token, cask["installed"] as? String == installed,
              cask["bundle_short_version"] as? String == current, cask["version"] is String,
              cask["disabled"] as? Bool == false, cask["deprecated"] as? Bool == false,
              cask["pinned"] as? Bool == false else { throw Problem.unavailable }
        return cask
    }

    private func validate(_ cask: [String: Any]) throws {
        guard cask["version"] as? String == release, cask["outdated"] as? Bool == true
        else { throw Problem.unavailable }
        // --skip-cask-deps does not block formula installations. Only accept
        // platform constraints and reject every extra package dependency.
        guard cask["caveats"] is NSNull,
              let dependencies = cask["depends_on"] as? [String: Any],
              dependencies.keys.allSatisfy({ ["arch", "macos"].contains($0) }),
              let hash = cask["sha256"] as? String, hash.wholeMatch(of: /[0-9a-fA-F]{64}/) != nil,
              let artifacts = cask["artifacts"] as? [[String: Any]],
              Self.supports(artifacts: artifacts, app: app),
              artifacts.first(where: { $0["app"] != nil })?["target"] as? String == app.path
        else { throw Problem.unsafe }
        for action in artifacts.flatMap({ $0["uninstall"] as? [[String: Any]] ?? [] }) {
            let quit = action["quit"]
            guard quit as? String == bundleID || (quit as? [String])?.contains(bundleID) == true
            else { throw Problem.changed }
        }
    }

    package static func owns(brew: URL, token: String, app: URL, installed: String) -> Bool {
        owns(brew: brew, token: token, app: app, installed: installed, root: URL(fileURLWithPath: "/"))
    }

    static func owns(brew: URL, token: String, app: URL, installed: String, root: URL) -> Bool {
        let files = FileManager.default
        let prefix = brew.deletingLastPathComponent().deletingLastPathComponent()
        let intel = prefix.path == root.appendingPathComponent("usr/local").path
        let binary = prefix.appendingPathComponent(intel ? "Homebrew/bin/brew" : "bin/brew")
        let home = files.homeDirectoryForCurrentUser
        guard brew.isFileURL, app.isFileURL, token != HomebrewInstall.token, token != "folder-rules", !token.contains(".."),
              token.wholeMatch(of: /[a-z0-9][a-z0-9+._-]*/) != nil, version(installed) != nil,
              intel || prefix.path == root.appendingPathComponent("opt/homebrew").path,
              brew.path == prefix.appendingPathComponent("bin/brew").path,
              brew.resolvingSymlinksInPath().path == binary.path,
              (try? binary.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              files.isExecutableFile(atPath: brew.path),
              app.pathExtension == "app", app.lastPathComponent != HomebrewInstall.appName,
              app.lastPathComponent != "Folder Rules.app",
              app.path.hasPrefix(root.appendingPathComponent("Applications").path + "/")
                || app.path.hasPrefix(home.appendingPathComponent("Applications").path + "/"),
              app.resolvingSymlinksInPath().path == app.path,
              let attributes = try? files.attributesOfItem(atPath: app.path),
              attributes[.type] as? FileAttributeType == .typeDirectory,
              attributes[.ownerAccountID] as? UInt32 == geteuid(),
              files.isWritableFile(atPath: app.path),
              files.isWritableFile(atPath: app.deletingLastPathComponent().path)
        else { return false }

        let room = prefix.appendingPathComponent("Caskroom/\(token)")
        let versioned = room.appendingPathComponent(installed)
        let link = versioned.appendingPathComponent(app.lastPathComponent)
        let pin = prefix.appendingPathComponent("var/homebrew/pinned_casks/\(token)")
        guard (try? files.attributesOfItem(atPath: pin.path)) == nil,
              versioned.resolvingSymlinksInPath().path == versioned.path,
              files.isWritableFile(atPath: room.path),
              (try? link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true,
              link.resolvingSymlinksInPath().path == app.path,
              let config = metadata(room, "config.json"),
              let explicit = config["explicit"] as? [String: Any],
              let receipt = metadata(room, "INSTALL_RECEIPT.json"),
              let source = receipt["source"] as? [String: Any],
              source["tap"] as? String == "homebrew/cask", source["version"] as? String == installed,
              receipt["loaded_from_api"] as? Bool == true, receipt["uninstall_flight_blocks"] as? Bool == false,
              let artifacts = receipt["uninstall_artifacts"] as? [[String: Any]],
              supports(artifacts: artifacts, app: app)
        else { return false }
        let directory = explicit["appdir"] as? String ?? root.appendingPathComponent("Applications").path
        return directory == app.deletingLastPathComponent().path
    }

    private static func metadata(_ room: URL, _ name: String) -> [String: Any]? {
        guard let data = readFile(room.appendingPathComponent(".metadata/\(name)")) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func readFile(_ file: URL) -> Data? {
        guard file.isFileURL, file.resolvingSymlinksInPath().path == file.path else { return nil }
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var metadata = stat()
        let limit = 4 * 1024 * 1024
        guard fstat(descriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_size >= 0, metadata.st_size <= limit,
              let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }
}
