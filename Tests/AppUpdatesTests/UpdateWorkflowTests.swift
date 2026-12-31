import Foundation
import InstalledApps
import MacAppUpdates
import Testing
@testable import AppUpdates
@testable import AppUpdatesFeature

@MainActor
struct UpdateWorkflowTests {
    @Test func updatesOnlyApprovedAppsEvenIfAnUncheckedAppCloses() async throws {
        let scene = try UpdateScenario()
        let (_, model) = scene.model()
        model.send(.checkNow)
        try await eventually { !model.isBusy && model.updateCount == 4 }

        model.send(.install(model.selectedOffers))
        try await eventually { model.quitApproval?.apps.count == 2 }
        #expect(scene.closed.isEmpty)
        let approval = try #require(model.quitApproval)
        let alpha = try #require(approval.apps.first { $0.name == "Alpha" })
        let bravo = try #require(approval.apps.first { $0.name == "Bravo" })
        scene.running.remove(bravo.name)
        model.send(.confirmQuit(approval.id, [alpha.id]))
        try await eventually { !model.isBusy }
        #expect(scene.upgraded == ["Alpha", "Charlie", "Delta"])
        #expect(model.selectedOffers.isEmpty)

        model.send(.install([bravo]))
        try await eventually { !model.isBusy }
        #expect(scene.upgraded == ["Alpha", "Charlie", "Delta", "Bravo"])
        #expect(scene.closed == ["Alpha"])
        #expect(scene.reopened == ["Alpha"])
        #expect(model.updateCount == 0)
    }

    @Test func conflictingRemovalBlocksUpdateBeforeQuittingOrInstalling() async throws {
        let scene = try UpdateScenario()
        let (_, model) = scene.model()
        model.send(.checkNow)
        try await eventually { !model.isBusy && model.updateCount == 4 }
        let alpha = try #require(model.apps.first { $0.name == "Alpha" })
        let ticket = try #require(await scene.registry.reserve(kind: .removal, url: alpha.url, bundleID: alpha.bundleID))

        model.send(.install([alpha]))
        try await eventually { model.quitApproval != nil }
        let prompt = try #require(model.quitApproval)
        model.send(.confirmQuit(prompt.id, [alpha.id]))
        try await eventually { !model.isBusy }
        #expect(scene.closed.isEmpty)
        #expect(scene.upgraded.isEmpty)
        #expect(model.results[alpha.id] == .skipped("Another application operation is in progress. Try again when it finishes."))
        #expect(await scene.registry.active()?.id == ticket)

        await scene.registry.release(ticket)
        model.send(.install([alpha]))
        try await eventually { model.quitApproval != nil }
        let secondPrompt = try #require(model.quitApproval)
        model.send(.confirmQuit(secondPrompt.id, [alpha.id]))
        try await eventually { !model.isBusy }
        #expect(scene.upgraded == ["Alpha"])
        #expect(await scene.registry.active() == nil)
    }

    @Test func wakeCatchesUpOnceAndPersistentNotificationsStayQuiet() async throws {
        let scene = try UpdateScenario()
        let (firstRuntime, first) = scene.model()
        firstRuntime.send(.checkIfDue)
        try await eventually { !first.isBusy && scene.scans == 1 }
        #expect(scene.notifications == [["Alpha", "Bravo", "Charlie", "Delta"]])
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
        #expect(!reopened.isBusy)
        reopened.send(.checkNow)
        try await eventually { !reopened.isBusy && scene.scans == 3 }
        #expect(scene.notifications.count == 1)
    }

    @Test func cleanupInvalidatesOffersAndRepeatsAnAlreadyRunningScan() async throws {
        let scene = try UpdateScenario()
        let (runtime, model) = scene.model()
        model.send(.checkNow)
        try await eventually { !model.isBusy && scene.scans == 1 }
        let offer = try #require(model.apps.first)
        #expect(runtime.canUpdate(offer))
        scene.pauseNextScan = true
        model.send(.checkNow)
        try await eventually { scene.resumeScan != nil }
        runtime.inventoryDidChange()
        #expect(!runtime.canUpdate(offer))
        #expect(model.warning?.contains("Installed applications changed") == true)
        scene.resumeScan?.resume()
        try await eventually { !model.isBusy && scene.scans == 3 }
        #expect(runtime.canUpdate(offer))
    }

    @Test func legacySavedOfferWithoutCopyIdentityRequiresFreshReview() async throws {
        let scene = try UpdateScenario()
        let (_, first) = scene.model()
        first.send(.checkNow)
        try await eventually { !first.isBusy && first.updateCount == 4 }
        let old = try #require(first.apps.first)
        let encoded = try JSONEncoder().encode(old)
        #expect(try JSONDecoder().decode(InstalledApp.self, from: encoded).copyIdentity == nil)

        let (runtime, reopened) = scene.model(requiresCopyIdentity: true)
        #expect(reopened.warning?.contains("verify the installed application copies") == true)
        #expect(!runtime.canUpdate(old))
        reopened.send(.install([old]))
        #expect(!reopened.isInstalling)
        #expect(scene.upgraded.isEmpty)
    }

    @Test func failedScanKeepsRowsVisibleAndPreventsApproval() async throws {
        let scene = try UpdateScenario()
        let (_, model) = scene.model()
        model.send(.checkNow)
        try await eventually { !model.isBusy && model.updateCount == 4 }
        let reviewed = model.selectedOffers
        try #require(!reviewed.isEmpty)
        let last = try #require(model.lastChecked)
        scene.offline = true
        scene.now.addTimeInterval(86_400)
        model.send(.checkNow)
        try await eventually { !model.isBusy && scene.scans == 2 }
        #expect(model.lastChecked == last)
        #expect(model.apps == reviewed)
        model.send(.install(reviewed))
        #expect(!model.isInstalling)
        let (_, reopened) = scene.model()
        #expect(reopened.apps == reviewed)
        #expect(reopened.warning != nil)
        reopened.send(.install(reviewed))
        #expect(!reopened.isInstalling)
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
        #expect(!model.isBusy)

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

        #expect(!model.selectedOffers.contains { $0.id == old.id })
        model.send(.select(replacement, true))
        model.send(.select(old, true))
        #expect(model.selectedOffers.contains(replacement))
        model.send(.install([old]))
        #expect(!model.isInstalling)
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

    @Test func failedCompletionWriteStopsTheBatchAndRequiresFreshApprovalAfterRestart() async throws {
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
        scene.failFinishSave = false
        let (_, reopened) = scene.model()
        #expect(reopened.selectedOffers.isEmpty)
        reopened.send(.install(Array(scene.offers.dropFirst())))
        #expect(!reopened.isInstalling)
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
        #expect(!model.isScanning)

        scene.failLoad = false
        model.send(.checkNow)
        try await eventually { !model.isBusy && model.updateCount == 4 }
        #expect(model.warning == nil)
        #expect(scene.scans == 1)

        var rebound = AppUpdateRecord()
        rebound.cadence = .weekly
        runtime.start(load: { rebound }, save: { rebound = $0 }, automatic: false)
        #expect(model.cadence == .weekly)
        model.send(.setCadence(.manual))
        #expect(rebound.cadence == .manual)
        #expect(scene.saved.cadence == .daily)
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
    let registry = ApplicationOperationRegistry()
    var replacement: InstalledApp?
    var failStartSave = false
    var failFinishSave = false
    var failLoad = false
    var offline = false
    var scans = 0
    var pauseNextScan = false
    var resumeScan: CheckedContinuation<Void, Never>?
    var pauseNextInstall = false
    var resumeInstall: CheckedContinuation<Void, Never>?

    init() throws {
        let dir = root
        offers = ["Alpha", "Bravo", "Charlie", "Delta"].map { name in
            InstalledApp(
                url: dir.appendingPathComponent("\(name).app"), bundleID: "test.appupdates.\(name)", name: name,
                version: "1.0", build: "10", available: "1.1",
                route: .homebrew(CaskOffer(brew: dir.appendingPathComponent("brew"), token: name.lowercased(),
                                           installed: "1.0", release: "1.1"))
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

    func model(requiresCopyIdentity: Bool = false) -> (UpdateRuntime, AppUpdatesViewModel) {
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
            requestNotifications: { true },
            reserveMutation: { app in
                await self.registry.reserve(kind: .update, url: app.url, bundleID: app.bundleID)
            },
            releaseMutation: { await self.registry.release($0) }
        )
        let runtime = UpdateRuntime(operations: operations, requiresCopyIdentity: requiresCopyIdentity, now: { self.now })
        let model = AppUpdatesViewModel(runtime: runtime)
        runtime.start(load: load, save: save, automatic: false)
        return (runtime, model)
    }

    private func load() throws -> AppUpdateRecord {
        if failLoad { throw ScenarioError.storage }
        return saved
    }

    private func scan() async -> ScanResult {
        scans += 1
        if pauseNextScan {
            pauseNextScan = false
            await withCheckedContinuation { resumeScan = $0 }
            resumeScan = nil
        }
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
