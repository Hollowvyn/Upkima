import AppUpdates
import AppUpdatesFeature
import Foundation
import Testing
@testable import HomebrewUpdate
@testable import MacAppUpdates

@MainActor
struct HomebrewWorkflowTests {
    @Test func catalogOfferBecomesVerifiedUpdateInTheSameCustomFolder() async throws {
        let fixture = try DiscoveryFixture(nestedPrefix: true)
        let path = "Tools/Disposable"
        let app = try fixture.install(path)
        try fixture.link(app)
        let brew = fixture.prefix.appendingPathComponent("bin/brew")
        let room = fixture.prefix.appendingPathComponent("Caskroom/sample")
        let receipt = room.appendingPathComponent(".metadata/INSTALL_RECEIPT.json")
        let targetFolder = app.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: brew.deletingLastPathComponent(), withIntermediateDirectories: true)

        func makeReceipt(_ version: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "source": ["tap": "homebrew/cask", "version": version],
                "loaded_from_api": true, "uninstall_flight_blocks": false,
                "uninstall_artifacts": [["app": ["Disposable.app"]]]
            ])
        }
        try makeReceipt("1.0").write(to: receipt)
        try makeReceipt("2.0").write(to: brew.appendingPathExtension("receipt"))
        let config = ["explicit": ["appdir": targetFolder.path]]
        try JSONEncoder().encode(config).write(to: room.appendingPathComponent(".metadata/config.json"))
        let updated = ["CFBundleIdentifier": "test.app", "CFBundleVersion": "20",
                       "CFBundleShortVersionString": "2.0", "CFBundleExecutable": "Test"]
        try PropertyListEncoder().encode(updated).write(to: brew.appendingPathExtension("plist"))

        let catalogRow = fixture.entry("Disposable")
        var infoRow = catalogRow
        infoRow["installed"] = "1.0"
        infoRow["bundle_short_version"] = "1.0"
        infoRow["outdated"] = true
        infoRow["artifacts"] = [["app": ["Disposable.app"], "target": app.path]]
        try JSONSerialization.data(withJSONObject: ["casks": [infoRow]]).write(to: brew.appendingPathExtension("info"))

        let script = """
        #!/bin/sh
        set -eu
        case "$1" in
          info) cat "$0.info" ;;
          upgrade)
            test "$*" = "upgrade --cask --no-quit --require-sha --appdir=\(targetFolder.path) homebrew/cask/sample"
            printf '%s\\n' "$*" >> "$0.upgraded"
            mv "\(room.path)/1.0" "\(room.path)/2.0"
            cp "$0.receipt" "\(receipt.path)"
            cp "$0.plist" "\(app.path)/Contents/Info.plist"
            ;;
          *) exit 1 ;;
        esac
        """
        try script.write(to: brew, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)

        let root = fixture.root
        let catalog = try JSONSerialization.data(withJSONObject: [catalogRow])
        let discovery = AppDiscovery(
            roots: [fixture.apps], prefixes: [fixture.prefix],
            catalog: CaskCatalog(cache: fixture.cache) { request in
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (catalog, response)
            },
            owns: { CaskTarget.owns(brew: $0, token: $1, app: $2, installed: $3, root: root) }
        )

        let runtime = UpdateRuntime(operations: AppUpdateOperations(
            scan: { try await discovery.scan() },
            inspect: { inspectInstalledCopy($0) },
            preflight: { try await Self.target($0).preflight(root: root) },
            upgrade: { try await Self.target($0).upgrade(root: root, isRunning: { false }) },
            running: { _ in false },
            quit: { _ in false },
            reopen: { _ in false },
            open: { _ in },
            notify: { _ in false },
            requestNotifications: { false }
        ))
        let model = AppUpdatesViewModel(runtime: runtime)
        runtime.start(load: { AppUpdateRecord() }, save: { _ in }, automatic: false)
        model.send(.checkNow)
        try await idle(model)
        let review = try #require(model.apps.first)
        #expect(review.url.path == app.path)
        #expect(review.isMajor)
        #expect(model.selectedOffers == [review])
        #expect(model.updateCount == 1)
        #expect(!FileManager.default.fileExists(atPath: brew.appendingPathExtension("upgraded").path))

        model.send(.install(model.selectedOffers))
        try await idle(model)
        #expect(model.results[review.id] == .updated)
        #expect(model.updateCount == 0)
        #expect(model.apps.first?.version == "2.0")
        #expect(CaskTarget.owns(brew: brew, token: "sample", app: app, installed: "2.0", root: root))
        let upgrades = try String(contentsOf: brew.appendingPathExtension("upgraded"), encoding: .utf8)
        #expect(upgrades.split(separator: "\n").count == 1)
    }

    private nonisolated static func target(_ app: InstalledApp) throws -> CaskTarget {
        guard case let .homebrew(offer) = app.route else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        return CaskTarget(brew: offer.brew, token: offer.token, app: app.url, installed: offer.installed,
                          release: offer.release, bundleID: app.bundleID, current: app.version)
    }

    private func idle(_ model: AppUpdatesViewModel) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(4)
        while model.isBusy && clock.now < deadline { try await clock.sleep(for: .milliseconds(15)) }
        try #require(!model.isBusy)
    }
}
