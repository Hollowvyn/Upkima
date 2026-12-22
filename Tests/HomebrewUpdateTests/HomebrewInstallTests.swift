import Foundation
@testable import HomebrewUpdate
import Testing

struct HomebrewInstallTests {
    @Test(arguments: [false, true])
    func findsUserAppDirectoryAndFollowsIntelBrewLink(intel: Bool) throws {
        let fixture = try Fixture(intel: intel)
        let found = try #require(HomebrewInstall.detect(app: fixture.app, prefixes: [fixture.root, fixture.prefix]))
        #expect(found.app == fixture.app)
        #expect(found.brew == fixture.brew)
        #expect(found.version == "1.2.0")
    }

    @Test func rejectsRenamedReceiptUntilHomebrewReplacesTheOldBundle() throws {
        let fixture = try Fixture()
        // Homebrew can migrate the token before it upgrades the app itself.
        try fixture.writeApp(executable: "FolderRules")
        try fixture.writeReceipt(path: fixture.cask.deletingLastPathComponent()
            .appendingPathComponent("folder-rules.rb").path)
        #expect(fixture.detect() == nil)
        try fixture.writeReceipt()
        #expect(fixture.detect() == nil)
        try fixture.writeApp()
        #expect(fixture.detect() != nil)
    }

    @Test func rejectsManualCopyAndSymlinkedApp() throws {
        let fixture = try Fixture()
        let copy = fixture.root.appendingPathComponent("Downloads/Upkima.app")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.app, to: copy)
        #expect(HomebrewInstall.detect(app: copy, prefixes: [fixture.prefix]) == nil)
        try FileManager.default.removeItem(at: fixture.app)
        try FileManager.default.createSymbolicLink(at: fixture.app, withDestinationURL: copy)
        #expect(fixture.detect() == nil)
    }

    @Test func rejectsStaleOrForeignReceipt() throws {
        let fixture = try Fixture()
        try fixture.writeReceipt(tap: "other/folderrules")
        #expect(fixture.detect() == nil)
        try fixture.writeReceipt(path: fixture.root.appendingPathComponent("upkima.rb").path)
        #expect(fixture.detect() == nil)
        try fixture.writeReceipt(version: "1.1.0")
        #expect(fixture.detect() == nil)
    }

    @Test func rejectsAnAppThatCannotRelaunch() throws {
        let fixture = try Fixture()
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fixture.executable.path)
        #expect(fixture.detect() == nil)
        try files.removeItem(at: fixture.executable)
        #expect(fixture.detect() == nil)
        try files.createDirectory(at: fixture.executable, withIntermediateDirectories: false)
        #expect(fixture.detect() == nil)
    }

    @Test func rereadsInfoPlistAfterReplacement() throws {
        let fixture = try Fixture()
        #expect(fixture.detect()?.version == "1.2.0")
        try fixture.writeApp(identifier: "other.app")
        #expect(fixture.detect() == nil)
        try fixture.writeApp(version: "1.3.0")
        #expect(fixture.detect() == nil)
        try fixture.writeReceipt(version: "1.3.0")
        try fixture.linkApp(version: "1.3.0")
        #expect(fixture.detect()?.version == "1.3.0")
    }

    @Test(arguments: ["1.2", "v1.2.0", "1.2.0-beta", "1.2.0\n", "1x2x3"])
    func rejectsMalformedVersionsEvenIfReceiptMatches(version: String) throws {
        let fixture = try Fixture()
        try fixture.writeApp(version: version)
        try fixture.writeReceipt(version: version)
        try fixture.linkApp(version: version)
        #expect(fixture.detect() == nil)
    }

    @Test func requiresExecutableBrewTapAndVersionedLink() throws {
        let fixture = try Fixture()
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fixture.brew.path)
        #expect(fixture.detect() == nil)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.brew.path)
        try files.removeItem(at: fixture.cask)
        #expect(fixture.detect() == nil)
        try Data().write(to: fixture.cask)
        try files.removeItem(at: fixture.room.appendingPathComponent("1.2.0/Upkima.app"))
        #expect(fixture.detect() == nil)
    }
}

final class Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var prefix: URL { root.appendingPathComponent("brew") }
    var app: URL { root.appendingPathComponent("Users/Tester/Applications/Upkima.app") }
    var brew: URL { prefix.appendingPathComponent("bin/brew") }
    var room: URL { prefix.appendingPathComponent("Caskroom/upkima") }
    var info: URL { app.appendingPathComponent("Contents/Info.plist") }
    var executable: URL { app.appendingPathComponent("Contents/MacOS/Upkima") }
    var receipt: URL { room.appendingPathComponent(".metadata/INSTALL_RECEIPT.json") }
    let intel: Bool
    var repository: URL { intel ? prefix.appendingPathComponent("Homebrew") : prefix }
    var cask: URL { repository.appendingPathComponent("Library/Taps/hollowvyn/homebrew-upkima/Casks/upkima.rb") }

    init(intel: Bool = false) throws {
        self.intel = intel
        let files = FileManager.default
        let binary = repository.appendingPathComponent("bin/brew")
        for file in [binary, brew, cask, executable, receipt] {
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        for file in [binary, executable] {
            try Data().write(to: file)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        if intel { try files.createSymbolicLink(at: brew, withDestinationURL: binary) }
        try Data().write(to: cask)
        try writeApp()
        try writeReceipt()
        try linkApp(version: "1.2.0")
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func detect() -> HomebrewInstall? {
        HomebrewInstall.detect(app: app, prefixes: [prefix])
    }

    func writeApp(identifier: String = "local.FolderRules.app", version: String = "1.2.0", executable: String = "Upkima") throws {
        let values = [
            "CFBundleIdentifier": identifier,
            "CFBundleExecutable": executable,
            "CFBundleShortVersionString": version
        ]
        try PropertyListEncoder().encode(values).write(to: info)
    }

    func writeReceipt(tap: String? = nil, version: String = "1.2.0", path: String? = nil) throws {
        let source = ["tap": tap ?? "hollowvyn/upkima", "version": version, "path": path ?? cask.path]
        try JSONEncoder().encode(["source": source]).write(to: receipt)
    }

    func linkApp(version: String) throws {
        let directory = room.appendingPathComponent(version)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let link = directory.appendingPathComponent(app.lastPathComponent)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app)
    }
}
