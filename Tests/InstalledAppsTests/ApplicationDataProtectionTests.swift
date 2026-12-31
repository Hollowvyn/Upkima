import Foundation
import InstalledApps
import Testing

private final class ApplicationDataFixture {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    var library: URL { root.appendingPathComponent("Library", isDirectory: true) }
    var applications: URL { root.appendingPathComponent("Applications", isDirectory: true) }
    var trash: URL { root.appendingPathComponent(".Trash", isDirectory: true) }
    private let fm = FileManager.default

    init() throws {
        for url in [library, applications, trash] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    deinit { try? fm.removeItem(at: root) }

    func app(_ name: String, id: String, version: String = "1.0", source: InstallationSource = .manual,
             running: Bool = false, helpers: Set<String> = [], groups: Set<String> = [],
             claims: Set<URL> = [], team: String? = nil) throws -> InstalledApplication {
        let url = applications.appendingPathComponent(name + ".app", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        let identity = try #require(ApplicationFileIdentity.read(at: url))
        return InstalledApplication(url: url, bundleID: id, name: name, version: version, build: "1",
                                    identity: identity,
                                    signingTeam: team, helperBundleIDs: helpers, appGroups: groups,
                                    knownSupportLocations: claims, source: source, isUserControlledCopy: true, running: running)
    }

    func directory(_ location: String, _ name: String) throws -> URL {
        let url = library.appendingPathComponent(location, isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func file(_ location: String, _ name: String, bytes: Data = Data([4, 2])) throws -> URL {
        let url = library.appendingPathComponent(location, isDirectory: true).appendingPathComponent(name)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
        return url
    }

    func removeToTrash(_ app: InstalledApplication) throws -> URL {
        let destination = trash.appendingPathComponent(app.url.lastPathComponent, isDirectory: true)
        try fm.moveItem(at: app.url, to: destination)
        return destination
    }

    func review(_ app: InstalledApplication, current: [InstalledApplication],
                intent: ApplicationDataIntent = .uninstall) throws -> ApplicationDataReview {
        try ApplicationDataProtection.review(app, in: InstalledAppsSnapshot(applications: current),
                                              authorizedLibrary: library, intent: intent)
    }
}

private extension ApplicationDataReview {
    func candidate(_ url: URL) throws -> ApplicationDataCandidate {
        try #require(candidates.first { $0.url.path == url.path })
    }
}

@Suite struct ApplicationDataProtectionTests {
    @Test func noAlfredStyleRegressionWhenNewMajorVersionUsesOldSupportData() throws {
        let f = try ApplicationDataFixture()
        let support = try f.directory("Application Support", "Launcher")
        let database = support.appendingPathComponent("launchers.sqlite")
        let activeEntries = Data([1, 7, 4, 2])
        try activeEntries.write(to: database)
        let preferences = try f.file("Preferences", "com.example.launcher5.plist")
        let old = try f.app("Launcher 5", id: "com.example.launcher5", version: "5.0",
                            source: .manual, claims: [support, preferences])
        let replacement = try f.app("Launcher 6", id: "com.example.launcher6", version: "6.0",
                                    source: .homebrew, running: true, claims: [support, preferences])
        let removed = try f.removeToTrash(old)
        let review = try f.review(old, current: [replacement], intent: .leftovers(.movedToTrash(removed)))
        #expect(review.relatedCopies.map(\.url) == [replacement.url])
        for url in [support, preferences] {
            let candidate = try review.candidate(url)
            #expect(candidate.availability == .protected)
            #expect(!candidate.recommendedSelection)
            #expect(candidate.protectionReason?.contains("running") == true)
        }
        #expect(review.recommendedSelection.isEmpty)
        #expect(try Data(contentsOf: database) == activeEntries)
        #expect(FileManager.default.fileExists(atPath: preferences.path))
        #expect(FileManager.default.fileExists(atPath: replacement.url.path))
    }

    @Test func duplicateCopyRemovalDoesNotOwnSharedPreferences() throws {
        let f = try ApplicationDataFixture()
        let first = try f.app("Editor", id: "com.example.editor")
        let second = try f.app("Editor Backup", id: first.bundleID)
        let preferences = try f.file("Preferences", first.bundleID + ".plist")
        let review = try f.review(first, current: [first, second])
        let bundle = try review.candidate(first.url)
        #expect(bundle.canSelect)
        #expect(bundle.identity?.file == first.identity)
        #expect(try review.candidate(preferences).availability == .protected)
        #expect(!review.recommendedSelection.contains(preferences.path))
        let duplicates = try f.review(first, current: [first, second], intent: .duplicate)
        #expect(duplicates.recommendedSelection.isEmpty)
        #expect(try duplicates.candidate(preferences).availability == .protected)
    }

    @Test func vendorDirectoryAndGroupContainerRemainProtected() throws {
        let f = try ApplicationDataFixture()
        let shared = try f.directory("Application Support", "vendor")
        let group = try f.directory("Group Containers", "TEAM.com.vendor.shared")
        let preferences = try f.file("Preferences", "com.vendor.editor.plist")
        let first = try f.app("Editor", id: "com.vendor.editor", groups: [group.lastPathComponent], team: "TEAM")
        let other = try f.app("Player", id: "com.vendor.player", groups: [group.lastPathComponent], team: "TEAM")
        let review = try f.review(first, current: [first, other])
        #expect(review.relatedCopies.count == 1)
        #expect(try review.candidate(shared).availability == .protected)
        #expect(try review.candidate(group).availability == .protected)
        #expect(try review.candidate(preferences).availability == .protected)
        let finalCopyReview = try f.review(first, current: [first])
        #expect(try finalCopyReview.candidate(shared).availability == .reviewOnly)
        #expect(try finalCopyReview.candidate(group).availability == .protected)
    }

    @Test func onlyExactScopedDataIsSelectedDuringExplicitFinalUninstall() throws {
        let f = try ApplicationDataFixture()
        let app = try f.app("Sketch", id: "com.example.sketch", version: "3.1", helpers: ["com.example.sketch.helper"])
        let settings = try f.file("Preferences", app.bundleID + ".plist")
        let cache = try f.directory("Caches", app.bundleID)
        let helper = try f.file("Preferences", "com.example.sketch.helper.plist")
        let named = try f.directory("Application Support", "Sketch")
        let versionSpecific = try f.directory("Application Support", "Sketch 3")
        let unrelated = try f.directory("Application Support", "A different Sketch project")
        let documentContainer = try f.directory("Containers", app.bundleID)
        try Data([1]).write(to: documentContainer.appendingPathComponent("My project.pdf"))
        let agent = try f.file("LaunchAgents", app.bundleID + ".plist")
        let review = try f.review(app, current: [app])
        #expect(review.complete)
        #expect(review.recommendedSelection == [app.url.path, settings.path, cache.path, helper.path])
        #expect(try review.candidate(settings).size == 2)
        #expect(try review.candidate(cache).size == nil)
        #expect(try review.candidate(named).availability == .reviewOnly)
        #expect(try review.candidate(versionSpecific).evidence.contains(.versionSpecificName))
        #expect(!review.candidates.contains(where: { $0.url.path == unrelated.path }))
        #expect(try review.candidate(documentContainer).availability == .protected)
        #expect(try review.candidate(agent).availability == .protected)
    }

    @Test func incompleteAndStaleInventoryNeverConfirmsOrphanData() throws {
        let f = try ApplicationDataFixture()
        let app = try f.app("Editor", id: "com.example.editor")
        let preferences = try f.file("Preferences", app.bundleID + ".plist")
        let removed = try f.removeToTrash(app)
        let incomplete = InstalledAppsSnapshot(applications: [], incomplete: true,
                                               unreadableRoots: [f.root.appendingPathComponent("Unavailable")])
        let review = try ApplicationDataProtection.review(app, in: incomplete, authorizedLibrary: f.library,
                                                           intent: .leftovers(.movedToTrash(removed)))
        #expect(!review.complete)
        #expect(try review.candidate(preferences).availability == .protected)
        #expect(review.recommendedSelection.isEmpty)
        let stale = InstalledAppsSnapshot(applications: [], discoveredAt: Date().addingTimeInterval(-120))
        let staleReview = try ApplicationDataProtection.review(app, in: stale, authorizedLibrary: f.library,
                                                                intent: .leftovers(.movedToTrash(removed)))
        #expect(!staleReview.complete)
        #expect(try staleReview.candidate(preferences).availability == .protected)
    }

    @Test func runningHelpersOpenPathsAndConcurrentOperationsProtectData() throws {
        let f = try ApplicationDataFixture()
        let app = try f.app("Editor", id: "com.example.editor", helpers: ["com.example.helper"])
        let support = try f.directory("Application Support", app.bundleID)
        let database = support.appendingPathComponent("active.sqlite")
        try Data([0]).write(to: database)
        let helperRunning = InstalledAppsSnapshot(applications: [app], runningApplications: [
            RunningApplicationFact(processID: 123, bundleID: "com.example.helper")
        ])
        let runningReview = try ApplicationDataProtection.review(app, in: helperRunning, authorizedLibrary: f.library)
        #expect(try runningReview.candidate(support).availability == .protected)
        #expect(try runningReview.candidate(app.url).availability == .protected)
        let snapshot = InstalledAppsSnapshot(applications: [app])
        let openReview = try ApplicationDataProtection.review(app, in: snapshot, authorizedLibrary: f.library,
                                                               openPaths: [database])
        #expect(try openReview.candidate(support).availability == .protected)
        let conflicting = try ApplicationDataProtection.review(app, in: snapshot, authorizedLibrary: f.library,
                                                                activeApplicationPaths: [app.url])
        #expect(!conflicting.complete)
        #expect(try conflicting.candidate(support).availability == .protected)
    }

    @Test func reviewedIdentityRejectsReplacedSymlinkAndChangedDescendant() throws {
        let f = try ApplicationDataFixture()
        let app = try f.app("Editor", id: "com.example.editor")
        let support = try f.directory("Application Support", app.bundleID)
        let database = support.appendingPathComponent("active.sqlite")
        let original = Data([4, 2])
        try original.write(to: database)
        let review = try f.review(app, current: [app])
        let candidate = try review.candidate(support)
        #expect(candidate.canSelect)
        #expect(throws: ApplicationDataProtectionError.self) {
            try ApplicationDataProtection.revalidate(candidate, from: review,
                                                      in: InstalledAppsSnapshot(applications: [app]))
        }
        let removed = try f.removeToTrash(app)
        let after = InstalledAppsSnapshot(applications: [])
        let proof = ApplicationRemovalEvidence.movedToTrash(removed)
        #expect(try ApplicationDataProtection.revalidate(candidate, from: review, in: after,
                                                          afterRemoval: proof).identity == candidate.identity)
        try Data([3, 7, 9]).write(to: database)
        #expect(throws: ApplicationDataProtectionError.self) {
            try ApplicationDataProtection.revalidate(candidate, from: review, in: after, afterRemoval: proof)
        }
        let parked = f.root.appendingPathComponent("Original support", isDirectory: true)
        try FileManager.default.moveItem(at: support, to: parked)
        try FileManager.default.createSymbolicLink(at: support, withDestinationURL: parked)
        #expect(throws: ApplicationDataProtectionError.self) {
            try ApplicationDataProtection.revalidate(candidate, from: review, in: after, afterRemoval: proof)
        }
        #expect(try Data(contentsOf: parked.appendingPathComponent(database.lastPathComponent)) == Data([3, 7, 9]))
    }

    @Test func restoredApplicationInvalidatesRemovalReviewAndClaimsCannotEscapeLibrary() throws {
        let f = try ApplicationDataFixture()
        let outside = f.root.appendingPathComponent("User database.sqlite")
        try Data([8]).write(to: outside)
        let app = try f.app("Editor", id: "com.example.editor", claims: [outside])
        let preferences = try f.file("Preferences", app.bundleID + ".plist")
        let removed = try f.removeToTrash(app)
        let review = try f.review(app, current: [], intent: .leftovers(.movedToTrash(removed)))
        let candidate = try review.candidate(preferences)
        #expect(candidate.canSelect)
        #expect(!candidate.recommendedSelection)
        #expect(!review.candidates.contains(where: { $0.url.path == outside.path }))
        try FileManager.default.moveItem(at: removed, to: app.url)
        #expect(throws: ApplicationDataProtectionError.self) {
            try ApplicationDataProtection.revalidate(candidate, from: review,
                                                      in: InstalledAppsSnapshot(applications: [app]))
        }
        #expect(try Data(contentsOf: outside) == Data([8]))
    }
    @Test func userDesignatedProtectionIncludesAncestorsAndInvalidatesAReview() throws {
        let f = try ApplicationDataFixture()
        let app = try f.app("Editor", id: "com.example.editor")
        let support = try f.directory("Application Support", app.bundleID)
        let subfolder = support.appendingPathComponent("Keep", isDirectory: true)
        try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: false)
        let snapshot = InstalledAppsSnapshot(applications: [app])
        let protected = try ApplicationDataProtection.review(app, in: snapshot, authorizedLibrary: f.library,
                                                              userProtectedDirectories: [subfolder.path, app.url.path])
        #expect(try protected.candidate(support).availability == .protected)
        #expect(try protected.candidate(app.url).availability == .protected)
        let before = try f.review(app, current: [app])
        let candidate = try before.candidate(support)
        #expect(candidate.canSelect)
        let removed = try f.removeToTrash(app)
        #expect(throws: ApplicationDataProtectionError.self) {
            try ApplicationDataProtection.revalidate(candidate, from: before, in: InstalledAppsSnapshot(applications: []),
                                                      afterRemoval: .movedToTrash(removed),
                                                      userProtectedDirectories: [subfolder.path])
        }
    }

    @Test func replacingAuthorizedLibraryInvalidatesEvenAnUnchangedChildDirectory() throws {
        let f = try ApplicationDataFixture()
        let app = try f.app("Editor", id: "com.example.editor")
        let preferences = try f.file("Preferences", app.bundleID + ".plist")
        let review = try f.review(app, current: [app])
        let candidate = try review.candidate(preferences)
        let oldLibrary = f.root.appendingPathComponent("Old Library", isDirectory: true)
        try FileManager.default.moveItem(at: f.library, to: oldLibrary)
        try FileManager.default.createDirectory(at: f.library, withIntermediateDirectories: false)
        try FileManager.default.moveItem(at: oldLibrary.appendingPathComponent("Preferences"),
                                         to: f.library.appendingPathComponent("Preferences"))
        #expect(ApplicationDataIdentity.read(at: preferences)?.file == candidate.identity?.file)
        let removed = try f.removeToTrash(app)
        #expect(throws: ApplicationDataProtectionError.self) {
            try ApplicationDataProtection.revalidate(candidate, from: review, in: InstalledAppsSnapshot(applications: []),
                                                      afterRemoval: .movedToTrash(removed))
        }
    }

    @Test func anotherCopyAtTheSamePathMustBeReassessedBeforeRemovingADuplicate() throws {
        let f = try ApplicationDataFixture()
        let app = try f.app("Editor", id: "com.example.editor")
        let other = try f.app("Editor Backup", id: app.bundleID)
        let review = try f.review(app, current: [app, other], intent: .duplicate)
        let candidate = try review.candidate(app.url)
        #expect(candidate.canSelect)
        _ = try f.removeToTrash(other)
        let replacement = try f.app("Editor Backup", id: app.bundleID)
        #expect(replacement.url == other.url)
        #expect(replacement.identity != other.identity)
        #expect(throws: ApplicationDataProtectionError.self) {
            try ApplicationDataProtection.revalidate(candidate, from: review, in: InstalledAppsSnapshot(applications: [app, replacement]))
        }
    }

}
