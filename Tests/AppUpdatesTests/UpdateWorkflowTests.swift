import Foundation
import Testing
@testable import AppUpdates

@MainActor
struct UpdateWorkflowTests {
    @Test func scheduledReviewUpdatesThreeAndLeavesOneRunning() async throws {
        let scene = try UpdateScenario()
        let model = scene.model()
        model.checkIfDue()
        try await eventually { !model.isBusy && model.updateCount == 4 }
        #expect(scene.scans == 1)
        #expect(scene.upgraded.isEmpty)
        #expect(scene.notifications == [["Alpha", "Bravo", "Charlie", "Delta"]])
        #expect(model.selected.count == 4)
        #expect(model.apps.first(where: { $0.name == "Charlie" })?.isMajor == true)

        model.updateSelected()
        try await eventually { model.runningPrompt.count == 2 }
        #expect(scene.closed.isEmpty)
        let onlyAlpha = try #require(model.runningPrompt.first { $0.name == "Alpha" }).id
        model.confirmQuit([onlyAlpha])
        try await eventually { !model.isBusy }
        #expect(scene.upgraded == ["Alpha", "Charlie", "Delta"])
        #expect(scene.closed == ["Alpha"])
        #expect(scene.reopened == ["Alpha"])
        #expect(model.updateCount == 1)
        #expect(model.message?.hasPrefix("3 updated") == true)
        #expect(scene.notifications.count == 1)

        let bravo = try #require(model.apps.first { $0.name == "Bravo" })
        #expect(model.results[bravo.id] == .skipped("Still running. Choose Quit & Update when you’re ready."))
        model.quitAndUpdate(bravo)
        try await eventually { model.runningPrompt.map(\.id) == [bravo.id] }
        model.confirmQuit([bravo.id])
        try await eventually { !model.isBusy }
        #expect(model.updateCount == 0)
        #expect(scene.closed == ["Alpha", "Bravo"])
        #expect(scene.reopened == ["Alpha", "Bravo"])
        #expect(scene.saved.inProgress == nil)
    }

    @Test func wakeCatchesUpOnceAndPersistentNotificationsStayQuiet() async throws {
        let scene = try UpdateScenario()
        let first = scene.model()
        first.checkIfDue()
        try await eventually { !first.isBusy && scene.scans == 1 }
        scene.now.addTimeInterval(3 * 86_400)
        let reopened = scene.model()
        reopened.checkIfDue()
        reopened.checkIfDue()
        try await eventually { !reopened.isBusy && scene.scans == 2 }
        #expect(scene.notifications.count == 1)
        #expect(scene.upgraded.isEmpty)

        reopened.setCadence(.weekly)
        scene.now.addTimeInterval(2 * 86_400)
        reopened.checkIfDue()
        #expect(scene.scans == 2)
        reopened.checkNow()
        try await eventually { !reopened.isBusy && scene.scans == 3 }
        #expect(scene.notifications.count == 1)
    }

    @Test func failedScanKeepsRowsVisibleAndPreventsApproval() async throws {
        let scene = try UpdateScenario()
        let model = scene.model()
        model.checkNow()
        try await eventually { !model.isBusy && model.updateCount == 4 }
        let last = model.lastChecked
        scene.offline = true
        scene.now.addTimeInterval(86_400)
        model.checkIfDue()
        try await eventually { !model.isBusy && scene.scans == 2 }
        #expect(model.updateCount == 4)
        #expect(model.lastChecked == last)
        #expect(model.warning != nil)
        #expect(model.apps.allSatisfy { !model.canUpdate($0) })
        model.updateSelected()
        #expect(!model.isInstalling)
        #expect(scene.upgraded.isEmpty)
        let reopened = scene.model()
        #expect(reopened.warning != nil)
        #expect(reopened.apps.allSatisfy { !reopened.canUpdate($0) })
    }

    @Test func cancelsPromptAndRejectsAChangedOfferBeforeClosingAnything() async throws {
        let scene = try UpdateScenario()
        let model = scene.model()
        model.checkNow()
        try await eventually { !model.isBusy && model.updateCount == 4 }
        let alpha = try #require(model.apps.first { $0.name == "Alpha" })
        model.selected = [alpha.id]
        model.updateSelected()
        try await eventually { model.runningPrompt.count == 1 }
        model.cancelPrompt()
        #expect(scene.upgraded.isEmpty)
        #expect(scene.closed.isEmpty)

        model.updateSelected()
        try await eventually { model.runningPrompt.count == 1 }
        scene.changedOffers.insert(alpha.id)
        model.confirmQuit([alpha.id])
        try await eventually { !model.isBusy }
        #expect(model.results[alpha.id] == .failed("Selected release changed."))
        #expect(scene.closed.isEmpty)
        #expect(scene.upgraded.isEmpty)
    }

    @Test func restartRechecksInterruptedWorkAndNeverContinuesAnApprovedBatch() async throws {
        let scene = try UpdateScenario()
        scene.saved.inProgress = scene.offers[0]
        scene.saved.apps = scene.offers
        let model = scene.model()
        #expect(model.apps.allSatisfy { !model.canUpdate($0) })
        model.checkNow()
        try await eventually { !model.isBusy && scene.scans == 1 }
        #expect(scene.saved.inProgress == nil)
        #expect(scene.upgraded.isEmpty)
        #expect(scene.closed.isEmpty)
        #expect(model.message?.contains("requires approval") == true)
    }

    private func eventually(_ ready: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(4)
        while !ready() && clock.now < deadline {
            try await clock.sleep(for: .milliseconds(15))
        }
        try #require(ready())
    }
}

@MainActor
private final class UpdateScenario {
    let root = URL.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    let offers: [InstalledApp]
    var now = Date(timeIntervalSince1970: 2_000_000)
    var saved = AppUpdateRecord()
    var running: Set<String> = ["Alpha", "Bravo"]
    var closed: [String] = []
    var reopened: [String] = []
    var upgraded: [String] = []
    var notifications: [[String]] = []
    var changedOffers: Set<String> = []
    var offline = false
    var scans = 0

    init() throws {
        let dir = root
        offers = ["Alpha", "Bravo", "Charlie", "Delta"].map { name in
            let release = name == "Charlie" ? "2.0" : "1.1"
            return InstalledApp(
                url: dir.appendingPathComponent("\(name).app"), bundleID: "test.appupdates.\(name)", name: name,
                version: "1.0", build: "10", available: release,
                route: .homebrew(CaskOffer(brew: dir.appendingPathComponent("brew"), token: name.lowercased(),
                                           installed: "1.0", release: release)), isMajor: name == "Charlie"
            )
        }
        for app in offers {
            let executable = app.url.appendingPathComponent("Contents/MacOS/\(app.name)")
            try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
            try write(app, version: "1.0", build: "10")
        }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func model() -> AppUpdatesViewModel {
        let operations = AppUpdateOperations(
            scan: { await self.scan() },
            inspect: { inspectInstalledCopy($0) },
            preflight: { try await self.validate($0) },
            upgrade: { try await self.install($0) },
            running: { self.running.contains($0.name) },
            quit: {
                guard self.running.remove($0.name) != nil else { return false }
                self.closed.append($0.name)
                return true
            },
            reopen: { self.running.insert($0.name); self.reopened.append($0.name); return true },
            open: { _ in },
            notify: { self.notifications.append($0); return true },
            requestNotifications: { true }
        )
        let model = AppUpdatesViewModel(operations: operations, now: { self.now })
        model.start(record: saved, save: { self.saved = $0 }, automatic: false)
        return model
    }

    private func scan() -> ScanResult {
        scans += 1
        if offline {
            return ScanResult(apps: offers.map { $0.showsCurrent(version: $0.version, build: $0.build) },
                              warning: "Offline.")
        }
        return ScanResult(apps: offers.map { app in
            if case let .target(version, build) = inspectInstalledCopy(app) {
                return app.showsCurrent(version: version, build: build)
            }
            return app
        })
    }

    private func validate(_ app: InstalledApp) throws {
        if changedOffers.contains(app.id) { throw ScenarioError.changed }
    }

    private func install(_ app: InstalledApp) throws {
        try validate(app)
        try write(app, version: app.available ?? "", build: "20")
        upgraded.append(app.name)
    }

    private func write(_ app: InstalledApp, version: String, build: String) throws {
        let plist = ["CFBundleIdentifier": app.bundleID, "CFBundleShortVersionString": version,
                     "CFBundleVersion": build, "CFBundleExecutable": app.name]
        try PropertyListEncoder().encode(plist).write(to: app.url.appendingPathComponent("Contents/Info.plist"), options: .atomic)
    }

    private enum ScenarioError: LocalizedError {
        case changed
        var errorDescription: String? { "Selected release changed." }
    }
}
