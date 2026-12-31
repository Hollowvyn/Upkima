import Foundation
import InstalledApps
import Testing

struct InstalledAppsInventoryTests {
    @Test func distinctCopiesRemainDistinctAcrossMajorVersionsAndRenames() async throws {
        let fixture = try InventoryFixture()
        let old = try fixture.install("OldApp", id: "test.example.app", version: "5")
        let new = try fixture.install("NewApp", id: "test.example.app", version: "6")
        let service = fixture.service()
        let first = try await service.refresh()
        #expect(!first.incomplete)
        #expect(first.applications.count == 2)
        let original = try #require(first.applications.first { $0.url.path == old.path })
        let replacement = try #require(first.applications.first { $0.url.path == new.path })
        #expect(original.identity != replacement.identity)
        #expect(original.bundleID == replacement.bundleID)
        #expect(original.knownSupportLocations == replacement.knownSupportLocations)

        let renamed = fixture.apps.appendingPathComponent("Retired.app")
        try FileManager.default.moveItem(at: old, to: renamed)
        let next = try await service.refresh()
        #expect(next.applications.first { $0.url.path == renamed.path }?.identity == original.identity)
        #expect(try await service.revalidate(original) == nil)
        #expect(try await service.revalidate(replacement) != nil)
    }

    @Test func replacementWithSamePathAndVersionNeverInheritsReviewedIdentity() async throws {
        let fixture = try InventoryFixture()
        let app = try fixture.install("Sample")
        let service = fixture.service()
        let reviewed = try #require(try await service.refresh().applications.first)
        let old = fixture.root.appendingPathComponent("Previous.app")
        try FileManager.default.moveItem(at: app, to: old)
        _ = try fixture.install("Sample")
        let current = try #require(try await service.refresh().applications.first)
        #expect(current.url == reviewed.url)
        #expect(current.bundleID == reviewed.bundleID)
        #expect(current.version == reviewed.version)
        #expect(current.identity != reviewed.identity)
        #expect(try await service.revalidate(reviewed) == nil)

        try FileManager.default.removeItem(at: app)
        try FileManager.default.createSymbolicLink(at: app, withDestinationURL: old)
        #expect(ApplicationFileIdentity.read(at: app) == nil)
        #expect(try await service.revalidate(reviewed) == nil)
    }

    @Test func canonicalTemporaryRootAndPhysicalSpellingFindTheSameCopyWithoutFollowingOtherAliases() async throws {
        let fixture = try InventoryFixture()
        let url = try fixture.install("Category/Sample")
        let canonical = try await fixture.service().refresh()
        #expect(!canonical.incomplete)
        let copy = try #require(canonical.applications.first)
        #expect(copy.url.path == url.path)

        // On macOS the temporary path can be enumerated as /private/var,
        // even when Foundation's canonical spelling is /var.
        if fixture.apps.path.hasPrefix("/var/") {
            let physical = URL(fileURLWithPath: "/private" + fixture.apps.path)
            let other = try await InstalledAppsService(roots: [physical], supportHome: fixture.root).refresh()
            #expect(!other.incomplete)
            #expect(other.applications.first?.url.path == copy.url.path)
            #expect(other.applications.first?.identity == copy.identity)
        }
        let redirected = fixture.root.appendingPathComponent("Redirected")
        try FileManager.default.createSymbolicLink(at: redirected, withDestinationURL: fixture.apps)
        let unsafe = try await InstalledAppsService(roots: [redirected], supportHome: fixture.root).refresh()
        #expect(unsafe.incomplete)
        #expect(unsafe.applications.isEmpty)
    }

    @Test func inaccessibleOrInvalidRootsCannotEstablishAbsence() async throws {
        let fixture = try InventoryFixture()
        _ = try fixture.install("Sample")
        let missing = fixture.root.appendingPathComponent("MissingLocation")
        let service = InstalledAppsService(roots: [fixture.apps, missing], supportHome: fixture.root)
        let inventory = try await service.refresh()
        #expect(inventory.incomplete)
        #expect(inventory.unreadableRoots.contains(missing))
        let app = try #require(inventory.applications.first)
        #expect(try await service.revalidate(app) == nil)

        let malformed = fixture.apps.appendingPathComponent("Unidentified.app")
        try FileManager.default.createDirectory(at: malformed, withIntermediateDirectories: true)
        let unreadableBundle = try await fixture.service().refresh()
        #expect(unreadableBundle.incomplete)
        #expect(unreadableBundle.applications.contains { !$0.metadataComplete })
    }

    @Test func aliasesOutsideApplicationRootsStillRequireIndependentDiscovery() async throws {
        let fixture = try InventoryFixture()
        let outside = try fixture.install("External", in: fixture.root)
        let alias = fixture.apps.appendingPathComponent("External.app")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: outside)

        let unresolved = try await fixture.service().refresh()
        #expect(unresolved.incomplete)
        #expect(unresolved.unreadableRoots.map(\.path) == [outside.path])
        #expect(unresolved.applications.isEmpty)

        let running = try await fixture.service(running: [
            RunningApplicationFact(processID: 1, bundleID: "test.example", url: outside)
        ]).refresh()
        #expect(!running.incomplete)
        #expect(running.applications.map(\.url.path) == [outside.path])
        #expect(running.applications.first?.location == .runningOutsideRoots)
    }

    @Test func runningCopiesAndHelpersProtectWithoutScanningTheirParentDirectories() async throws {
        let fixture = try InventoryFixture()
        let app = try fixture.install("Primary", id: "test.example.app")
        let helper = try fixture.install("Primary.app/Contents/Library/LoginItems/Helper", id: "test.example.helper")
        let outside = try fixture.install("Archive", in: fixture.root, id: "test.example.app")
        _ = try fixture.install("OtherPersonalBackup", in: fixture.root, id: "test.unrelated")
        try FileManager.default.createSymbolicLink(at: fixture.apps.appendingPathComponent("Alias.app"), withDestinationURL: app)

        let service = fixture.service(running: [
            RunningApplicationFact(processID: 11, bundleID: "test.example.helper", url: helper),
            RunningApplicationFact(processID: 12, bundleID: "test.example.app", url: outside)
        ])
        let inventory = try await service.refresh()
        #expect(!inventory.incomplete)
        #expect(inventory.applications.count == 2)
        #expect(inventory.applications.allSatisfy { $0.running })
        let primary = try #require(inventory.applications.first { $0.url.path == app.path })
        #expect(primary.helperBundleIDs.contains("test.example.helper"))
        let runningBackup = try #require(inventory.applications.first { $0.url.path == outside.path })
        #expect(runningBackup.location == .runningOutsideRoots)
        #expect(primary.knownSupportLocations.contains(fixture.root.appendingPathComponent("Library/Application Support/test.example.app")))
    }

    @Test func verifiedCaskPathAndReceiptAreIndependentOfDisplayName() async throws {
        let fixture = try InventoryFixture()
        let app = try fixture.install("Sample")
        let copy = try fixture.install("Backup/Sample")
        try fixture.link(app)
        let service = fixture.service(prefixes: [fixture.root], owns: { _, _, _, _ in true })
        let snapshot = try await service.refresh()
        let managed = try #require(snapshot.applications.first { $0.url.path == app.path })
        let backup = try #require(snapshot.applications.first { $0.url.path == copy.path })
        #expect(managed.source == .homebrew)
        #expect(managed.homebrewLinks.first?.verified == true)
        #expect(backup.source == .conflicting)
        #expect(backup.homebrewLinks.first?.verified == false)

        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("Caskroom/sample/.metadata/INSTALL_RECEIPT.json"))
        let changed = try await service.refresh()
        #expect(changed.applications.first { $0.url.path == app.path }?.source == .conflicting)
        #expect(try await service.revalidate(managed) == nil)
    }

    @Test func receiptWithoutInstallationLinkRemainsAmbiguousDuringExternalReplacement() async throws {
        let fixture = try InventoryFixture()
        let app = try fixture.install("Sample")
        try fixture.link(app, declareArtifact: true)
        let service = fixture.service(prefixes: [fixture.root], owns: { _, _, _, _ in true })
        let before = try #require(try await service.refresh().applications.first)
        #expect(before.source == .homebrew)

        let link = fixture.root.appendingPathComponent("Caskroom/sample/1.0/Sample.app")
        try FileManager.default.removeItem(at: link)
        let during = try #require(try await service.freshSnapshot().applications.first)
        #expect(during.source == .conflicting)
        #expect(during.homebrewLinks.count == 1)
        #expect(during.homebrewLinks.first?.hasReceipt == true)
        #expect(during.homebrewLinks.first?.verified == false)
        #expect(during.homebrewLinks.first?.isSymbolicLink == false)
        #expect(try await service.revalidate(before) == nil)

        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app)
        let after = try #require(try await service.refresh().applications.first)
        #expect(after.source == .homebrew)
        #expect(after.identity == before.identity)
    }

    @Test func ownershipEvidenceDistinguishesUserControlledAndManagedCopies() async throws {
        let fixture = try InventoryFixture()
        let manual = try fixture.install("Manual", id: "test.manual")
        let vendor = try fixture.install("Vendor", id: "test.vendor", feed: true)
        let store = try fixture.install("Store", id: "test.store", store: true)
        let backupRoot = fixture.root.appendingPathComponent("Backups")
        let backup = try fixture.install("Backup", in: backupRoot, id: "test.manual")
        let service = fixture.service()
        await service.setAdditionalRoots([backupRoot])
        let snapshot = try await service.refresh()
        let copies = Dictionary(uniqueKeysWithValues: snapshot.applications.map { ($0.url.path, $0) })
        #expect(copies[manual.path]?.source == .manual)
        #expect(copies[manual.path]?.isUserControlledCopy == true)
        #expect(copies[vendor.path]?.source == .vendorUpdater)
        #expect(copies[vendor.path]?.isUserControlledCopy == true)
        #expect(copies[store.path]?.source == .appStore)
        #expect(copies[backup.path]?.source == .unknown)
        #expect(copies[backup.path]?.isUserControlledCopy == false)

        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("ForeignHomebrew"), withIntermediateDirectories: true)
        let invalidCaskroom = fixture.root.appendingPathComponent("ForeignHomebrew/Caskroom")
        try Data().write(to: invalidCaskroom)
        let incomplete = try await fixture.service(prefixes: [invalidCaskroom.deletingLastPathComponent()]).refresh()
        #expect(incomplete.incomplete)
        #expect(incomplete.applications.first { $0.url.path == manual.path }?.source == .unknown)
    }

    @Test func multiDropApprovesOnlyExactAppsAndKeepsBackupAndUnknownLocationsProtected() async throws {
        let fixture = try InventoryFixture()
        let standard = try fixture.install("Primary", id: "test.primary")
        let downloads = fixture.root.appendingPathComponent("Downloads")
        let manual = try fixture.install("Manual", in: downloads, id: "test.manual")
        let helper = try fixture.install("Manual.app/Contents/Library/LoginItems/Helper", in: downloads, id: "test.helper")
        let sibling = try fixture.install("Unrelated", in: downloads, id: "test.unrelated")
        let backup = try fixture.install("Backup", in: fixture.root.appendingPathComponent("Documents/Backup"), id: "test.manual")
        let alias = downloads.appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: manual)
        let invalid = downloads.appendingPathComponent("Invalid.app")
        try FileManager.default.createDirectory(at: invalid, withIntermediateDirectories: false)
        let text = downloads.appendingPathComponent("Notes.txt")
        try Data().write(to: text)

        let service = fixture.service()
        let first = try await service.refresh()
        #expect(first.applications.count == 1)
        let approval = await service.approveDroppedApplications([manual, manual, backup, standard, helper, alias, invalid, text])
        #expect(Set(approval.accepted.map(\.path)) == [manual.path, backup.path, standard.path])
        #expect(Set(approval.rejected.map(\.path)) == [helper.path, alias.path, invalid.path, text.path])
        #expect(await service.cachedSnapshot() == nil)
        let snapshot = try await service.refresh()
        #expect(!snapshot.incomplete)
        #expect(snapshot.applications.count == 3)
        #expect(!snapshot.applications.contains { $0.url.path == sibling.path || $0.url.path == helper.path })
        let copies = Dictionary(uniqueKeysWithValues: snapshot.applications.map { ($0.url.path, $0) })
        #expect(copies[standard.path]?.location == .applicationRoot)
        #expect(copies[manual.path]?.location == .approvedDrop)
        #expect(copies[manual.path]?.source == .manual)
        #expect(copies[manual.path]?.isUserControlledCopy == true)
        #expect(copies[backup.path]?.location == .approvedDrop)
        #expect(copies[backup.path]?.source == .unknown)
        #expect(copies[backup.path]?.isUserControlledCopy == false)
    }

    @Test func exactDropIdentityDoesNotAuthorizeReplacementAndConfirmedAbsenceIsComplete() async throws {
        let fixture = try InventoryFixture()
        let app = try fixture.install("Dropped", in: fixture.root.appendingPathComponent("Downloads"))
        let service = fixture.service()
        let approval = await service.approveDroppedApplications([app])
        #expect(approval.accepted.count == 1)
        let before = try #require(try await service.refresh().applications.first)
        let old = fixture.root.appendingPathComponent("Original.app")
        try FileManager.default.moveItem(at: app, to: old)
        let absent = try await service.freshSnapshot()
        #expect(!absent.incomplete)
        #expect(absent.applications.isEmpty)
        try FileManager.default.copyItem(at: old, to: app)
        let replaced = try await service.freshSnapshot()
        #expect(replaced.incomplete)
        #expect(replaced.applications.isEmpty)
        #expect(try await service.revalidate(before) == nil)

        _ = await service.approveDroppedApplications([app])
        let reviewed = try await service.refresh()
        #expect(!reviewed.incomplete)
        #expect(reviewed.applications.first?.identity != before.identity)
    }

    @Test func dropInsideRepositoryIsReviewOnlyAndParentRedirectionInvalidatesApproval() async throws {
        let fixture = try InventoryFixture()
        let downloads = fixture.root.appendingPathComponent("Downloads")
        let app = try fixture.install("Sample", in: downloads)
        try Data("synthetic repository".utf8).write(to: downloads.appendingPathComponent(".git"))
        let service = fixture.service()
        _ = await service.approveDroppedApplications([app])
        let scan = try await service.refresh()
        #expect(!scan.incomplete)
        #expect(scan.applications.first?.source == .unknown)
        #expect(scan.applications.first?.isUserControlledCopy == false)
        let redirected = fixture.root.appendingPathComponent("MovedDownloads")
        try FileManager.default.moveItem(at: downloads, to: redirected)
        try FileManager.default.createSymbolicLink(at: downloads, withDestinationURL: redirected)
        let after = try await service.freshSnapshot()
        #expect(after.incomplete)
        #expect(after.applications.isEmpty)
    }

    @Test func additionalApprovedRootsAndRefreshesUseOneLocalInventory() async throws {
        let fixture = try InventoryFixture()
        _ = try fixture.install("Primary")
        let backups = fixture.root.appendingPathComponent("Backups")
        let backup = try fixture.install("Previous", in: backups)
        let calls = ScanCalls()
        let service = InstalledAppsService(roots: [fixture.apps], supportHome: fixture.root,
                                           runningApplications: { await calls.load() })
        async let first = service.refresh()
        async let second = service.refresh()
        let (a, b) = try await (first, second)
        #expect(a.discoveredAt == b.discoveredAt)
        #expect(a.applications.count == 1)
        #expect(await calls.count == 1)
        #expect(await service.cachedSnapshot()?.discoveredAt == a.discoveredAt)

        await service.setAdditionalRoots([backups])
        #expect(await service.cachedSnapshot() == nil)
        let updated = try await service.refresh()
        #expect(updated.applications.count == 2)
        #expect(updated.applications.first { $0.url.path == backup.path }?.location == .additional)
        #expect(await calls.count == 2)
        _ = try await service.freshSnapshot()
        #expect(await calls.count == 3)
    }
}

private actor ScanCalls {
    var count = 0

    func load() async -> [RunningApplicationFact] {
        count += 1
        try? await Task.sleep(for: .milliseconds(100))
        return []
    }
}

private final class InventoryFixture {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    var apps: URL { root.appendingPathComponent("Applications") }

    init() throws {
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func install(_ name: String, in parent: URL? = nil, id: String = "test.sample", version: String = "1.0",
                 feed: Bool = false, store: Bool = false) throws -> URL {
        let app = (parent ?? apps).appendingPathComponent(name + ".app")
        let executable = app.appendingPathComponent("Contents/MacOS/Test")
        let files = FileManager.default
        try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: executable)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        var info = [
            "CFBundleIdentifier": id, "CFBundleShortVersionString": version,
            "CFBundleVersion": "1", "CFBundleExecutable": "Test"
        ]
        if feed { info["SUFeedURL"] = "https://example.invalid/updates" }
        if store {
            let receipt = app.appendingPathComponent("Contents/_MASReceipt/receipt")
            try files.createDirectory(at: receipt.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: receipt)
        }
        try PropertyListEncoder().encode(info).write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }

    func link(_ app: URL, declareArtifact: Bool = false) throws {
        let room = root.appendingPathComponent("Caskroom/sample")
        let receipt = room.appendingPathComponent(".metadata/INSTALL_RECEIPT.json")
        let link = room.appendingPathComponent("1.0/\(app.lastPathComponent)")
        let files = FileManager.default
        try files.createDirectory(at: receipt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        var metadata: [String: Any] = ["source": ["tap": "homebrew/cask", "version": "1.0"]]
        if declareArtifact {
            metadata["uninstall_artifacts"] = [["app": [app.lastPathComponent], "target": app.path]]
        }
        try JSONSerialization.data(withJSONObject: metadata).write(to: receipt)
        try files.createSymbolicLink(at: link, withDestinationURL: app)
    }

    func service(
        prefixes: [URL] = [], running: [RunningApplicationFact] = [],
        owns: @escaping InstalledAppsService.VerifyOwnership = { _, _, _, _ in false }
    ) -> InstalledAppsService {
        InstalledAppsService(roots: [apps], prefixes: prefixes, supportHome: root,
                             runningApplications: { running }, owns: owns)
    }
}
