import Foundation
import Testing
@testable import HomebrewUpdate

struct CaskTargetTests {
    @Test func usesOnlyNamedCaskAndKeepsTheReviewedLocation() async throws {
        let f = try CaskFixture()
        try await f.target.preflight(root: f.root)
        #expect(try f.commands() == ["info"])
        try await f.target.upgrade(root: f.root, isRunning: { false })
        #expect(try f.commands() == ["info", "info", "upgrade"])
        #expect(CaskTarget.owns(brew: f.brew, token: "sample", app: f.app, installed: "2.0,xyz", root: f.root))
    }

    @Test func checksRunningStateOnlyAtInstallation() async throws {
        let f = try CaskFixture()
        await #expect(throws: CaskTarget.Problem.running) {
            try await f.target.upgrade(root: f.root, isRunning: { true })
        }
        #expect(try f.commands() == ["info"])
    }

    @Test func rechecksReviewedCopyAfterPreflightBeforeInvokingUpgrade() async throws {
        let f = try CaskFixture()
        await #expect(throws: CaskTarget.Problem.changed) {
            try await f.target.upgrade(root: f.root, isRunning: { false }, validateCopy: { false })
        }
        #expect(try f.commands() == ["info"])
    }

    @Test func refreshesStaleMetadataForOnlyTheNamedCaskAndRechecksIdentity() async throws {
        let f = try CaskFixture()
        let stale = f.infoJSON.replacingOccurrences(of: "2.0,xyz", with: "1.0")
        try stale.write(to: f.info, atomically: true, encoding: .utf8)
        try f.infoJSON.write(to: f.brew.appendingPathExtension("fresh"), atomically: true, encoding: .utf8)
        try await f.target.upgrade(root: f.root, isRunning: { false })
        #expect(try f.commands() == ["info", "outdated", "info", "upgrade"])
    }

    @Test func rejectsForeignInputsBeforeLaunchingBrew() async throws {
        let f = try CaskFixture()
        for token in ["", "--greedy", "-f", "owner/tap/app", "../app", "foo\n", "sample@2", "folder-rules", "upkima"] {
            await #expect(throws: CaskTarget.Problem.changed) {
                try await f.makeTarget(token: token).preflight(root: f.root)
            }
        }
        for release in ["latest", "1.0", "1.0,1", "0.9", "2.0-beta", "2.0/../app"] {
            await #expect(throws: CaskTarget.Problem.changed) {
                try await f.makeTarget(release: release).preflight(root: f.root)
            }
        }
        for brew in [f.root.appendingPathComponent("bin/brew"), f.brew.appendingPathExtension("other")] {
            #expect(!CaskTarget.owns(brew: brew, token: "sample", app: f.app, installed: "1.0", root: f.root))
        }
        try f.writeApp("1.0", id: "local.FolderRules.app")
        await #expect(throws: CaskTarget.Problem.changed) { try await f.target.preflight(root: f.root) }
        try f.writeApp("1.1")
        await #expect(throws: CaskTarget.Problem.changed) { try await f.target.preflight(root: f.root) }
        #expect(!FileManager.default.fileExists(atPath: f.log.path))
    }

    @Test func requiresCorrectReceiptConfigUnpinnedAndLinkedCopy() throws {
        let f = try CaskFixture()
        let files = FileManager.default
        func owns() -> Bool {
            CaskTarget.owns(brew: f.brew, token: "sample", app: f.app, installed: "1.0", root: f.root)
        }
        #expect(owns())
        for (from, to) in [("homebrew/cask", "stranger/tap"), ("1.0", "0.8"),
                           ("false", "true"), ("\"app\"", "\"pkg\"")] {
            try f.receiptJSON.replacingOccurrences(of: from, with: to).write(to: f.receipt, atomically: true, encoding: .utf8)
            #expect(!owns())
        }
        try f.receiptJSON.write(to: f.receipt, atomically: true, encoding: .utf8)
        let pin = f.prefix.appendingPathComponent("var/homebrew/pinned_casks/sample")
        try files.createDirectory(at: pin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: pin, withDestinationURL: f.link.deletingLastPathComponent())
        #expect(!owns())
        try files.removeItem(at: pin)
        #expect(owns())
        try files.removeItem(at: f.link)
        try files.copyItem(at: f.app, to: f.link)
        #expect(!owns())
    }

    @Test func rejectsChangedOrUnsafeOffersBeforeUpgrade() async throws {
        let f = try CaskFixture()
        for (from, to) in [
            ("\"pinned\":false", "\"pinned\":true"), ("\"disabled\":false", "\"disabled\":true"),
            ("\"deprecated\":false", "\"deprecated\":true"), ("\"outdated\":true", "\"outdated\":false"),
            ("\"caveats\":null", "\"caveats\":\"Run an installer\""),
            ("test.sample", "other.bundle"),
            ("\"bundle_short_version\":\"1.0\"", "\"bundle_short_version\":\"1.2\""),
            ("homebrew/cask", "other/tap"), ("2.0,xyz", "2.1,xyz"), ("\"installed\":\"1.0\"", "\"installed\":\"1.1\""),
            (f.app.path, "/Applications/Sample.app"), ("\"app\":", "\"pkg\":"),
            ("\"macos\":{}", "\"formula\":[\"other\"]"), ("\"macos\":{}", "\"cask\":[\"other\"]"),
            (String(repeating: "a", count: 64), "no_check")
        ] {
            let invalid = f.infoJSON.replacingOccurrences(of: from, with: to)
            try invalid.write(to: f.info, atomically: true, encoding: .utf8)
            await #expect(throws: CaskTarget.Problem.self) {
                try await f.target.upgrade(root: f.root, isRunning: { false })
            }
        }
        let commands = try f.commands()
        #expect(commands.allSatisfy { ["info", "outdated"].contains($0) })
        #expect(commands.filter { $0 == "outdated" }.count == 1)
    }

    @Test func allowsOnlySimpleAppAndBundledCommandArtifacts() throws {
        let f = try CaskFixture()
        let app: [String: Any] = ["app": ["Sample.app"], "target": "/Applications/Sample.app"]
        let binary: [String: Any] = ["binary": ["$APPDIR/Sample.app/Contents/MacOS/sample"], "target": "$HOMEBREW_PREFIX/bin/sample"]
        #expect(CaskTarget.supports(artifacts: [app, binary, ["uninstall": [["quit": "test.sample"]]], ["zap": []]], app: f.app))
        let blocked: [[String: Any]] = [
            app, ["installer": []], ["pkg": []], ["postflight": NSNull()], ["uninstall": [["launchctl": "helper"]]],
            ["app": ["Sample.app"], "pkg": []], ["binary": ["/usr/local/other"]],
            ["binary": ["$APPDIR/Sample.app/Contents/../outside"]], ["binary": ["$APPDIR/Sample.app/Contents/tool", ["target": "/tmp/foo"]]]
        ]
        for extra in blocked {
            #expect(!CaskTarget.supports(artifacts: [app, extra], app: f.app))
        }
    }

    @Test func rejectsFailureOrSuccessWithoutReplacement() async throws {
        let f = try CaskFixture()
        try Data("fail".utf8).write(to: f.brew.appendingPathExtension("fail"))
        await #expect(throws: CaskTarget.Problem.failed) {
            try await f.target.upgrade(root: f.root, isRunning: { false })
        }
        try FileManager.default.removeItem(at: f.brew.appendingPathExtension("fail"))
        try Data().write(to: f.brew.appendingPathExtension("noop"))
        await #expect(throws: CaskTarget.Problem.unverified) {
            try await f.target.upgrade(root: f.root, isRunning: { false })
        }
    }
}

private final class CaskFixture {
    let root = URL.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    var prefix: URL { root.appendingPathComponent("opt/homebrew") }
    var app: URL { root.appendingPathComponent("Applications/Music Production/Sample.app") }
    var brew: URL { prefix.appendingPathComponent("bin/brew") }
    var room: URL { prefix.appendingPathComponent("Caskroom/sample") }
    var receipt: URL { room.appendingPathComponent(".metadata/INSTALL_RECEIPT.json") }
    var link: URL { room.appendingPathComponent("1.0/Sample.app") }
    var info: URL { brew.appendingPathExtension("info") }
    var log: URL { brew.appendingPathExtension("log") }
    var target: CaskTarget { makeTarget() }

    func makeTarget(token: String = "sample", release: String = "2.0,xyz") -> CaskTarget {
        CaskTarget(brew: brew, token: token, app: app, installed: "1.0", release: release, bundleID: "test.sample", current: "1.0")
    }

    var receiptJSON: String {
        """
        {"source":{"tap":"homebrew/cask","version":"1.0"},"loaded_from_api":true,
        "uninstall_flight_blocks":false,"uninstall_artifacts":[{"app":["Sample.app"]}]}
        """
    }

    var infoJSON: String {
        """
        {"casks":[{"token":"sample","full_token":"sample","tap":"homebrew/cask","installed":"1.0",
        "version":"2.0,xyz","disabled":false,"deprecated":false,"outdated":true,"pinned":false,
        "bundle_short_version":"1.0","auto_updates":true,"caveats":null,
        "depends_on":{"macos":{}},"sha256":"\(String(repeating: "a", count: 64))",
        "artifacts":[{"app":["Sample.app"],"target":"\(app.path)"},{"uninstall":[{"quit":"test.sample"}]}]}]}
        """
    }

    func writeApp(_ version: String, id: String = "test.sample") throws {
        let data = try PropertyListEncoder().encode([
            "CFBundleShortVersionString": version, "CFBundleIdentifier": id, "CFBundleExecutable": "Sample"
        ])
        try data.write(to: app.appendingPathComponent("Contents/Info.plist"))
    }

    func commands() throws -> [String] {
        try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    init() throws {
        let files = FileManager.default
        let executable = app.appendingPathComponent("Contents/MacOS/Sample")
        for directory in [executable.deletingLastPathComponent(), brew.deletingLastPathComponent(),
                          link.deletingLastPathComponent(), receipt.deletingLastPathComponent()] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data().write(to: executable)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        try files.createSymbolicLink(at: link, withDestinationURL: app)
        try writeApp("1.0")
        try receiptJSON.write(to: receipt, atomically: true, encoding: .utf8)
        let config = ["explicit": ["appdir": app.deletingLastPathComponent().path]]
        try JSONEncoder().encode(config).write(to: room.appendingPathComponent(".metadata/config.json"))
        try infoJSON.write(to: info, atomically: true, encoding: .utf8)
        let script = """
        #!/bin/sh
        set -eu
        echo "$1" >> "$0.log"
        test "$HOMEBREW_NO_AUTO_UPDATE" = 1
        test "$HOMEBREW_NO_ASK" = 1
        test "$HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK" = 1
        test "$HOMEBREW_NO_SUDO" = 1
        test "$HOMEBREW_NO_UPGRADE_QUIT_CASKS" = 1
        test "$HOMEBREW_NO_INSTALL_CLEANUP" = 1
        test "$HOMEBREW_NO_AUTOREMOVE" = 1
        case "$1" in
          info)
            test "$*" = "info --json=v2 --cask homebrew/cask/sample"
            cat "$0.info"
            ;;
          outdated)
            test "$HOMEBREW_FORCE_API_AUTO_UPDATE" = 1
            test "$HOMEBREW_API_AUTO_UPDATE_SECS" = 0
            test "$*" = "outdated --cask --json=v2 --greedy-auto-updates homebrew/cask/sample"
            cp "$0.fresh" "$0.info"
            echo '{"casks":[{"name":"sample","installed_versions":["1.0"],"current_version":"2.0,xyz","pinned":false}]}'
            exit 1
            ;;
          upgrade)
            test -z "${HOMEBREW_FORCE_API_AUTO_UPDATE:-}"
            test "$#" = 6
            test "$*" = "upgrade --cask --no-quit --require-sha --appdir=\(app.deletingLastPathComponent().path) homebrew/cask/sample"
            if test -e "$0.fail"; then exit 1; fi
            if test -e "$0.noop"; then exit 0; fi
            mv "\(room.path)/1.0" "\(room.path)/2.0,xyz"
            sed -i '' 's/1.0/2.0,xyz/' "\(receipt.path)"
            cp "$0.updated" "\(app.path)/Contents/Info.plist"
            ;;
          *) exit 1 ;;
        esac
        """
        try PropertyListEncoder().encode([
            "CFBundleShortVersionString": "2.0", "CFBundleIdentifier": "test.sample", "CFBundleExecutable": "Sample"
        ]).write(to: brew.appendingPathExtension("updated"))
        try script.write(to: brew, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    }

    deinit { try? FileManager.default.removeItem(at: root) }
}
