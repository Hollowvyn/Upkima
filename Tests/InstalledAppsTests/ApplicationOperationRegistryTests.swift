import Foundation
import InstalledApps
import Testing

struct ApplicationOperationRegistryTests {
    @Test func conflictingOperationsRequireCurrentReservationToFinish() async throws {
        let registry = ApplicationOperationRegistry()
        let copy = URL(fileURLWithPath: "/Applications/Example.app")
        let ticket = try #require(await registry.reserve(kind: .update, url: copy, bundleID: "test.example"))
        #expect(await registry.reserve(kind: .removal, url: copy, bundleID: "test.example") == nil)
        await registry.release(UUID())
        #expect(await registry.active()?.id == ticket)
        await registry.release(ticket)
        let removal = try #require(await registry.reserve(kind: .removal, url: copy, bundleID: "test.example"))
        #expect(removal != ticket)
        await registry.release(ticket)
        #expect(await registry.active()?.id == removal)
        await registry.release(removal)
        #expect(await registry.active() == nil)
    }
}
