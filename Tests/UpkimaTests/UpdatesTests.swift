import AppUpdatesFeature
import Foundation
import Testing
@testable import Upkima

@MainActor
struct UpdatesTests {
    @Test func comparesNumericTagsWithInstalledVersion() throws {
        let update = try Updates.result(for: "v1.10.0", installed: "1.9.0")
        #expect(update.newer)
        #expect(update.status == "Upkima 1.10.0 is available.")
        for tag in ["1.2.0", "v1.1.9"] {
            let current = try Updates.result(for: tag, installed: "1.2.0")
            #expect(!current.newer)
            #expect(current.status == "Upkima 1.2.0 is up to date.")
        }
    }

    @Test func unbundledBuildDoesNotClaimToBeCurrent() throws {
        let result = try Updates.result(for: "v1.2.0", installed: nil)
        #expect(!result.newer)
        #expect(result.status == "Latest Upkima release: 1.2.0.")
    }

    @Test(arguments: ["", "v1.2", "1.2.0-beta", "v1.2.0\n", "2x0x0"])
    func rejectsUnexpectedTags(_ tag: String) {
        #expect(throws: URLError(.cannotParseResponse)) {
            try Updates.result(for: tag, installed: "1.2.0")
        }
    }

    @Test func updateRequiresAnIdleWorkspaceAndAManagedOffer() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppSession(directory: root, testing: true)
        await model.open()
        try #require(model.store != nil)
        func mustStayOpen() async {
            await model.requestUpdate(prepare: { _ in Issue.record("Unexpected Homebrew request") },
                                      quit: { Issue.record("Unexpected quit") })
        }

        model.updates.offer = .manual
        await mustStayOpen()
        model.updates.offer = .homebrew("1.3.0")
        model.work = "Moving files…"
        await mustStayOpen()
        #expect(model.work == "Moving files…")
        model.work = nil
        model.sheet = .editor(nil)
        await mustStayOpen()
        model.sheet = nil

        await model.requestUpdate(prepare: { _ in throw URLError(.notConnectedToInternet) },
                                  quit: { Issue.record("Quit after failed refresh") })
        #expect(model.notice?.error == true)
        #expect(!model.busy && model.pendingUpdate == nil)
        var didRequestQuit = false
        await model.requestUpdate(prepare: { version in
            #expect(version == "1.3.0")
            #expect(model.busy)
            await mustStayOpen()
        }, quit: {
            #expect(!model.busy)
            #expect(model.pendingUpdate == "1.3.0")
            didRequestQuit = true
        })
        #expect(didRequestQuit)
        await mustStayOpen()
        model.updates.stop()
        #expect(!model.updates.newer)
    }

    @Test func selfUpdateHonorsTheCommittedProtectedFolderList() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppSession(directory: root, testing: true)
        await model.open()
        var protected = model.config
        protected.protectedDirectoryPaths = [Bundle.main.bundleURL.path]
        try #require(model.save(protected))
        model.updates.offer = .homebrew("1.3.0")
        await model.requestUpdate(prepare: { _ in Issue.record("Prepared an update inside a protected folder") },
                                  quit: { Issue.record("Quit for an update inside a protected folder") })
        #expect(model.pendingUpdate == nil)
        #expect(model.notice?.text.contains("protected folder") == true)
    }

    @Test func approvedAppBatchBlocksRestartButLeavesFolderWorkAvailable() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppSession(directory: root, testing: true)
        await model.open()
        let deadline = ContinuousClock.now + .seconds(5)
        while model.appUpdates.isScanning && ContinuousClock.now < deadline { await Task.yield() }
        try #require(!model.appUpdates.selectedOffers.isEmpty)
        model.appUpdates.send(.install(model.appUpdates.selectedOffers))
        #expect(!model.canQuit)
        #expect(!model.busy)
        model.updates.offer = .homebrew("1.3.0")
        await model.requestUpdate(prepare: { _ in Issue.record("Unexpected self-update") },
                                  quit: { Issue.record("Quit during an update batch") })
        #expect(model.pendingUpdate == nil)
        while model.appUpdates.quitApproval == nil && ContinuousClock.now < deadline { await Task.yield() }
        let approval = try #require(model.appUpdates.quitApproval)
        model.appUpdates.send(.cancelPrompt(approval.id))
        #expect(model.canQuit)
        #expect(model.appUpdates.results.isEmpty)
    }

    @Test func recoveryStartingDuringPreparationPreventsSelfUpdate() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppSession(directory: root, testing: true)
        await model.open()
        try #require(model.store != nil)
        model.updates.offer = .homebrew("1.5.0")
        await model.requestUpdate(prepare: { _ in model.stopForRecovery("Storage write failed.") },
                                  quit: { Issue.record("Requested quit without saving the watcher state") })
        #expect(model.pendingUpdate == nil)
        #expect(model.failure != nil && model.work == nil)
    }
}
