import Darwin
import Foundation
import Testing
@testable import HomebrewUpdate

struct UpgradeTests {
    private func info(_ fixture: Fixture) -> String {
        """
        {"casks":[{"full_token":"\(fixture.tap.cask)","installed":"1.2.0",
        "version":"1.3.0","pinned":false,"outdated":true,"disabled":false,
        "artifacts":[{"app":["Folder Rules.app"],"target":"\(fixture.app.path)"}]}]}
        """
    }

    @Test(arguments: [HomebrewInstall.Tap.hollowvyn, .legacy])
    func checksExactReleaseAndTargetBeforeQuitting(tap: HomebrewInstall.Tap) throws {
        let fixture = try Fixture(tap: tap)
        let install = try #require(fixture.detect())
        let valid = info(fixture)
        try install.validate(Data(valid.utf8), release: "1.3.0")
        for (from, to, problem) in [
            (fixture.tap.cask, "foreign/upkima/folder-rules", HomebrewInstall.Problem.changed),
            ("1.2.0", "1.2.1", .changed),
            (fixture.app.path, "/Applications/Folder Rules.app", .changed),
            ("\"pinned\":false", "\"pinned\":true", .pinned),
            ("\"outdated\":true", "\"outdated\":false", .unavailable),
            ("\"disabled\":false", "\"disabled\":true", .unavailable),
            ("1.3.0", "1.4.0", .unavailable)
        ] {
            let invalid = valid.replacingOccurrences(of: from, with: to)
            #expect(throws: problem) { try install.validate(Data(invalid.utf8), release: "1.3.0") }
        }
        #expect(throws: HomebrewInstall.Problem.changed) {
            try install.validate(Data(), release: "1.3.0")
        }
    }

    @Test func repeatsValidationAndVerifiesDiskAfterUpgrade() async throws {
        let fixture = try Fixture()
        let install = try #require(fixture.detect())
        let script = """
        #!/bin/sh
        echo "$1" >> "$0.commands"
        case "$1" in
          update) exit 0 ;;
          info) cat <<'JSON'
        \(info(fixture))
        JSON
          ;;
          upgrade) exit 0 ;;
          *) exit 1 ;;
        esac
        """
        try Data(script.utf8).write(to: fixture.brew)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.brew.path)
        try await install.prepare(for: "1.3.0")
        let log = fixture.brew.appendingPathExtension("commands")
        #expect(try String(contentsOf: log, encoding: .utf8) == "update\ninfo\n")
        await #expect(throws: HomebrewInstall.Problem.upgrade) {
            try await install.upgrade(to: "1.3.0")
        }
        #expect(install.current == install)
        try fixture.writeReceipt(tap: "other/folderrules")
        await #expect(throws: HomebrewInstall.Problem.changed) {
            try await install.upgrade(to: "1.3.0")
        }
        #expect(try String(contentsOf: log, encoding: .utf8) == "update\ninfo\ninfo\nupgrade\ninfo\n")
    }

    @Test func excludesLegacyAndCurrentProcessesUntilTheLockIsReleased() throws {
        let directory = URL.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = open(directory.appending(component: "local.FolderRules.app.update.lock").path,
                          O_CREAT | O_RDWR, 0o600)
        try #require(legacy >= 0)
        defer { close(legacy) }
        try #require(flock(legacy, LOCK_SH | LOCK_NB) == 0)
        #expect(UpdateLock(directory: directory) == nil)
        let debugIdentifier = "local.FolderRules.debug.app"
        let debug = try #require(UpdateLock(directory: directory, bundleIdentifier: debugIdentifier))
        defer { debug.unlock() }
        #expect(UpdateLock(directory: directory, bundleIdentifier: debugIdentifier) == nil)
        try #require(flock(legacy, LOCK_UN) == 0)
        let app = try #require(UpdateLock(directory: directory))
        #expect(flock(legacy, LOCK_SH | LOCK_NB) != 0)
        #expect(UpdateLock(directory: directory) == nil)
        app.unlock()
        #expect(UpdateLock(directory: directory) != nil)
    }
}
