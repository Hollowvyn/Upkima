import AppUpdates
import Foundation
import InstalledApps
import Testing
@testable import MacAppUpdates

struct DiscoveryTests {
    @Test func matchesTheRealCopyAndPreservesItsCustomFolder() async throws {
        let fixture = try DiscoveryFixture()
        let url = try fixture.install("Music Production/Melodics", version: "5.0.2168")
        try fixture.link(url, installed: "5.0.2168,67EA81FB-B664-4A54-8E23-E536FF993E35")
        let release = "5.1.24,34186C89-6B91-49BA-AB58-EBB43B7A0405"
        let catalog = fixture.entry("Melodics", version: release)
        let result = try await fixture.scan([catalog])
        #expect(result.warning == nil)
        let app = try #require(result.apps.first)
        #expect(app.url.path == url.path)
        #expect(app.available == "5.1.24")
        #expect(!app.isMajor)
        guard case let .homebrew(offer) = app.route else {
            Issue.record("The managed app should be eligible.")
            return
        }
        #expect(offer.release == release)
        #expect(offer.token == "sample")
        #expect(inspectInstalledCopy(app) == .original)
        try fixture.install("Music Production/Melodics", version: "5.1.24", build: "104")
        #expect(inspectInstalledCopy(app) == .target(version: "5.1.24", build: "104"))
        try fixture.install("Music Production/Melodics", id: "com.someone.else", version: "5.1.24")
        #expect(inspectInstalledCopy(app) == .changed)
    }

    @Test func sameVersionReplacementInvalidatesAnUpdateReview() async throws {
        let fixture = try DiscoveryFixture()
        let url = try fixture.install("Sample")
        try fixture.link(url)
        let result = try await fixture.scan([fixture.entry("Sample")])
        let reviewed = try #require(result.apps.first)
        #expect(reviewed.copyIdentity != nil)
        #expect(inspectInstalledCopy(reviewed) == .original)
        // Keep the old directory alive so the filesystem cannot reuse its identity.
        try FileManager.default.moveItem(at: url, to: fixture.prefix.appendingPathComponent("Previous.app"))
        try fixture.install("Sample")
        #expect(inspectInstalledCopy(reviewed) == .changed)
        let current = try #require(try await fixture.scan([fixture.entry("Sample")]).apps.first)
        #expect(current.copyIdentity == ApplicationFileIdentity.read(at: url)?.token)
        #expect(current.copyIdentity != reviewed.copyIdentity)
    }

    @Test func numericVersionsUseTheInstalledCopyBeforeTheReceipt() async throws {
        let fixture = try DiscoveryFixture()
        let app = try fixture.install("iTerm", version: "3.7.9")
        try fixture.link(app, installed: "3.7.6")
        let catalog = [fixture.entry("iTerm", version: "3.7.10")]
        let newer = try await fixture.scan(catalog)
        #expect(newer.apps.first?.available == "3.7.10")
        try fixture.install("iTerm", version: "3.7.10.0")
        let equal = try await fixture.scan(catalog)
        #expect(equal.apps.first?.route == .current)
        try fixture.install("iTerm", version: "3.8")
        let ahead = try await fixture.scan(catalog)
        #expect(ahead.apps.first?.route == .current)
        #expect(ahead.apps.first?.available == nil)
        try fixture.install("iTerm", version: "3.5")
        let conflict = try await fixture.scan(catalog)
        #expect(conflict.apps.first?.route == .review)
        #expect(conflict.apps.first?.available == nil)
    }

    @Test func aDifferentCaskroomCopyOrDuplicateIDCannotAuthorizeReplacement() async throws {
        let fixture = try DiscoveryFixture()
        let disk = try fixture.install("iTerm")
        try fixture.link(disk, separateCopy: true)
        let releases = [fixture.entry("iTerm")]
        let result = try await fixture.scan(releases)
        #expect(result.apps.first?.route == .review)
        #expect(result.apps.first?.available == nil)
        try fixture.install("Other/iTerm")
        let duplicate = try await fixture.scan(releases)
        #expect(duplicate.apps.count == 2)
        #expect(duplicate.apps.allSatisfy { $0.route == .review && $0.available == nil })
        #expect(Set(duplicate.apps.map(\.id)).count == 2)
    }

    @Test func differentlyCasedBundleIdentifiersRemainAmbiguousForUpdates() async throws {
        let fixture = try DiscoveryFixture()
        try fixture.link(fixture.install("Sample", id: "test.app"))
        try fixture.install("Other", id: "TEST.APP")
        let result = try await fixture.scan([fixture.entry("Sample")])
        #expect(result.apps.count == 2)
        #expect(result.apps.allSatisfy { $0.route == .review && $0.available == nil })
    }

    @Test func externalRoutesDoNotDependOnHomebrew() async throws {
        let fixture = try DiscoveryFixture()
        let a = try fixture.install("Studio/Kontakt 7", id: "com.native-instruments.Kontakt 7")
        try fixture.install("Studio/Kontakt 8", id: "com.native-instruments.kontakt-8")
        try fixture.install("Notion")
        try fixture.install("Folder Rules", id: "local.FolderRules.app")
        try fixture.install("Player", id: "test.player", feed: true)
        try fixture.install("Mac App", id: "test.store", store: true)
        try fixture.install("Studio/Kontakt 7.app/Contents/Helper", id: "test.helper")
        try FileManager.default.createSymbolicLink(at: fixture.apps.appendingPathComponent("Alias.app"), withDestinationURL: a)
        let result = try await fixture.discovery { _ in
            Issue.record("A Mac without managed casks needs no catalog request.")
            throw URLError(.notConnectedToInternet)
        }.scan()
        #expect(result.warning == nil)
        let routes = Dictionary(uniqueKeysWithValues: result.apps.map { ($0.name, $0.route) })
        #expect(routes == ["Kontakt 7": .nativeAccess, "Kontakt 8": .nativeAccess, "Player": .openApp,
                           "Mac App": .appStore, "Folder Rules": .selfUpdate, "Notion": .unknown])
        #expect(result.apps.allSatisfy { $0.available == nil })
    }

    @Test func conflictingStoreAndHomebrewRecordsDoNotCountAsAnUpdate() async throws {
        let fixture = try DiscoveryFixture()
        try fixture.link(fixture.install("TickTick", store: true))
        let scan = try await fixture.scan([fixture.entry("TickTick")])
        #expect(scan.apps.first?.route == .review)
        #expect(scan.apps.first?.available == nil)
    }

    @Test func onlySupportedAndVerifiedCatalogRowsCanBeSelected() async throws {
        let fixture = try DiscoveryFixture()
        try fixture.link(fixture.install("One"))
        try fixture.link(fixture.install("Two", id: "second"), token: "second")
        let one = fixture.entry("One")
        var two = fixture.entry("Two", token: "second", id: "second")
        two["supported_platforms"] = ["wrong_platform"]
        let result = try await fixture.scan([one, two, NSNull()])
        #expect(result.warning == nil)
        let first = try #require(result.apps.first { $0.name == "One" })
        let second = try #require(result.apps.first { $0.name == "Two" })
        #expect(first.available == "2.0")
        #expect(first.isMajor)
        #expect(second.route == .unknown)
        #expect(second.available == nil)
        let duplicates = try await fixture.scan([one, one])
        #expect(duplicates.apps.allSatisfy { $0.available == nil })
        let unverified = try await fixture.scan([fixture.entry("One", id: "some.other.app")])
        let mismatchedID = try #require(unverified.apps.first { $0.name == "One" })
        #expect(mismatchedID.route == .review)
        #expect(mismatchedID.available == nil)
    }

    @Test func platformOverridesAndMissingIdentityAreHandledSeparately() async throws {
        let fixture = try DiscoveryFixture()
        try fixture.link(fixture.install("Sample"))
        var entry = fixture.entry("Sample")
        let platform = try #require(CaskRelease.platform)
        entry["variations"] = [platform: ["version": "3.1"]]
        let matching = try await fixture.scan([entry])
        #expect(matching.apps.first?.available == "3.1")
        entry["artifacts"] = [["app": ["Sample.app"]]]
        let unidentified = try await fixture.scan([entry])
        #expect(unidentified.apps.first?.route == .review)
        #expect(unidentified.apps.first?.available == nil)
    }

    @Test func missingOrForeignReceiptsAndExtraClaimsBlockUpdates() async throws {
        let fixture = try DiscoveryFixture()
        let app = try fixture.install("Sample")
        try fixture.link(app)
        let receipt = fixture.prefix.appendingPathComponent("Caskroom/sample/.metadata/INSTALL_RECEIPT.json")
        try FileManager.default.removeItem(at: receipt)
        let missing = try await fixture.scan([fixture.entry("Sample")])
        #expect(missing.apps.first?.route == .review)
        #expect(missing.apps.first?.available == nil)
        try JSONEncoder().encode(["source": ["tap": "other/cask", "version": "1.0"]]).write(to: receipt)
        let foreign = try await fixture.scan([fixture.entry("Sample")])
        #expect(foreign.apps.first?.available == nil)
        try fixture.link(app, token: "second")
        let claims = try await fixture.scan([fixture.entry("Sample", token: "second")])
        #expect(claims.apps.first?.route == .review)
        #expect(claims.apps.first?.available == nil)
    }

    @Test func extraInstallStepsAndPermissionsAreCountedButNeverOfferedForInstallation() async throws {
        let fixture = try DiscoveryFixture()
        try fixture.link(fixture.install("Docker"))
        var entry = fixture.entry("Docker")
        entry["depends_on"] = ["formula": ["another-package"]]
        let extra = try await fixture.scan([entry])
        let denied = try await fixture.scan([fixture.entry("Docker")], owns: false)
        for scan in [extra, denied] {
            #expect(scan.apps.first?.route == .review)
            #expect(scan.apps.first?.available == "2.0")
        }
    }

    @Test func buildChangesNeedProofBeforeAndAfterReplacement() async throws {
        let fixture = try DiscoveryFixture()
        try fixture.link(fixture.install("Test", build: "101"), installed: "1.0,101")
        let scan = try await fixture.scan([fixture.entry("Test", version: "1.1,120")])
        let app = try #require(scan.apps.first)
        #expect(inspectInstalledCopy(app) == .original)
        let onlyBuild = try await fixture.scan([fixture.entry("Test", version: "1.0,110")])
        #expect(onlyBuild.apps.first?.route == .review)
        #expect(onlyBuild.apps.first?.available == "1.0 (110)")
        let mismatch = try await fixture.scan([fixture.entry("Test", version: "1.1,100")])
        #expect(mismatch.apps.first?.available == nil)
        try fixture.install("Test", build: "103")
        #expect(inspectInstalledCopy(app) == .changed)
        try fixture.install("Test", version: "1.1", build: "119")
        #expect(inspectInstalledCopy(app) == .changed)
        try fixture.install("Test", version: "1.1", build: "120")
        #expect(inspectInstalledCopy(app) == .target(version: "1.1", build: "120"))
        try FileManager.default.removeItem(at: app.url)
        #expect(inspectInstalledCopy(app) == .changed)
    }

    @Test(arguments: ["latest", "1.0-rc.1", "v2", "1..1", "2.0,foo,bar", "2.0,beta", "9999999999999999999999999"])
    func unknownVersionsStayUnknown(_ version: String) {
        #expect(AppVersion(version) == nil)
    }

    @Test func cachedCatalogRequiresServerRevalidationAndOnlyFetchesOnePublicURL() async throws {
        let fixture = try DiscoveryFixture()
        try fixture.link(fixture.install("One"))
        let data = try JSONSerialization.data(withJSONObject: [fixture.entry("One")])
        let endpoint = "https://formulae.brew.sh/api/cask.json"
        let first = try await fixture.discovery { request in
            #expect(request.url?.absoluteString == endpoint)
            #expect(request.httpBody == nil)
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["ETag": "v1"])!)
        }.scan()
        let cached = try await fixture.discovery { request in
            #expect(request.url?.absoluteString == endpoint)
            #expect(request.value(forHTTPHeaderField: "If-None-Match") == "v1")
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 304, httpVersion: nil, headerFields: nil)!)
        }.scan()
        #expect(cached.warning == nil)
        #expect(cached.apps == first.apps)
        let offline = try await fixture.discovery { _ in throw URLError(.notConnectedToInternet) }.scan()
        #expect(offline.warning != nil)
        #expect(offline.apps.first?.name == "One")
        #expect(offline.apps.first?.available == nil)
        let malformed = try await fixture.scan([NSNull(), ["error": "unavailable"]])
        #expect(malformed.warning != nil)
        #expect(malformed.apps.first?.available == nil)
    }
}

private final class DiscoveryFixture {
    let prefix = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    var apps: URL { prefix.appendingPathComponent("Applications") }
    private let cache = URLCache(memoryCapacity: 1024 * 1024, diskCapacity: 0)

    init() throws {
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: prefix) }

    @discardableResult
    func install(_ name: String, id: String = "test.app", version: String = "1.0", build: String = "10",
                 feed: Bool = false, store: Bool = false) throws -> URL {
        let url = apps.appendingPathComponent("\(name).app")
        let contents = url.appendingPathComponent("Contents")
        let files = FileManager.default
        let binary = contents.appendingPathComponent("MacOS/Test")
        try files.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: binary)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        var info = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version,
                    "CFBundleVersion": build, "CFBundleExecutable": "Test"]
        if feed { info["SUFeedURL"] = "https://example.invalid/updates" }
        if store {
            let receipt = contents.appendingPathComponent("_MASReceipt/receipt")
            try files.createDirectory(at: receipt.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: receipt)
        }
        try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
        return url
    }

    func link(_ url: URL, token: String = "sample", installed: String = "1.0", separateCopy: Bool = false) throws {
        let room = prefix.appendingPathComponent("Caskroom/\(token)")
        let receipt = room.appendingPathComponent(".metadata/INSTALL_RECEIPT.json")
        let target = room.appendingPathComponent("\(installed)/\(url.lastPathComponent)")
        let files = FileManager.default
        for file in [receipt, target] {
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try JSONEncoder().encode(["source": ["tap": "homebrew/cask", "version": installed]]).write(to: receipt)
        if separateCopy { try files.copyItem(at: url, to: target) }
        else { try files.createSymbolicLink(at: target, withDestinationURL: url) }
    }

    func entry(_ name: String, token: String = "sample", version: String = "2.0", id: String = "test.app") -> [String: Any] {
        [
            "token": token, "full_token": token, "version": version, "tap": "homebrew/cask",
            "disabled": false, "deprecated": false, "pinned": false, "sha256": String(repeating: "a", count: 64),
            "supported_platforms": [CaskRelease.platform!], "variations": [:], "depends_on": [:], "caveats": NSNull(),
            "artifacts": [["uninstall": [["quit": id]]], ["app": ["\(name).app"], "target": "/Applications/\(name).app"]]
        ]
    }

    func scan(_ entries: [Any], owns: Bool = true) async throws -> ScanResult {
        let data = try JSONSerialization.data(withJSONObject: entries)
        return try await discovery(owns: owns) { request in
            (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }.scan()
    }

    func discovery(owns: Bool = true, request: @escaping CaskCatalog.Request) -> AppDiscovery {
        AppDiscovery(roots: [apps], prefixes: [prefix], catalog: CaskCatalog(cache: cache, request: request),
                     owns: { _, _, _, _ in owns })
    }
}
