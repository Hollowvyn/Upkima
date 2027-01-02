import Foundation
import Testing
@testable import Upkima

@MainActor
struct FolderAlertTests {
    final class Spy {
        var allowed = true
        var requests = 0
        var messages: [FolderAlert] = []
        var saved: [Bool] = []
        @MainActor func alerts() -> FolderAlerts {
            FolderAlerts(enabled: false, service: .init(request: {
                self.requests += 1
                return self.allowed
            }, deliver: {
                guard self.allowed else { return false }
                self.messages.append($0)
                return true
            }, save: { self.saved.append($0) }), delay: .milliseconds(20))
        }
    }

    @Test func notificationOpensItsOwnFolderAndIgnoresStaleOrUnrelatedRoutes() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = AppSession(directory: root.appending(component: "Store"), testing: true)
        await session.open()
        defer { session.runtime?.shutdown() }
        for name in ["Chosen", "Current"] {
            let url = root.appending(component: name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            session.add(url)
        }
        let first = try #require(session.config.folders.first(where: { $0.title == "Chosen" }))
        let message = FolderAlert(folder: first.id, completed: 2)
        session.openAlert(message.identifier)
        #expect(session.selection == first.id && session.page == .activity)
        session.openAlert("app-updates")
        session.openAlert(FolderAlert(folder: UUID(), watch: .unavailable).identifier)
        #expect(session.selection == first.id && session.page == .activity)
        session.openAlert(FolderAlert(folder: first.id, watch: .stalled).identifier)
        #expect(session.selection == first.id && session.page == .rules)
    }

    @Test func noRequestOrDeliveryUntilOptInAndDenialStaysOff() async throws {
        let spy = Spy(), id = UUID()
        let alerts = spy.alerts()
        alerts.record(id, completed: 1, failed: 1)
        alerts.observe(id, problem: .disconnected)
        #expect(spy.requests == 0)
        spy.allowed = false
        await alerts.setEnabled(true)
        alerts.record(id, completed: 1, failed: 0)
        await alerts.waitForScheduledDelivery()
        #expect(!alerts.enabled && alerts.denied && spy.messages.isEmpty)
        #expect(spy.requests == 1 && spy.saved == [false])
    }

    @Test func mergesBurstsRoutesPrivatelyAndSuppressesUnchangedOutages() async throws {
        let spy = Spy(), id = UUID(), second = UUID()
        let alerts = spy.alerts()
        await alerts.setEnabled(true)
        for _ in 0..<100 { alerts.record(id, completed: 1, failed: 0) }
        alerts.record(id, completed: 0, failed: 2)
        alerts.observe(second, problem: .disconnected)
        await alerts.waitForScheduledDelivery()
        let summary = try #require(spy.messages.first { $0.folder == id })
        #expect(summary.body == "100 completed · 2 failed")
        #expect(FolderAlert.route(summary.identifier)?.0 == id)
        #expect(FolderAlert.route(summary.identifier)?.1 == true)
        let watch = try #require(spy.messages.first { $0.folder == second })
        #expect(FolderAlert.route(watch.identifier)?.1 == false)
        #expect(FolderAlert.route("app-updates") == nil)
        alerts.observe(second, problem: .disconnected)
        await alerts.waitForScheduledDelivery()
        #expect(spy.messages.count == 2)
        alerts.observe(second, problem: nil)
        alerts.observe(second, problem: .stalled)
        await alerts.waitForScheduledDelivery()
        #expect(spy.messages.count == 3 && spy.messages.last?.watch == .stalled)
        alerts.record(id, completed: 1, failed: 0)
        await alerts.setEnabled(false)
        await alerts.waitForScheduledDelivery()
        #expect(spy.messages.count == 3 && alerts.latest == nil)
    }

    @Test func restoredWatchClearsPendingAlertAndRevocationStopsDelivery() async throws {
        let spy = Spy(), id = UUID()
        let alerts = spy.alerts()
        await alerts.setEnabled(true)
        alerts.observe(id, problem: .unavailable)
        alerts.observe(id, problem: nil)
        await alerts.waitForScheduledDelivery()
        #expect(spy.messages.isEmpty)
        spy.allowed = false
        alerts.record(id, completed: 1, failed: 1)
        await alerts.waitForScheduledDelivery()
        #expect(alerts.denied && !alerts.enabled && spy.messages.isEmpty)
        #expect(spy.saved == [true, false])
    }
}
