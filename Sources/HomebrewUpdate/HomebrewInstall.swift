import Foundation

public struct HomebrewInstall: Sendable, Equatable {
    static let token = "upkima"
    static let tap = "hollowvyn/upkima"
    static let cask = "\(tap)/\(token)"
    static let caskPath = "Library/Taps/hollowvyn/homebrew-upkima/Casks/\(token).rb"
    static let appName = "Upkima.app"
    private static let executable = "Upkima"

    public let brew: URL
    public let app: URL
    public let version: String

    /// Only offer an upgrade for the exact app Homebrew would replace.
    public static func detect(
        app: URL,
        prefixes: [URL] = [URL(fileURLWithPath: "/opt/homebrew"), URL(fileURLWithPath: "/usr/local")]
    ) -> HomebrewInstall? {
        let files = FileManager.default
        // Read the disk copy again after an upgrade. Bundle caches the running version.
        guard app.isFileURL, app.lastPathComponent == appName,
              (try? files.attributesOfItem(atPath: app.path)[.type] as? FileAttributeType) == .typeDirectory,
              let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListDecoder().decode(AppInfo.self, from: data),
              info.CFBundleIdentifier == "local.FolderRules.app",
              info.CFBundleExecutable == executable,
              isExecutable(app.appendingPathComponent("Contents/MacOS/\(executable)")),
              info.CFBundleShortVersionString.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil
        else { return nil }

        let version = info.CFBundleShortVersionString
        for prefix in prefixes where prefix.isFileURL {
            let brew = prefix.appendingPathComponent("bin/brew")
            let room = prefix.appendingPathComponent("Caskroom/\(token)")
            let receipt = room.appendingPathComponent(".metadata/INSTALL_RECEIPT.json")
            let link = room.appendingPathComponent(version).appendingPathComponent(app.lastPathComponent)
            // On Intel, /usr/local/bin/brew links into /usr/local/Homebrew.
            let binary = brew.resolvingSymlinksInPath()
            let repository = binary.deletingLastPathComponent().deletingLastPathComponent()
            guard isExecutable(binary),
                  let json = try? Data(contentsOf: receipt),
                  let source = try? JSONDecoder().decode(Receipt.self, from: json).source,
                  source.tap == tap, source.version == version
            else { continue }

            let caskFile = repository.appendingPathComponent(caskPath)
            guard (try? caskFile.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  URL(fileURLWithPath: source.path).resolvingSymlinksInPath().path == caskFile.resolvingSymlinksInPath().path,
                  (try? link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true,
                  link.resolvingSymlinksInPath().path == app.resolvingSymlinksInPath().path
            else { continue }
            return HomebrewInstall(brew: brew, app: app, version: version)
        }
        return nil
    }

    private static func isExecutable(_ file: URL) -> Bool {
        FileManager.default.isExecutableFile(atPath: file.path)
            && (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    private struct AppInfo: Decodable {
        let CFBundleIdentifier: String
        let CFBundleExecutable: String
        let CFBundleShortVersionString: String
    }

    private struct Receipt: Decodable {
        let source: Source

        struct Source: Decodable {
            let tap: String
            let version: String
            let path: String
        }
    }
}
