import AppCleanerFeature
import Foundation
import InstalledApps
import Testing

@MainActor
struct AppCleanerViewModelTests {
    @Test func sameReviewKeepsUncheckedItemsAndChangingSelectionRevokesConfirmation() throws {
        let fixture = try CleanerFixture()
        let model = AppCleanerViewModel()
        let snapshot = InstalledAppsSnapshot(applications: [fixture.app])
        model.replaceInventory(snapshot)
        let review = try ApplicationDataProtection.review(fixture.app, in: snapshot, authorizedLibrary: fixture.library)
        model.setReview(review)
        let preference = try #require(review.candidates.first { $0.category == .preferences })
        let bundle = try #require(review.candidates.first { $0.category == .applicationBundle })
        #expect(model.selectedIDs.contains(preference.id))
        #expect(model.selectedIDs.contains(bundle.id))

        model.setSelected(preference, false)
        model.setReview(review)
        #expect(!model.selectedIDs.contains(preference.id))
        #expect(model.selectedIDs.contains(bundle.id))
        model.setConfirmation(managed: false, message: "Review exact items")
        let confirmation = try #require(model.confirmation)
        #expect(model.accepts(confirmation))
        model.setSelected(preference, true)
        #expect(!model.accepts(confirmation))
        #expect(model.confirmation == nil)
        model.setSelected(bundle, false)
        #expect(!model.canSubmit)
    }

    @Test func replacingCopyAndPersonalProtectionInvalidateAReview() throws {
        let fixture = try CleanerFixture()
        let model = AppCleanerViewModel()
        let snapshot = InstalledAppsSnapshot(applications: [fixture.app])
        model.replaceInventory(snapshot)
        let review = try ApplicationDataProtection.review(fixture.app, in: snapshot)
        model.setReview(review)
        var preferences = ApplicationCleanerPreferences()
        preferences.protectedBundleIDs.insert(fixture.app.bundleID)
        preferences.showProtectedApps = false
        model.applyPreferences(preferences, protectedDirectories: [])
        #expect(model.review == nil)
        #expect(model.visibleApps.isEmpty)
        #expect(model.protectionReason(for: fixture.app)?.contains("personally locked") == true)

        preferences.protectedBundleIDs = []
        model.applyPreferences(preferences, protectedDirectories: [])
        model.setReview(review)
        let changed = InstalledApplication(url: fixture.app.url, bundleID: fixture.app.bundleID,
                                           name: fixture.app.name, version: "2.0", build: "2",
                                           identity: fixture.app.identity, source: .manual, isUserControlledCopy: true)
        model.replaceInventory(InstalledAppsSnapshot(applications: [changed]))
        #expect(model.review == nil)
        #expect(model.confirmation == nil)
    }

    @Test func droppedCopiesAreQueuedOnceAndStartupModeIsIndependentOfSearch() throws {
        let fixture = try CleanerFixture()
        let model = AppCleanerViewModel()
        var preferences = ApplicationCleanerPreferences()
        preferences.startupMode = .dropZone
        model.applyPreferences(preferences, protectedDirectories: [])
        #expect(model.mode == .dropZone)
        model.replaceInventory(InstalledAppsSnapshot(applications: [fixture.app]))
        model.queueDrops([fixture.app.id, fixture.app.id, "/missing.app"])
        #expect(model.droppedPaths == [fixture.app.id])
        #expect(model.selectedApp?.id == fixture.app.id)
        model.search = "other"
        #expect(model.visibleApps.isEmpty)
        #expect(model.droppedPaths.count == 1)
        model.finishDroppedCopy(fixture.app.id)
        #expect(model.droppedPaths.isEmpty)
    }
}

private final class CleanerFixture {
    let root: URL
    let library: URL
    let app: InstalledApplication

    init() throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        self.root = root
        library = root.appending(component: "Library")
        let url = root.appending(path: "Applications/Fixture.app")
        let files = FileManager.default
        try files.createDirectory(at: url, withIntermediateDirectories: true)
        let id = "org.fixture.app"
        let preferences = library.appending(component: "Preferences")
        try files.createDirectory(at: preferences, withIntermediateDirectories: true)
        try Data("fixture preference".utf8).write(to: preferences.appending(component: id + ".plist"))
        let identity = try #require(ApplicationFileIdentity.read(at: url))
        app = InstalledApplication(url: url, bundleID: id, name: "Fixture", version: "1.0", build: "1",
                                   identity: identity, source: .manual, isUserControlledCopy: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }
}
