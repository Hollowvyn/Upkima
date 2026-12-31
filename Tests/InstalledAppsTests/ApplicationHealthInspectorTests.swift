import Darwin
import Foundation
import Testing
@testable import InstalledApps

private actor HealthInspectorState {
    struct Call: Equatable, Sendable {
        let processIDs: Set<Int32>
        let roots: [String]
    }
    private var running: [RunningApplicationFact] = []
    private var paths: [Int32: Set<URL>] = [:]
    private var status: ApplicationOpenFileEvidence.Status = .complete
    private var history: [ApplicationHealthHistoricalPath] = []
    private var stopDuringInspection = false
    private(set) var calls: [Call] = []

    func processes() -> [RunningApplicationFact] { running }
    func setRunning(_ value: [RunningApplicationFact]) { running = value }
    func setPaths(_ value: [Int32: Set<URL>], status: ApplicationOpenFileEvidence.Status = .complete) {
        paths = value
        self.status = status
    }
    func historicalPaths() -> [ApplicationHealthHistoricalPath] { history }
    func setHistoricalPaths(_ value: [ApplicationHealthHistoricalPath]) { history = value }
    func setStopDuringInspection(_ value: Bool) { stopDuringInspection = value }

    func inspect(_ ids: Set<Int32>, _ approvedRoots: [URL]) -> ApplicationOpenFileEvidence {
        calls.append(Call(processIDs: ids, roots: approvedRoots.map(\.path)))
        let result = ids.reduce(into: Set<URL>()) { $0.formUnion(paths[$1] ?? []) }
        if stopDuringInspection { running = [] }
        return ApplicationOpenFileEvidence(paths: result, status: status)
    }
}

private final class HealthInspectorFixture {
    static let identifier = "org.fixture.health.editor"
    let root: URL
    var home: URL { root.appendingPathComponent("Home") }
    var applications: URL { root.appendingPathComponent("Applications") }
    var library: URL { home.appendingPathComponent("Library") }
    var supportRoot: URL { library.appendingPathComponent("Application Support") }
    var preferencesRoot: URL { library.appendingPathComponent("Preferences") }
    var trash: URL { root.appendingPathComponent(".Trash") }
    var otherTrash: URL { root.appendingPathComponent("Other Volume/.Trash") }
    var support: URL { supportRoot.appendingPathComponent(Self.identifier) }
    var preferences: URL { preferencesRoot.appendingPathComponent(Self.identifier + ".plist") }
    let state: HealthInspectorState
    let inventory: InstalledAppsService
    let inspector: ApplicationHealthInspector

    init(prefixes: Bool = false) throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        self.root = root
        let applications = root.appendingPathComponent("Applications")
        let home = root.appendingPathComponent("Home")
        let trash = root.appendingPathComponent(".Trash")
        let other = root.appendingPathComponent("Other Volume/.Trash")
        for path in [applications, home.appendingPathComponent("Library/Application Support"),
                     home.appendingPathComponent("Library/Preferences"), trash, other] {
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        }
        let state = HealthInspectorState()
        self.state = state
        let inventory = InstalledAppsService(roots: [applications], prefixes: prefixes ? [root] : [], supportHome: home,
            runningApplications: { await state.processes() }, owns: { _, _, _, _ in false },
            duplicateVolumeProbe: { _ in .internalWritable })
        self.inventory = inventory
        inspector = ApplicationHealthInspector(inventory: inventory, readHistoricalPaths: { await state.historicalPaths() },
            inspectOpenFiles: { ids, roots in await state.inspect(ids, roots) }, trashResolver: { proposed in
                if SmartDeleteTrashRoot.sameLocation(proposed, trash) { return trash }
                if SmartDeleteTrashRoot.sameLocation(proposed, other) { return other }
                throw SmartDeleteMonitorError.invalidTrashRoot
            })
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func install(_ name: String = "Editor", identifier: String = HealthInspectorFixture.identifier,
                 parent: URL? = nil) throws -> URL {
        let app = (parent ?? applications).appendingPathComponent(name + ".app")
        let executable = app.appendingPathComponent("Contents/MacOS/Editor")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": identifier, "CFBundleName": name, "CFBundleExecutable": "Editor",
                    "CFBundleShortVersionString": "4.0", "CFBundleVersion": "7"]
        try PropertyListEncoder().encode(info).write(to: app.appendingPathComponent("Contents/Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        guard chmod(executable.path, 0o700) == 0 else { throw POSIXError(.EACCES) }
        return app
    }

    func process(_ app: URL, id: Int32 = 42) -> RunningApplicationFact {
        RunningApplicationFact(processID: id, bundleID: Self.identifier, url: app,
                               executableURL: app.appendingPathComponent("Contents/MacOS/Editor"))
    }

    func fact(_ app: URL) async throws -> InstalledApplication {
        let snapshot = try await inventory.freshSnapshot()
        return try #require(snapshot.applications.first { $0.url.path == app.path })
    }

    func makeTrashedDatabase(at destination: URL? = nil) throws -> URL {
        let source = destination ?? trash.appendingPathComponent(Self.identifier)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        for (name, bytes) in [("History.sqlite", Data([1, 2])), ("History.sqlite-wal", Data([3, 4])),
                              ("History.sqlite-shm", Data([5, 6]))] {
            try bytes.write(to: source.appendingPathComponent(name))
        }
        return source
    }

    func approveScopes(secondary: Bool = false) async throws {
        _ = try await inspector.approveLibrary(library)
        _ = try await inspector.approveTrashRoot(trash)
        if secondary { _ = try await inspector.approveTrashRoot(otherTrash) }
    }

    func directCandidate(app: URL, source: URL) async throws -> ApplicationHealthRecoveryCandidate {
        await state.setRunning([process(app)])
        await state.setPaths([42: [source.appendingPathComponent("History.sqlite")]])
        try await approveScopes()
        let selected = try await fact(app)
        let scan = try await inspector.scan(selected)
        return try #require(scan.recoveryCandidates.first)
    }
}

struct ApplicationHealthInspectorTests {
    @Test func activeDatabaseInTrashRequiresExplicitScopeAndProducesWholeDirectoryProof() async throws {
        let fixture = try HealthInspectorFixture()
        let app = try fixture.install()
        // Reproduce a data directory moved to Trash while its database and
        // SQLite sidecars remain the application's active files.
        let support = try fixture.makeTrashedDatabase(at: fixture.support)
        let trashed = fixture.trash.appendingPathComponent(HealthInspectorFixture.identifier)
        try FileManager.default.moveItem(at: support, to: trashed)
        let database = trashed.appendingPathComponent("History.sqlite")
        let wal = trashed.appendingPathComponent("History.sqlite-wal")
        await fixture.state.setRunning([fixture.process(app)])
        await fixture.state.setPaths([42: [database, wal]])
        let selected = try await fixture.fact(app)
        let withoutScope = try await fixture.inspector.scan(selected)
        #expect(!withoutScope.complete && withoutScope.recoveryCandidates.isEmpty)
        #expect(withoutScope.findings.contains { $0.kind == .scopeRequired })
        #expect(await fixture.state.calls.isEmpty)
        try await fixture.approveScopes()
        let scan = try await fixture.inspector.scan(selected)
        #expect(scan.complete)
        #expect(scan.findings.contains { $0.kind == .activeTrashDatabase && $0.severity == .urgent })
        #expect(scan.findings.contains { $0.kind == .missingSupport })
        let candidate = try #require(scan.recoveryCandidates.first)
        #expect(scan.recoveryCandidates.count == 1 && candidate.kind == .applicationSupportDirectory)
        #expect(candidate.sourceURL.path == trashed.path && candidate.destinationURL.path == fixture.support.path)
        #expect(candidate.openedPaths.map(\.path) == [database.path, wal.path].sorted())
        #expect(candidate.requiresInferredDestinationConfirmation)
        #expect(candidate.sourceIdentity.file == ApplicationFileIdentity.read(at: trashed))
        let calls = await fixture.state.calls
        #expect(calls == [.init(processIDs: [42], roots: [fixture.trash.path])])
        #expect(FileManager.default.fileExists(atPath: wal.path) && FileManager.default.fileExists(atPath: trashed.appendingPathComponent("History.sqlite-shm").path))
        #expect(!FileManager.default.fileExists(atPath: fixture.support.path))

        // A normal quit can legitimately change database contents. The same
        // observed directory and exact app retain their positive evidence; a
        // fresh post-quit recovery review must fingerprint the whole item.
        await fixture.state.setRunning([])
        try Data([7, 8, 9]).write(to: database, options: .atomic)
        let fresh = try await fixture.inventory.freshSnapshot()
        #expect(await fixture.inspector.validateCandidate(candidate, in: fresh))
        #expect(try await fixture.inspector.validateOriginEvidence(candidate))
        let authority = try await fixture.inspector.withRecoveryAuthority(candidate, in: fresh) { true }
        #expect(authority)
        try FileManager.default.createDirectory(at: fixture.support, withIntermediateDirectories: true)
        try Data([44]).write(to: fixture.support.appendingPathComponent("Newer.sqlite"))
        #expect(!(await fixture.inspector.validateCandidate(candidate, in: fresh)))
        #expect(try Data(contentsOf: fixture.support.appendingPathComponent("Newer.sqlite")) == Data([44]))
    }

    @Test func helperOnlyAndExactNameWithoutPositiveEvidenceNeverAuthorizeRestore() async throws {
        let fixture = try HealthInspectorFixture()
        let app = try fixture.install()
        let source = try fixture.makeTrashedDatabase()
        let helper = app.appendingPathComponent("Contents/Library/LoginItems/Helper.app")
        await fixture.state.setRunning([RunningApplicationFact(processID: 73, bundleID: "org.fixture.health.helper", url: helper)])
        await fixture.state.setPaths([73: [source.appendingPathComponent("History.sqlite")]])
        try await fixture.approveScopes()
        let selected = try await fixture.fact(app)
        let helperScan = try await fixture.inspector.scan(selected)
        #expect(helperScan.findings.contains { $0.kind == .activeTrashDatabase })
        #expect(helperScan.recoveryCandidates.isEmpty)
        let calls = await fixture.state.calls
        #expect(calls.last?.processIDs == [73])
        await fixture.state.setRunning([])
        await fixture.state.setPaths([:])
        let fresh = try await fixture.fact(app)
        let nameOnly = try await fixture.inspector.scan(fresh, selectedTrashItems: [source])
        #expect(nameOnly.findings.contains { $0.kind == .unverifiedTrashItem })
        #expect(nameOnly.recoveryCandidates.isEmpty)
    }

    @Test func appNameAndUnapprovedPathsNeverInferOriginalDestination() async throws {
        let fixture = try HealthInspectorFixture()
        let app = try fixture.install()
        let named = try fixture.makeTrashedDatabase(at: fixture.trash.appendingPathComponent("Editor"))
        let outside = try fixture.makeTrashedDatabase(at: fixture.otherTrash.appendingPathComponent(HealthInspectorFixture.identifier))
        await fixture.state.setRunning([fixture.process(app)])
        await fixture.state.setPaths([42: [named.appendingPathComponent("History.sqlite"), outside.appendingPathComponent("History.sqlite")]])
        try await fixture.approveScopes()
        let selected = try await fixture.fact(app)
        let scan = try await fixture.inspector.scan(selected)
        #expect(scan.findings.contains { $0.kind == .activeTrashDatabase && $0.urls.contains { $0.path.hasPrefix(named.path) } })
        #expect(!scan.complete && scan.recoveryCandidates.isEmpty)
        let reportedPaths = scan.findings.flatMap { $0.urls }
        #expect(!reportedPaths.contains { $0.path.hasPrefix(outside.path) })
    }

    @Test func runningAppOutsideApprovedDiscoveryScopeCannotAuthorizeRecovery() async throws {
        let fixture = try HealthInspectorFixture()
        let app = try fixture.install(parent: fixture.root.appendingPathComponent("Unapproved Apps"))
        let source = try fixture.makeTrashedDatabase()
        await fixture.state.setRunning([fixture.process(app)])
        await fixture.state.setPaths([42: [source.appendingPathComponent("History.sqlite")]])
        try await fixture.approveScopes()
        let selected = try await fixture.fact(app)
        #expect(selected.location == .runningOutsideRoots)
        let scan = try await fixture.inspector.scan(selected)
        #expect(scan.findings.contains { $0.kind == .activeTrashDatabase })
        #expect(scan.recoveryCandidates.isEmpty)
    }

    @Test func secondExactNameSourceInApprovedTrashMakesRecoveryAmbiguous() async throws {
        let fixture = try HealthInspectorFixture()
        let app = try fixture.install()
        let source = try fixture.makeTrashedDatabase()
        _ = try fixture.makeTrashedDatabase(at: fixture.otherTrash.appendingPathComponent(HealthInspectorFixture.identifier))
        let original = try await fixture.directCandidate(app: app, source: source)
        _ = try await fixture.inspector.approveTrashRoot(fixture.otherTrash)
        let fresh = try await fixture.inventory.freshSnapshot()
        #expect(!(await fixture.inspector.validateCandidate(original, in: fresh)))
        let selected = try await fixture.fact(app)
        let scan = try await fixture.inspector.scan(selected)
        #expect(scan.recoveryCandidates.isEmpty)
        #expect(scan.findings.contains { $0.kind == .ambiguousRecovery })
    }

    @Test func partialAndDisappearedDirectProcessEvidenceCannotAuthorizeRestore() async throws {
        let fixture = try HealthInspectorFixture()
        let app = try fixture.install()
        let source = try fixture.makeTrashedDatabase()
        let database = source.appendingPathComponent("History.sqlite")
        try await fixture.approveScopes()
        await fixture.state.setRunning([fixture.process(app)])
        await fixture.state.setPaths([42: [database]], status: .partial)
        let selected = try await fixture.fact(app)
        let partial = try await fixture.inspector.scan(selected)
        #expect(!partial.complete && partial.recoveryCandidates.isEmpty)
        #expect(partial.findings.contains { $0.kind == .activeTrashDatabase })
        await fixture.state.setPaths([42: [database]])
        await fixture.state.setStopDuringInspection(true)
        let exited = try await fixture.inspector.scan(selected)
        #expect(!exited.complete && exited.recoveryCandidates.isEmpty)
        #expect(exited.findings.contains { $0.kind == .incompleteEvidence })
    }

    @Test func anotherRelatedInstallationBlocksRecoveryDespiteDirectPositiveEvidence() async throws {
        let fixture = try HealthInspectorFixture()
        let app = try fixture.install()
        let sibling = try fixture.install("Editor Other", identifier: HealthInspectorFixture.identifier)
        let source = try fixture.makeTrashedDatabase()
        await fixture.state.setRunning([fixture.process(app)])
        await fixture.state.setPaths([42: [source.appendingPathComponent("History.sqlite")]])
        try await fixture.approveScopes()
        let selected = try await fixture.fact(app)
        let scan = try await fixture.inspector.scan(selected)
        #expect(scan.recoveryCandidates.isEmpty)
        #expect(scan.findings.contains { $0.kind == .duplicateCopies && $0.urls.contains { $0.path == sibling.path } })
        #expect(scan.findings.contains { $0.kind == .ambiguousRecovery })
    }

    @Test func replacementOfSelectedSourceTargetOrApprovedRootInvalidatesIssuedEvidence() async throws {
        let fixture = try HealthInspectorFixture()
        let app = try fixture.install()
        let source = try fixture.makeTrashedDatabase()
        let first = try await fixture.directCandidate(app: app, source: source)
        let parked = fixture.root.appendingPathComponent("Parked Data")
        try FileManager.default.moveItem(at: source, to: parked)
        _ = try fixture.makeTrashedDatabase(at: source)
        let snapshot = try await fixture.inventory.freshSnapshot()
        #expect(!(await fixture.inspector.validateCandidate(first, in: snapshot)))
        let second = try await fixture.directCandidate(app: app, source: source)
        let executable = app.appendingPathComponent("Contents/MacOS/Editor")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: executable, options: .atomic)
        #expect(chmod(executable.path, 0o700) == 0)
        let changed = try await fixture.inventory.freshSnapshot()
        #expect(!(await fixture.inspector.validateCandidate(second, in: changed)))
        let third = try await fixture.directCandidate(app: app, source: source)
        let movedTrash = fixture.root.appendingPathComponent("Moved Trash")
        try FileManager.default.moveItem(at: fixture.trash, to: movedTrash)
        try FileManager.default.createDirectory(at: fixture.trash, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: movedTrash.appendingPathComponent(source.lastPathComponent), to: source)
        let sameApp = try await fixture.inventory.freshSnapshot()
        #expect(!(await fixture.inspector.validateCandidate(third, in: sameApp)))
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test func redirectedTrashItemAndScopeRevocationFailClosed() async throws {
        let fixture = try HealthInspectorFixture()
        let app = try fixture.install()
        let outside = try fixture.makeTrashedDatabase(at: fixture.root.appendingPathComponent("Outside Data"))
        let alias = fixture.trash.appendingPathComponent(HealthInspectorFixture.identifier)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: outside)
        await fixture.state.setRunning([fixture.process(app)])
        await fixture.state.setPaths([42: [alias.appendingPathComponent("History.sqlite")]])
        try await fixture.approveScopes()
        let selected = try await fixture.fact(app)
        let redirected = try await fixture.inspector.scan(selected, selectedTrashItems: [alias])
        #expect(!redirected.complete && redirected.recoveryCandidates.isEmpty)
        try FileManager.default.removeItem(at: alias)
        let source = try fixture.makeTrashedDatabase()
        let candidate = try await fixture.directCandidate(app: app, source: source)
        await fixture.inspector.revokeTrashRoot(fixture.trash)
        let fresh = try await fixture.inventory.freshSnapshot()
        #expect(!(await fixture.inspector.validateCandidate(candidate, in: fresh)))
        await #expect(throws: ApplicationHealthError.candidateChanged) {
            _ = try await fixture.inspector.withRecoveryAuthority(candidate, in: fresh) { true }
        }
        #expect(FileManager.default.fileExists(atPath: outside.appendingPathComponent("History.sqlite").path))
    }

    @Test func authenticatedFolderPreferenceReceiptRequiresExactCurrentProof() async throws {
        let fixture = try HealthInspectorFixture()
        let app = try fixture.install()
        try Data([1, 7]).write(to: fixture.preferences)
        let parent = try #require(ApplicationFileIdentity.read(at: fixture.preferencesRoot))
        let root = try #require(ApplicationFileIdentity.read(at: fixture.trash))
        let file = try #require(ApplicationFileIdentity.read(at: fixture.preferences))
        let trashed = fixture.trash.appendingPathComponent(fixture.preferences.lastPathComponent)
        try FileManager.default.moveItem(at: fixture.preferences, to: trashed)
        let historical = ApplicationHealthHistoricalPath(id: UUID(), date: Date(), originalURL: fixture.preferences,
            trashURL: trashed, fileIdentity: file, originalParentIdentity: parent, trashRootIdentity: root)
        await fixture.state.setHistoricalPaths([historical])
        try await fixture.approveScopes()
        let selected = try await fixture.fact(app)
        let scan = try await fixture.inspector.scan(selected)
        let candidate = try #require(scan.recoveryCandidates.first)
        #expect(candidate.kind == .preferencesFile && candidate.evidence == .folderActivity(receipt: historical))
        #expect(!candidate.requiresInferredDestinationConfirmation && candidate.destinationURL.path == fixture.preferences.path)
        #expect(try await fixture.inspector.validateOriginEvidence(candidate))
        await fixture.state.setHistoricalPaths([])
        #expect(!(try await fixture.inspector.validateOriginEvidence(candidate)))
        let hint = ApplicationHealthHistoricalPath(id: historical.id, date: historical.date,
                                                  originalURL: historical.originalURL, trashURL: historical.trashURL)
        await fixture.state.setHistoricalPaths([hint])
        let informational = try await fixture.inspector.scan(selected)
        #expect(informational.findings.contains { $0.kind == .historicalActivity })
        #expect(informational.recoveryCandidates.isEmpty)
    }

    @Test func runningCopyFromBackupAndUnverifiedHomebrewClaimAreReported() async throws {
        let fixture = try HealthInspectorFixture(prefixes: true)
        let backupRoot = fixture.root.appendingPathComponent("Maintenance Backups")
        let app = try fixture.install(parent: backupRoot)
        let room = fixture.root.appendingPathComponent("Caskroom/editor")
        let receipt = room.appendingPathComponent(".metadata/INSTALL_RECEIPT.json")
        let link = room.appendingPathComponent("4.0/Editor.app")
        try FileManager.default.createDirectory(at: receipt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["source": ["tap": "homebrew/cask", "version": "4.0"]]).write(to: receipt)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app)
        let approval = try await fixture.inventory.approveDiscoveryRoot(backupRoot)
        await fixture.inventory.applyDiscoveryApprovals([approval])
        await fixture.state.setRunning([fixture.process(app)])
        let selected = try await fixture.fact(app)
        let scan = try await fixture.inspector.scan(selected)
        #expect(scan.findings.contains { $0.kind == .backupLaunch })
        #expect(scan.findings.contains { $0.kind == .installationOwnership && $0.severity == .attention })
        #expect(scan.recoveryCandidates.isEmpty)
    }
}
