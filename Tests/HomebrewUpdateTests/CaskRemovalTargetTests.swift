import Foundation
import Testing
@testable import HomebrewUpdate

struct CaskRemovalTargetTests {
    @Test func separateReviewRemovesOnlyNamedCaskAndVerifiesBothLocations() async throws {
        let f = try RemovalFixture()
        let review = try await f.target.review(root: f.root)
        #expect(review.app.path == f.app.path)
        #expect(review.token == "sample")
        #expect(try f.commands() == ["info"])
        let outcome = try await f.target.uninstall(review, root: f.root, isRunning: { false }, validateCopy: { true })
        #expect(outcome.verified)
        #expect(outcome.bundle == .absent)
        #expect(outcome.installationRecord == .absent)
        #expect(try f.commands() == ["info", "info", "uninstall"])
        #expect(!FileManager.default.fileExists(atPath: f.app.path))
        #expect(!FileManager.default.fileExists(atPath: f.receipt.path))
        #expect(FileManager.default.fileExists(atPath: f.support.path))
        #expect(FileManager.default.fileExists(atPath: f.otherApp.path))
    }

    @Test func refusesOtherQuitIDsExtraArtifactsAndDependencies() async throws {
        let f = try RemovalFixture()
        let validReceipt = f.receiptJSON
        let app = ["app": ["Sample.app"]]
        let forbidden: [[String: Any]] = [
            ["uninstall": [["quit": ["test.sample", "other.app"]]]],
            ["uninstall": [["delete": [f.support.path]]]],
            ["uninstall": [["script": "unsafe"]]],
            ["installer": []],
            ["pkg": []],
            ["binary": ["$APPDIR/Sample.app/Contents/MacOS/sample"]],
            ["app": ["Another.app"]]
        ]
        for artifact in forbidden {
            try f.writeReceipt(artifacts: [app, artifact])
            await #expect(throws: CaskRemovalTarget.Problem.self) {
                _ = try await f.target.review(root: f.root)
            }
        }
        try validReceipt.write(to: f.receipt, atomically: true, encoding: .utf8)
        for artifact in forbidden {
            try f.writeInfo(artifacts: [["app": ["Sample.app"], "target": f.app.path], artifact])
            await #expect(throws: CaskRemovalTarget.Problem.self) {
                _ = try await f.target.review(root: f.root)
            }
        }
        try f.writeInfo(dependencies: ["formula": ["another-package"]])
        await #expect(throws: CaskRemovalTarget.Problem.unsafe) {
            _ = try await f.target.review(root: f.root)
        }
        #expect((try? f.commands().contains("uninstall")) == false)
        #expect(FileManager.default.fileExists(atPath: f.app.path))
    }

    @Test func refusesOtherInstalledVersionOrRedirectedLink() async throws {
        let f = try RemovalFixture()
        let extra = f.room.appendingPathComponent("0.9")
        try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: extra.appendingPathComponent("Sample.app"), withDestinationURL: f.otherApp)
        await #expect(throws: CaskRemovalTarget.Problem.unsafe) {
            _ = try await f.target.review(root: f.root)
        }
        try FileManager.default.removeItem(at: extra)
        try FileManager.default.removeItem(at: f.link)
        try FileManager.default.createSymbolicLink(at: f.link, withDestinationURL: f.otherApp)
        await #expect(throws: CaskRemovalTarget.Problem.changed) {
            _ = try await f.target.review(root: f.root)
        }
        #expect(!FileManager.default.fileExists(atPath: f.log.path))
    }

    @Test func rejectsReplacedBundleAndChangedReceiptBeforeMutation() async throws {
        let f = try RemovalFixture()
        let review = try await f.target.review(root: f.root)
        let old = f.root.appendingPathComponent("PreviouslyReviewed.app")
        try FileManager.default.moveItem(at: f.app, to: old)
        try FileManager.default.copyItem(at: old, to: f.app)
        await #expect(throws: CaskRemovalTarget.Problem.changed) {
            _ = try await f.target.uninstall(review, root: f.root, isRunning: { false }, validateCopy: { true })
        }
        #expect(try f.commands() == ["info"])

        let latest = try await f.target.review(root: f.root)
        await #expect(throws: CaskRemovalTarget.Problem.changed) {
            _ = try await f.target.uninstall(latest, root: f.root, isRunning: { false }, validateCopy: {
                try (f.receiptJSON + "\n").write(to: f.receipt, atomically: true, encoding: .utf8)
                return true
            })
        }
        #expect(try f.commands() == ["info", "info", "info"])
        #expect(FileManager.default.fileExists(atPath: f.app.path))
    }

    @Test func finalValidationAndRunningStateCanRefuseRemoval() async throws {
        let f = try RemovalFixture()
        let review = try await f.target.review(root: f.root)
        await #expect(throws: CaskRemovalTarget.Problem.changed) {
            _ = try await f.target.uninstall(review, root: f.root, isRunning: { false }, validateCopy: { false })
        }
        var running = false
        await #expect(throws: CaskRemovalTarget.Problem.running) {
            _ = try await f.target.uninstall(review, root: f.root, isRunning: { running }, validateCopy: {
                running = true
                return true
            })
        }
        #expect(try f.commands() == ["info", "info", "info"])
        #expect(FileManager.default.fileExists(atPath: f.app.path))
    }

    @Test func commandFailureAndNoOpAreNeverVerified() async throws {
        for marker in ["fail", "noop"] {
            let f = try RemovalFixture()
            let review = try await f.target.review(root: f.root)
            try f.mark(marker)
            let result = try await f.target.uninstall(review, root: f.root, isRunning: { false }, validateCopy: { true })
            #expect(result.commandSucceeded == (marker == "noop"))
            #expect(!result.verified)
            #expect(result.bundle == .present)
            #expect(result.installationRecord == .present)
            #expect(try f.commands().last == "uninstall")
        }
    }

    @Test func reportsPartialRemovalWithoutFallbackOrSupportCleanup() async throws {
        for marker in ["bundle-only", "record-only", "partial-failure", "receipt-only"] {
            let f = try RemovalFixture()
            let review = try await f.target.review(root: f.root)
            try f.mark(marker)
            let result = try await f.target.uninstall(review, root: f.root, isRunning: { false }, validateCopy: { true })
            #expect(!result.verified)
            #expect(result.commandSucceeded == (marker != "partial-failure"))
            switch marker {
            case "bundle-only", "partial-failure":
                #expect(result.bundle == .absent)
                #expect(result.installationRecord == .present)
            case "record-only":
                #expect(result.bundle == .present)
                #expect(result.installationRecord == .absent)
            default:
                #expect(result.bundle == .absent)
                #expect(result.installationRecord == .changedOrUnknown)
            }
            #expect(FileManager.default.fileExists(atPath: f.support.path))
            #expect(try f.commands().filter { $0 == "uninstall" }.count == 1)
        }
    }

    @Test func replacedAppOrChangedParentAfterCommandIsAmbiguous() async throws {
        for marker in ["reinstall", "relocated-parent"] {
            let f = try RemovalFixture()
            let review = try await f.target.review(root: f.root)
            try f.mark(marker)
            let result = try await f.target.uninstall(review, root: f.root, isRunning: { false }, validateCopy: { true })
            #expect(!result.verified)
            #expect(result.bundle == .changedOrUnknown)
            #expect(result.installationRecord == .absent)
        }
    }
}

private final class RemovalFixture {
    let root = URL.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    var prefix: URL { root.appendingPathComponent("opt/homebrew") }
    var app: URL { root.appendingPathComponent("Applications/Music Production/Sample.app") }
    var brew: URL { prefix.appendingPathComponent("bin/brew") }
    var room: URL { prefix.appendingPathComponent("Caskroom/sample") }
    var receipt: URL { room.appendingPathComponent(".metadata/INSTALL_RECEIPT.json") }
    var link: URL { room.appendingPathComponent("1.0/Sample.app") }
    var info: URL { brew.appendingPathExtension("info") }
    var log: URL { brew.appendingPathExtension("log") }
    var support: URL { root.appendingPathComponent("Library/Application Support/test.sample/settings.db") }
    var otherApp: URL { root.appendingPathComponent("Applications/Other.app") }
    var target: CaskRemovalTarget {
        CaskRemovalTarget(brew: brew, token: "sample", app: app, installed: "1.0",
                          bundleID: "test.sample", current: "1.0", build: "10")
    }
    var receiptJSON: String {
        """
        {"source":{"tap":"homebrew/cask","version":"1.0"},"loaded_from_api":true,
        "uninstall_flight_blocks":false,"uninstall_artifacts":[{"app":["Sample.app"]},{"uninstall":[{"quit":"test.sample"}]},{"zap":[{"trash":"test.sample"}]}]}
        """
    }

    func writeReceipt(artifacts: [[String: Any]]) throws {
        let receipt: [String: Any] = [
            "source": ["tap": "homebrew/cask", "version": "1.0"], "loaded_from_api": true,
            "uninstall_flight_blocks": false, "uninstall_artifacts": artifacts
        ]
        try JSONSerialization.data(withJSONObject: receipt).write(to: self.receipt)
    }

    func writeInfo(artifacts: [[String: Any]]? = nil, dependencies: [String: Any] = ["macos": [:]]) throws {
        let row: [String: Any] = [
            "token": "sample", "full_token": "sample", "tap": "homebrew/cask", "installed": "1.0",
            "bundle_short_version": "1.0", "version": "2.0", "pinned": false, "caveats": NSNull(),
            "depends_on": dependencies,
            "artifacts": artifacts ?? [["app": ["Sample.app"], "target": app.path],
                                       ["uninstall": [["quit": "test.sample"]]], ["zap": [["trash": support.path]]]]
        ]
        try JSONSerialization.data(withJSONObject: ["casks": [row]]).write(to: info)
    }

    func commands() throws -> [String] {
        try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    func mark(_ marker: String) throws {
        try Data().write(to: brew.appendingPathExtension(marker))
    }

    init() throws {
        let files = FileManager.default
        let executable = app.appendingPathComponent("Contents/MacOS/Sample")
        for directory in [executable.deletingLastPathComponent(), brew.deletingLastPathComponent(),
                          receipt.deletingLastPathComponent(), link.deletingLastPathComponent(),
                          support.deletingLastPathComponent(), otherApp] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data().write(to: executable)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        try PropertyListEncoder().encode([
            "CFBundleIdentifier": "test.sample", "CFBundleExecutable": "Sample",
            "CFBundleShortVersionString": "1.0", "CFBundleVersion": "10"
        ]).write(to: app.appendingPathComponent("Contents/Info.plist"))
        try Data("synthetic support".utf8).write(to: support)
        try files.createSymbolicLink(at: link, withDestinationURL: app)
        try receiptJSON.write(to: receipt, atomically: true, encoding: .utf8)
        try JSONEncoder().encode(["explicit": ["appdir": app.deletingLastPathComponent().path]])
            .write(to: room.appendingPathComponent(".metadata/config.json"))
        try writeInfo()
        let script = """
        #!/bin/sh
        set -eu
        echo "$1" >> "$0.log"
        test "$HOMEBREW_NO_AUTO_UPDATE" = 1
        test "$HOMEBREW_NO_ASK" = 1
        test "$HOMEBREW_NO_SUDO" = 1
        test "$HOMEBREW_NO_INSTALL_CLEANUP" = 1
        test "$HOMEBREW_NO_AUTOREMOVE" = 1
        case "$1" in
          info)
            test "$*" = "info --json=v2 --cask homebrew/cask/sample"
            cat "$0.info"
            ;;
          uninstall)
            test "$#" = 3
            test "$*" = "uninstall --cask homebrew/cask/sample"
            test -z "${HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK:-}"
            test -z "${HOMEBREW_FORCE_API_AUTO_UPDATE:-}"
            if test -e "$0.fail"; then exit 1; fi
            if test -e "$0.noop"; then exit 0; fi
            if test -e "$0.record-only"; then
              rm -rf "\(room.path)"
              exit 0
            fi
            if test -e "$0.relocated-parent"; then
              mv "\(app.deletingLastPathComponent().path)" "\(root.path)/Relocated"
              rm -rf "\(room.path)"
              exit 0
            fi
            mv "\(app.path)" "\(root.path)/Removed.app"
            if test -e "$0.bundle-only"; then exit 0; fi
            if test -e "$0.partial-failure"; then exit 1; fi
            if test -e "$0.receipt-only"; then
              rm "\(receipt.path)" "\(link.path)"
              exit 0
            fi
            if test -e "$0.reinstall"; then
              cp -R "\(root.path)/Removed.app" "\(app.path)"
            fi
            rm -rf "\(room.path)"
            ;;
          *) exit 1 ;;
        esac
        """
        try script.write(to: brew, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    }

    deinit { try? FileManager.default.removeItem(at: root) }
}
