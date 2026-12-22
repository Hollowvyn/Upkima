import Foundation
import MacAppUpdates
import Testing
@testable import AppUpdates
@testable import AppUpdatesFeature

@MainActor
struct UpdateWorkflowTests {
    @Test func scheduledReviewUpdatesThreeAndLeavesOneRunning() async throws {
        let scene = try UpdateScenario()
        let (runtime, model) = scene.model()
        runtime.send(.checkIfDue)
        try await eventually { !model.isBusy && model.updateCount == 4 }
        #expect(scene.scans == 1)
        #expect(scene.upgraded.isEmpty)
        #expect(scene.notifications == [["Alpha", "Bravo", "Charlie", "Delta"]])
        #expect(model.selectedOffers.count == 4)
        #expect(model.apps.first(where: { $0.name == "Charlie" })?.isMajor == true)

        model.send(.install(model.selectedOffers))
        try await eventually { model.quitApproval?.apps.count == 2 }
        #expect(scene.closed.isEmpty)
        let firstApproval = try #require(model.quitApproval)
        let onlyAlpha = try #require(firstApproval.apps.first { $0.name == "Alpha" }).id
        model.send(.confirmQuit(firstApproval.id, [onlyAlpha]))
        try await eventually { !model.isBusy }
        #expect(scene.upgraded == ["Alpha", "Charlie", "Delta"])
        #expect(scene.closed == ["Alpha"])
        #expect(scene.reopened == ["Alpha"])
        #expect(model.updateCount == 1)
        #expect(model.message?.hasPrefix("3 updated") == true)
        #expect(scene.notifications.count == 1)

        let bravo = try #require(model.apps.first { $0.name == "Bravo" })
        #expect(model.results[bravo.id] == .skipped("Skipped during approval. Choose the app again when you’re ready."))
        model.send(.install([bravo]))
        try await eventually { model.quitApproval?.apps.map(\.id) == [bravo.id] }
        let secondApproval = try #require(model.quitApproval)
        model.send(.confirmQuit(secondApproval.id, [bravo.id]))
        try await eventually { !model.isBusy }
        #expect(model.updateCount == 0)
        #expect(scene.closed == ["Alpha", "Bravo"])
        #expect(scene.reopened == ["Alpha", "Bravo"])
        #expect(scene.saved.inProgress == nil)
    }

    @Test func wakeCatchesUpOnceAndPersistentNotificationsStayQuiet() async throws {
        let scene = try UpdateScenario()
        let (firstRuntime, first) = scene.model()
        firstRuntime.send(.checkIfDue)
        try await eventually { !first.isBusy && scene.scans == 1 }
        scene.now.addTimeInterval(3 * 86_400)
        let (reopenedRuntime, reopened) = scene.model()
        reopenedRuntime.send(.checkIfDue)
        reopenedRuntime.send(.checkIfDue)
        try await eventually { !reopened.isBusy && scene.scans == 2 }
        #expect(scene.notifications.count == 1)
        #expect(scene.upgraded.isEmpty)

        reopened.send(.setCadence(.weekly))
        scene.now.addTimeInterval(2 * 86_400)
        reopenedRuntime.send(.checkIfDue)
        #expect(scene.scans == 2)
        reopened.send(.checkNow)
        try await eventually { !reopened.isBusy && scene.scans == 3 }
        #expect(scene.notifications.count == 1)
    }

    @Test func failedScanKeepsRowsVisibleAndPreventsApproval() async throws {
        let scene = try UpdateScenario()
        let (runtime, model) = scene.model()
        model.send(.checkNow)
        try await eventually { !model.isBusy && model.updateCount == 4 }
        let last = model.lastChecked
        scene.offline = true
        scene.now.addTimeInterval(86_400)
        runtime.send(.checkIfDue)
        try await eventually { !model.isBusy && scene.scans == 2 }
        #expect(model.updateCount == 4)
        #expect(model.lastChecked == last)
        #expect(model.warning != nil)
        #expect(model.apps.allSatisfy { !model.canUpdate($0) })
        model.send(.install(model.selectedOffers))
        #expect(!model.isInstalling)
        #expect(scene.upgraded.isEmpty)
        let (_, reopened) = scene.model()
        #expect(reopened.warning != nil)
        #expect(reopened.apps.allSatisfy { !reopened.canUpdate($0) })
    }

    @Test func cancelsPromptAndRejectsAChangedOfferBeforeClosingAnything() async throws {
        let scene = try UpdateScenario()
        let (_, model) = scene.model()
        model.send(.checkNow)
        try await eventually { !model.isBusy && model.updateCount == 4 }
        let alpha = try #require(model.apps.first { $0.name == "Alpha" })
        model.send(.install([alpha]))
        try await eventually { model.quitApproval?.apps.count == 1 }
        let canceled = try #require(model.quitApproval)
        model.send(.cancelPrompt(canceled.id))
        #expect(scene.upgraded.isEmpty)
        #expect(scene.closed.isEmpty)

        model.send(.install([alpha]))
        try await eventually { model.quitApproval?.apps.count == 1 }
        scene.changedOffers.insert(alpha.id)
        let current = try #require(model.quitApproval)
        model.send(.confirmQuit(canceled.id, [alpha.id]))
        #expect(model.quitApproval?.id == current.id)
        model.send(.confirmQuit(current.id, [alpha.id]))
        try await eventually { !model.isBusy }
        #expect(model.results[alpha.id] == .failed("Selected release changed."))
        #expect(scene.closed.isEmpty)
        #expect(scene.upgraded.isEmpty)
    }

    @Test func restartRechecksInterruptedWorkAndNeverContinuesAnApprovedBatch() async throws {
        let scene = try UpdateScenario()
        scene.saved.inProgress = scene.offers[0]
        scene.saved.apps = scene.offers
        let (_, model) = scene.model()
        #expect(model.apps.allSatisfy { !model.canUpdate($0) })
        model.send(.checkNow)
        try await eventually { !model.isBusy && scene.scans == 1 }
        #expect(scene.saved.inProgress == nil)
        #expect(scene.upgraded.isEmpty)
        #expect(scene.closed.isEmpty)
        #expect(model.message?.contains("requires approval") == true)
    }

    @Test func replacedOfferRequiresSelectionAndRejectsAnActionFromTheOldRow() async throws {
        let scene = try UpdateScenario()
        let (_, model) = scene.model()
        model.send(.checkNow)
        try await eventually { !model.isBusy && model.updateCount == 4 }
        let old = try #require(model.apps.first { $0.name == "Alpha" })
        guard case .homebrew(let cask) = old.route else {
            Issue.record("Fixture should have a Homebrew offer.")
            return
        }
        let replacement = InstalledApp(
            url: old.url, bundleID: old.bundleID, name: old.name, version: old.version, build: old.build,
            available: "1.2",
            route: .homebrew(CaskOffer(brew: cask.brew, token: cask.token, installed: cask.installed, release: "1.2"))
        )
        scene.replacement = replacement
        model.send(.checkNow)
        try await eventually { !model.isBusy && scene.scans == 2 }

        #expect(!model.isSelected(replacement))
        #expect(!model.canUpdate(old))
        model.send(.select(old, true))
        model.send(.install([old]))
        #expect(!model.isSelected(old))
        #expect(!model.isSelected(replacement))
        #expect(!model.isInstalling)
        #expect(scene.closed.isEmpty)
        #expect(scene.upgraded.isEmpty)
        model.send(.select(replacement, true))
        #expect(model.isSelected(replacement))
    }

    @Test func cannotQuitAnAppOrInstallUntilTheStartMarkerIsSaved() async throws {
        let scene = try UpdateScenario()
        let (_, model) = scene.model()
        model.send(.checkNow)
        try await eventually { !model.isBusy && model.updateCount == 4 }
        scene.failStartSave = true
        model.send(.install(model.selectedOffers))
        try await eventually { model.quitApproval != nil }
        let approval = try #require(model.quitApproval)
        model.send(.confirmQuit(approval.id, Set(approval.apps.map(\.id))))
        try await eventually { !model.isBusy }

        #expect(scene.closed.isEmpty)
        #expect(scene.upgraded.isEmpty)
        #expect(scene.saved.inProgress == nil)
        #expect(model.warning != nil)
        #expect(model.apps.allSatisfy { !model.canUpdate($0) })
    }

    @Test func failedCompletionWriteKeepsTheMarkerAndStopsTheBatch() async throws {
        let scene = try UpdateScenario()
        let (_, model) = scene.model()
        model.send(.checkNow)
        try await eventually { !model.isBusy && model.updateCount == 4 }
        scene.failFinishSave = true
        model.send(.install(model.selectedOffers))
        try await eventually { model.quitApproval != nil }
        let approval = try #require(model.quitApproval)
        model.send(.confirmQuit(approval.id, Set(approval.apps.map(\.id))))
        try await eventually { !model.isBusy }

        #expect(scene.upgraded == ["Alpha"])
        #expect(scene.saved.inProgress?.name == "Alpha")
        #expect(model.warning != nil)
        #expect(model.apps.allSatisfy { !model.canUpdate($0) })
        scene.failFinishSave = false
        let (_, reopened) = scene.model()
        reopened.send(.checkNow)
        try await eventually { !reopened.isBusy && scene.scans == 2 }
        #expect(scene.saved.inProgress == nil)
        #expect(scene.upgraded == ["Alpha"])
        #expect(reopened.message?.contains("requires approval") == true)
        #expect(reopened.apps.first { $0.name == "Alpha" }?.version == "1.1")
    }

    @Test func checkNowRetriesAnUnreadableRecordAndTheRuntimeCanRebindStorage() async throws {
        let scene = try UpdateScenario()
        scene.failLoad = true
        let (runtime, model) = scene.model()
        #expect(model.warning != nil)
        model.send(.checkNow)
        #expect(scene.scans == 0)

        scene.failLoad = false
        model.send(.checkNow)
        try await eventually { !model.isBusy && model.updateCount == 4 }
        #expect(model.warning == nil)
        #expect(scene.scans == 1)

        var rebound: AppUpdateRecord?
        runtime.start(load: { scene.saved }, save: { rebound = $0 }, automatic: false)
        model.send(.setCadence(.manual))
        #expect(rebound?.cadence == .manual)
        #expect(rebound?.apps.count == 4)
        #expect(scene.saved.cadence == .daily)
        #expect(model.cadence == .manual)

        var restored = scene.saved
        restored.inProgress = scene.offers[0]
        runtime.start(load: { restored }, save: { restored = $0 }, automatic: false)
        #expect(model.warning?.contains("interrupted") == true)
        #expect(model.selectedOffers.isEmpty)
        model.send(.setCadence(.manual))
        #expect(restored.inProgress == scene.offers[0])
    }

    @Test func skipsAnUncheckedAppEvenIfItClosesBeforeConfirmation() async throws {
        let scene = try UpdateScenario()
        let (_, model) = scene.model()
        model.send(.checkNow)
        try await eventually { !model.isBusy && model.updateCount == 4 }
        let alpha = try #require(model.apps.first { $0.name == "Alpha" })
        let charlie = try #require(model.apps.first { $0.name == "Charlie" })
        model.send(.install([alpha, charlie]))
        try await eventually { model.quitApproval != nil }
        let approval = try #require(model.quitApproval)
        scene.running.remove("Alpha")
        model.send(.confirmQuit(approval.id, []))
        try await eventually { !model.isBusy }
        #expect(scene.upgraded == ["Charlie"])
        guard case .skipped = model.results[alpha.id] else {
            Issue.record("Unchecked app did not receive a skipped outcome.")
            return
        }
    }

    @Test func storeRebindWaitsForTheCurrentInstallBeforeLoadingItsRecoveryRecord() async throws {
        let scene = try UpdateScenario()
        scene.pauseNextInstall = true
        let (runtime, model) = scene.model()
        model.send(.checkNow)
        try await eventually { !model.isBusy && model.updateCount == 4 }
        model.send(.install(model.selectedOffers))
        try await eventually { model.quitApproval != nil }
        let approval = try #require(model.quitApproval)
        model.send(.confirmQuit(approval.id, Set(approval.apps.map(\.id))))
        try await eventually { scene.resumeInstall != nil }
        let resume = try #require(scene.resumeInstall)
        var restored = AppUpdateRecord()
        restored.inProgress = scene.offers[3]
        restored.apps = scene.offers
        var loaded = false
        runtime.start(load: { loaded = true; return restored }, save: { restored = $0 }, automatic: false)
        #expect(!loaded)
        #expect(model.selectedOffers.isEmpty)
        resume.resume()
        try await eventually { loaded && !model.isInstalling }
        #expect(scene.upgraded == ["Alpha"])
        #expect(restored.inProgress == scene.offers[3])
        #expect(model.warning?.contains("Delta") == true)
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
    var replacement: InstalledApp?
    var failStartSave = false
    var failFinishSave = false
    var failLoad = false
    var offline = false
    var scans = 0
    var pauseNextInstall = false
    var resumeInstall: CheckedContinuation<Void, Never>?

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

    func model() -> (UpdateRuntime, AppUpdatesViewModel) {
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
        let runtime = UpdateRuntime(operations: operations, now: { self.now })
        let model = AppUpdatesViewModel(runtime: runtime)
        runtime.start(load: load, save: save, automatic: false)
        return (runtime, model)
    }

    private func load() throws -> AppUpdateRecord {
        if failLoad { throw ScenarioError.storage }
        return saved
    }

    private func scan() -> ScanResult {
        scans += 1
        let offered = offers.map { app in
            if let replacement, replacement.id == app.id { return replacement }
            return app
        }
        if offline {
            return ScanResult(apps: offered.map { $0.showsCurrent(version: $0.version, build: $0.build) },
                              warning: "Offline.")
        }
        return ScanResult(apps: offered.map { app in
            if case let .target(version, build) = inspectInstalledCopy(app) {
                return app.showsCurrent(version: version, build: build)
            }
            return app
        })
    }

    private func save(_ record: AppUpdateRecord) throws {
        if record.inProgress != nil, failStartSave { throw ScenarioError.storage }
        if record.inProgress == nil, saved.inProgress != nil, failFinishSave { throw ScenarioError.storage }
        saved = record
    }

    private func validate(_ app: InstalledApp) throws {
        if changedOffers.contains(app.id) { throw ScenarioError.changed }
    }

    private func install(_ app: InstalledApp) async throws {
        if pauseNextInstall {
            pauseNextInstall = false
            await withCheckedContinuation { resumeInstall = $0 }
            resumeInstall = nil
        }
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
        case changed, storage
        var errorDescription: String? {
            switch self {
            case .changed: "Selected release changed."
            case .storage: "Storage unavailable."
            }
        }
    }
}
