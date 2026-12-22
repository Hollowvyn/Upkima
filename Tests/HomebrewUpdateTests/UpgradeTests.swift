import Foundation
import Testing
@testable import HomebrewUpdate

struct UpgradeTests {
    private func info(_ fixture: Fixture) -> String {
        """
        {"casks":[{"full_token":"tobiolutimehin/folderrules/folder-rules","installed":"1.2.0",
        "version":"1.3.0","pinned":false,"outdated":true,"disabled":false,
        "artifacts":[{"app":["Folder Rules.app"],"target":"\(fixture.app.path)"}]}]}
        """
    }

    @Test func checksExactReleaseAndTargetBeforeQuitting() throws {
        let fixture = try Fixture()
        let install = try #require(fixture.detect())
        let valid = info(fixture)
        try install.validate(Data(valid.utf8), release: "1.3.0")
        for (from, to, problem) in [
            ("folderrules/", "foreign/", HomebrewInstall.Problem.changed),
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

    @Test func blocksLaunchUntilUpdaterReleasesItsLock() throws {
        let directory = URL.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try #require(UpdateLock(updating: false, directory: directory))
        #expect(UpdateLock(updating: true, directory: directory) == nil)
        app.unlock()
        let updater = try #require(UpdateLock(updating: true, directory: directory))
        #expect(UpdateLock(updating: false, directory: directory) == nil)
        #expect(UpdateLock(updating: true, directory: directory) == nil)
        updater.unlock()
        #expect(UpdateLock(updating: false, directory: directory) != nil)
    }
}
