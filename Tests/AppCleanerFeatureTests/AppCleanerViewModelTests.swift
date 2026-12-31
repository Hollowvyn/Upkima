import AppCleanerFeature
import Foundation
import InstalledApps
import Testing

@MainActor
struct AppCleanerViewModelTests {
    @Test func archiveSectionIsUnavailableWithoutAnExistingArchiveOrPendingOperation() {
        let model = AppCleanerViewModel()
        #expect(!model.archiveSectionAvailable)
        #expect(!model.availableModes.contains(.backups))
        model.mode = .backups
        model.replaceBackupCatalog(ApplicationBackupCatalog())
        #expect(!model.archiveSectionAvailable)
        #expect(!model.availableModes.contains(.backups))
        #expect(model.mode == .applications)
    }

    @Test func changingHealthAccessClearsDiagnosticSelectionsAndKeepsHealthIndependent() throws {
        let fixture = try CleanerFixture()
        let model = AppCleanerViewModel()
        model.selectHealthTarget(fixture.app)
        model.replaceHealthScan(ApplicationHealthScan(application: fixture.app))
        model.selectHealthTrashItems([fixture.app.url])
        model.ignoreHealthFinding("fixture-finding")
        #expect(model.mode == .health)
        #expect(model.healthScan != nil)
        #expect(model.ignoredHealthFindings == ["fixture-finding"])
        model.replaceHealthScope(ApplicationHealthScope())
        #expect(model.healthTarget?.id == fixture.app.id)
        #expect(model.healthScan == nil)
        #expect(model.selectedHealthTrashItems.isEmpty)
        #expect(model.ignoredHealthFindings.isEmpty)
        #expect(model.availableModes.contains(.health))
        #expect(!model.availableModes.contains(.backups))
    }

    @Test func duplicateReviewNeverInheritsPreviouslySelectedApplicationBundle() throws {
        let fixture = try CleanerFixture()
        let model = AppCleanerViewModel()
        let snapshot = InstalledAppsSnapshot(applications: [fixture.app])
        model.replaceInventory(snapshot)
        model.setReview(try ApplicationDataProtection.review(fixture.app, in: snapshot))
        #expect(model.selectedCandidates.contains(where: { $0.category == .applicationBundle }))
        model.setReview(try ApplicationDataProtection.review(fixture.app, in: snapshot, intent: .duplicate))
        #expect(model.mode == .duplicates)
        #expect(model.selectedIDs.isEmpty)
        #expect(!model.canSubmit)
    }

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

    @Test func withdrawingSmartDeleteProposalRevokesReviewAndConfirmation() throws {
        let fixture = try CleanerFixture()
        let model = AppCleanerViewModel()
        let files = FileManager.default
        let contents = fixture.app.url.appending(component: "Contents")
        let executable = contents.appending(path: "MacOS/Sample")
        try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListEncoder().encode(["CFBundleIdentifier": fixture.app.bundleID, "CFBundleName": fixture.app.name,
            "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0", "CFBundleExecutable": "Sample"])
            .write(to: contents.appending(component: "Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let target = InstalledApplication(url: fixture.app.url, bundleID: fixture.app.bundleID, name: fixture.app.name,
                                          version: "1.0", build: "1", identity: fixture.app.identity, executableURL: executable,
                                          source: .manual, isUserControlledCopy: true)
        let trash = fixture.root.appending(component: ".Trash")
        try files.createDirectory(at: trash, withIntermediateDirectories: true)
        let moved = trash.appending(component: target.url.lastPathComponent)
        let rootIdentity = try #require(ApplicationDataIdentity.read(at: trash))
        var tracker = SmartDeleteTracker(settlingInterval: 0)
        let start = Date()
        let installed = InstalledAppsSnapshot(applications: [target], discoveredAt: start)
        _ = tracker.observe(snapshot: installed, trash: [], trashComplete: true, eligibleIdentities: [], now: start)
        try files.moveItem(at: target.url, to: moved)
        let copy = try #require(SmartDeleteTrashCopy.inspect(url: moved, root: trash, rootIdentity: rootIdentity))
        let removed = InstalledAppsSnapshot(applications: [], discoveredAt: start)
        let eligible: Set<ApplicationFileIdentity> = [try #require(target.identity)]
        _ = tracker.observe(snapshot: removed, trash: [copy], trashComplete: true, eligibleIdentities: eligible, now: start)
        let proposal = try #require(tracker.observe(snapshot: removed, trash: [copy], trashComplete: true,
                                                     eligibleIdentities: eligible, now: start).proposals.first)
        var preferences = ApplicationCleanerPreferences()
        preferences.smartDeleteEnabled = true
        preferences.approvedTrashRoots = [trash]
        model.applyPreferences(preferences, protectedDirectories: [])
        model.replaceSmartDeleteProposals([proposal], monitoring: true, warning: nil)
        let review = try ApplicationDataProtection.review(target, in: removed, authorizedLibrary: fixture.library,
                                                           intent: .leftovers(.smartDelete(proposal)), now: start)
        model.setReview(review, proposal: proposal)
        #expect(model.mode == .leftovers)
        #expect(model.selectedCandidates.count == 1)
        #expect(model.canSubmit)
        model.setConfirmation(managed: false, message: "Confirm leftovers")
        let confirmation = try #require(model.confirmation)
        model.replaceSmartDeleteProposals([], monitoring: true, warning: nil)
        #expect(model.review == nil)
        #expect(model.confirmation == nil)
        #expect(!model.accepts(confirmation))
        #expect(!model.canSubmit)
    }

    @Test func componentFiltersAreIndependentAndRevokingLocationsClearsSelections() throws {
        let fixture = try CleanerFixture()
        let model = AppCleanerViewModel()
        let widgetRoot = fixture.library.appending(component: "Widgets")
        let paneRoot = fixture.library.appending(component: "PreferencePanes")
        let widgetURL = widgetRoot.appending(component: "Legacy Clock.wdgt")
        let paneURL = paneRoot.appending(component: "Fixture.prefPane")
        let files = FileManager.default
        try files.createDirectory(at: widgetURL, withIntermediateDirectories: true)
        try files.createDirectory(at: paneURL, withIntermediateDirectories: true)
        let widget = InstalledComponent(url: widgetURL, identity: ApplicationDataIdentity.read(at: widgetURL),
            bundleID: "org.fixture.clock", name: "Legacy Clock", version: "1", build: "1", format: .legacyWidget,
            location: .userStandalone, root: widgetRoot, rootIdentity: ApplicationDataIdentity.read(at: widgetRoot))
        let pane = InstalledComponent(url: paneURL, identity: ApplicationDataIdentity.read(at: paneURL),
            bundleID: "org.fixture.pane", name: "Fixture", version: "1", build: "1", format: .preferencePane,
            location: .userStandalone, root: paneRoot, rootIdentity: ApplicationDataIdentity.read(at: paneRoot))
        var preferences = ApplicationCleanerPreferences()
        preferences.approvedComponentRoots = [widgetRoot, paneRoot]
        model.applyPreferences(preferences, protectedDirectories: [])
        model.replaceComponents(InstalledComponentsSnapshot(components: [widget, pane]), directories: [])
        model.search = "different application search"
        model.componentFilter = .widgets
        #expect(model.visibleComponents.map(\.id) == [widget.id])
        model.componentFilter = .plugIns
        #expect(model.visibleComponents.map(\.id) == [pane.id])
        model.componentSearch = "legacy"
        #expect(model.visibleComponents.isEmpty)
        model.componentFilter = .all
        #expect(model.visibleComponents.map(\.id) == [widget.id])
        model.selectComponent(widget)
        #expect(model.selectedComponent?.id == widget.id)
        preferences.approvedComponentRoots = [paneRoot]
        model.applyPreferences(preferences, protectedDirectories: [])
        #expect(model.components.isEmpty)
        #expect(model.selectedComponent == nil)
        #expect(!model.hasScannedComponents)
        #expect(model.search == "different application search")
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
