import CryptoKit
import Foundation
import RuleApplication
import RuleCore
import SwiftData
import Testing
@testable import AppUpdates
@testable import LocalStore

@Suite struct LocalStoreTests {
    @Test func freshStoreKeepsFolderAndUpdateDataSeparateAndEncrypted() throws {
        let fixture = try Fixture()
        let folder = WatchedFolder(path: "/PrivateInbox", rules: [
            Rule(name: "PrivateInvoice", extensions: ["pdf"], destination: "Tax")
        ])
        var config = Configuration()
        config.folders = [folder]
        config.checkUpdates = true
        let entry = Activity(folderID: folder.id, ruleName: "PrivateInvoice", source: "PrivateDocument", destination: "Tax")
        let updates = Data("PrivateApp".utf8)
        do {
            let store = try fixture.open()
            #expect(try store.read() == StoreRecords())
            try store.transaction {
                $0.configuration = config
                $0.history = [entry]
            }
            try store.saveAppUpdates(updates)
        }
        try fixture.checkNoPlaintext()
        let reopened = try fixture.open()
        #expect(try reopened.read() == StoreRecords(configuration: config, history: [entry], appUpdates: updates))
        try FolderRepository(reopened).clearHistory()
        #expect(try reopened.read() == StoreRecords(configuration: config, appUpdates: updates))
    }

    @Test func missingOrWrongKeyDoesNotReplaceInstalledRecords() throws {
        let fixture = try Fixture()
        let saved = Data("PrivateApp".utf8)
        try fixture.open().saveAppUpdates(saved)
        #expect(throws: StorageError.self) {
            try Store(directory: fixture.directory, filename: fixture.filename) { allowCreation in
                #expect(!allowCreation)
                throw StorageError("Simulated missing key")
            }
        }
        #expect(throws: StorageError.self) {
            try Store(directory: fixture.directory, filename: fixture.filename) { _ in SymmetricKey(size: .bits256) }
        }
        #expect(try fixture.open().loadAppUpdates() == saved)
    }

    @Test func refusesLinkToAnotherDatabase() throws {
        let fixture = try Fixture()
        let other = try Fixture()
        let saved = Data("PrivateApp".utf8)
        try other.open().saveAppUpdates(saved)
        try FileManager.default.createSymbolicLink(at: fixture.files.legacy, withDestinationURL: other.files.legacy)
        #expect(throws: StorageError.self) {
            try Store(directory: fixture.directory, filename: fixture.filename) { _ in
                Issue.record("A linked database must be rejected before requesting a key")
                return SymmetricKey(size: .bits256)
            }
        }
        #expect(try other.open().loadAppUpdates() == saved)
    }

    @Test func preservesUnrecognizedDatabase() throws {
        let fixture = try Fixture()
        let initial = Data("A different file".utf8)
        try initial.write(to: fixture.files.legacy)
        #expect(throws: StorageError.self) { try fixture.open() }
        #expect(try Data(contentsOf: fixture.files.legacy) == initial)
    }

    @Test func failedEncodingRollsBackAndAllowsRetry() throws {
        let fixture = try Fixture()
        let store = try fixture.open()
        let entry = Activity(folderID: UUID(), ruleName: "Invoices", source: "invoice.pdf", destination: "Tax")
        let invalid = Activity(date: Date(timeIntervalSinceReferenceDate: .infinity), folderID: entry.folderID,
                               ruleName: "Invalid", source: "a", destination: "b")
        #expect(throws: (any Error).self) { try store.transaction { $0.history = [entry, invalid] } }
        #expect(try store.read().history.isEmpty)
        try store.transaction { $0.history = [entry] }
        #expect(try store.read().history == [entry])
    }

    @Test func deferredConstraintErrorAtCommitReleasesTheTransaction() throws {
        let fixture = try Fixture()
        let db = try StoreDatabase(url: fixture.files.legacy)
        try db.execute("PRAGMA foreign_keys = ON")
        try db.execute("CREATE TABLE owners (id INTEGER PRIMARY KEY)")
        try db.execute("CREATE TABLE files (owner REFERENCES owners(id) DEFERRABLE INITIALLY DEFERRED)")
        do {
            try db.transaction {
                try db.execute("INSERT INTO files VALUES (9)")
                #expect(try db.scalar("SELECT COUNT(*) FROM files") == 1)
            }
            Issue.record("The deferred constraint should prevent commit")
        } catch is StorageError {}
        #expect(try db.scalar("SELECT COUNT(*) FROM files") == 0)
        try db.transaction {
            try db.execute("INSERT INTO owners VALUES (9)")
            try db.execute("INSERT INTO files VALUES (9)")
        }
        #expect(try db.scalar("SELECT owner FROM files") == 9)
    }

    @Test func legacyDatabasePreservesRulesAndHistoryWithoutGrantingUndo() throws {
        let fixture = try Fixture()
        let folderID = UUID()
        // Build a version 1 database with the original payloads. New optional
        // properties are intentionally absent, even if their defaults change.
        let id = UUID()
        do {
            let db = try StoreDatabase(url: fixture.files.legacy)
            try db.execute("CREATE TABLE settings(id INTEGER PRIMARY KEY CHECK(id=1), record BLOB NOT NULL)")
            try db.execute("CREATE TABLE history(id INTEGER PRIMARY KEY, record BLOB NOT NULL)")
            try db.execute("PRAGMA user_version = 1")
            func seal(_ json: [String: Any], kind: String) throws -> Data {
                let data = try JSONSerialization.data(withJSONObject: json)
                let box = try AES.GCM.seal(data, using: fixture.codec.key, authenticating: Data(kind.utf8))
                return try #require(box.combined)
            }
            let rule: [String: Any] = ["id": id.uuidString, "name": "PDFs", "extensions": ["pdf"],
                                       "contains": "", "destination": "Filed", "prefix": "", "enabled": true]
            let folder: [String: Any] = ["id": folderID.uuidString, "path": "/Inbox",
                                         "watching": true, "rules": [rule]]
            let settings = try seal(["folders": [folder], "checkUpdates": false], kind: "configuration-v1")
            let history = try seal(["id": id.uuidString, "date": 100, "folderID": folderID.uuidString,
                                    "ruleName": "PDFs", "source": "a.pdf", "destination": "Filed/a.pdf"],
                                   kind: "activity-v1")
            try db.insertLegacy(settings, into: "settings")
            try db.insertLegacy(history, into: "history")
        }
        let records = try fixture.open().read()
        #expect(try fixture.markerVersion() == StoreFiles.markerVersion)
        let folder = try #require(records.configuration.folders.first)
        #expect(folder.watching)
        #expect(folder.includeExisting != true)
        #expect(folder.rules.first?.extensions == ["pdf"])
        let entry = try #require(records.history.first)
        #expect(entry.id == id)
        #expect(!entry.canUndo)
        #expect(records.intent == nil)
        #expect(records.exclusions.isEmpty)
    }

    @Test(arguments: [1, 2, 3])
    func migratesLegacyRecordsAndReopens(version: Int) throws {
        let fixture = try Fixture()
        let expected = try fixture.writeLegacy(version: version)
        do {
            let store = try fixture.open()
            #expect(try store.read() == expected)
            #expect(try fixture.markerVersion() == StoreFiles.markerVersion)
            let saved = try StoreDatabase(url: fixture.archive(), create: false, readOnly: true)
            #expect(try saved.scalar("PRAGMA user_version") == version)
            #expect(try LegacyStore.read(saved, codec: fixture.codec) == expected)
            try fixture.checkNoPlaintext()
        }
        #expect(try fixture.open().read() == expected)
    }

    @Test func failedMigrationPreservesTheOriginalAndCanBeRetried() throws {
        let fixture = try Fixture()
        let expected = try fixture.writeLegacy(version: 3)
        let bytes = try Data(contentsOf: fixture.files.legacy)
        #expect(throws: StorageError.self) {
            try Store(directory: fixture.directory, filename: fixture.filename) { allowCreation in
                #expect(!allowCreation)
                return SymmetricKey(size: .bits256)
            }
        }
        #expect(try Data(contentsOf: fixture.files.legacy) == bytes)
        #expect(try fixture.markerVersion() == 3)
        #expect(try fixture.open().read() == expected)
    }

    @Test func unreadableAppUpdatesRecordNeverResetsLegacyState() throws {
        let fixture = try Fixture()
        _ = try fixture.writeLegacy(version: 3, updates: Data("invalid update JSON".utf8))
        let bytes = try Data(contentsOf: fixture.files.legacy)
        #expect(throws: StorageError.self) { try fixture.open() }
        #expect(try Data(contentsOf: fixture.files.legacy) == bytes)
        #expect(try fixture.markerVersion() == 3)
    }

    @Test(arguments: [2, 3])
    func unusableLegacyJournalBlocksCutover(version: Int) throws {
        let fixture = try Fixture()
        _ = try fixture.writeLegacy(version: version, journal: .invalid)
        let original = try Data(contentsOf: fixture.files.legacy)
        #expect(throws: StorageError.self) { try fixture.open() }
        #expect(try fixture.markerVersion() == version)
        #expect(try Data(contentsOf: fixture.files.legacy) == original)
    }

    @Test(arguments: [FixtureJournal.staged, .prepared, .undo])
    fileprivate func migratedJournalReconcilesThroughTheFileCoordinator(journal: FixtureJournal) throws {
        let fixture = try Fixture()
        _ = try fixture.writeLegacy(version: 3, journal: journal)
        let repository = FolderRepository(try fixture.open())
        let coordinator = FileCoordinator(repository: repository, files: MigratedEndpoints())
        let result = try #require(try coordinator.reconcile())
        #expect(try repository.records.read().intent == nil)
        switch journal {
        case .staged: #expect(result.error != nil && !result.canUndo)
        case .prepared: #expect(result.error == nil && result.canUndo)
        case .undo: #expect(result.undoneAt != nil && !result.canUndo)
        case .invalid: Issue.record("Invalid journals should fail before cutover.")
        }
        #expect(try repository.history().count { $0.id == result.id } == 1)
        #expect(try coordinator.reconcile() == nil)
    }

    @Test func retryDiscardsTheRegisteredIncompleteMigration() throws {
        let fixture = try Fixture()
        let original = try fixture.writeLegacy(version: 1)
        let files = try fixture.files
        let id = UUID()
        try files.registerMigration(id)
        let staged = try files.prepare(id)
        do {
            let source = try StoreDatabase(url: files.legacy, create: false, readOnly: true)
            let copy = try StoreDatabase(url: staged.appending(component: "Legacy.sqlite"))
            try source.backup(to: copy)
        }
        let store = try fixture.open()
        #expect(try store.read() == original)
        let archive = try fixture.archive()
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        try FolderRepository(store).clearHistory()
        #expect(!FileManager.default.fileExists(atPath: archive.path))
    }

    @Test @MainActor func updatingOneCandidateRewritesOnlyItsPageAndSurvivesReopen() throws {
        let fixture = try Fixture()
        let first = WatchedFolder(path: "/First", watching: true)
        let second = WatchedFolder(path: "/Second", watching: true)
        var config = Configuration()
        config.folders = [first, second]
        let stamp = FileTimestamp(seconds: 1, nanoseconds: 0)
        let snapshot = Snapshot(identity: Identity(device: 1, inode: 2), size: 32,
                                birth: stamp, modified: stamp, changed: stamp)
        let backlog = Dictionary(uniqueKeysWithValues: (0..<10_000).map { ("file-\($0).pdf", snapshot) })
        do {
            let repository = FolderRepository(try fixture.open())
            try repository.commit(config, replacing: Configuration())
            try repository.admit(backlog, in: first)
            #expect(throws: (any Error).self) { try repository.admit(["extra.pdf": snapshot], in: first) }
            #expect(try repository.pending(in: first.id).count == 10_000)
            try repository.admit(["receipt.pdf": snapshot], in: second)
        }
        let firstPages = try fixture.workPages()
        #expect(firstPages.count == 80)
        do {
            let repository = FolderRepository(try fixture.open())
            let later = Snapshot(identity: Identity(device: 1, inode: 3), size: 64,
                                 birth: stamp, modified: stamp, changed: stamp)
            var samples: [Double] = []
            for index in 0..<11 {
                let clock = ContinuousClock()
                let start = clock.now
                try repository.admit(["receipt.pdf": index.isMultiple(of: 2) ? later : snapshot], in: second)
                let elapsed = start.duration(to: clock.now).components
                samples.append(Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15)
            }
            print("Pending queue admission with 10,000 jobs in another folder | median \(samples.sorted()[5]) ms")
            #expect(try repository.pending(in: second.id) == ["receipt.pdf": later])
        }
        let nextPages = try fixture.workPages()
        #expect(Set(firstPages.keys) == Set(nextPages.keys))
        #expect(firstPages.keys.count { firstPages[$0] != nextPages[$0] } == 1)
        let repository = FolderRepository(try fixture.open())
        #expect(try repository.pending(in: first.id) == backlog)
        try repository.admit([:], in: first, removing: ["file-0.pdf"])
        #expect(try repository.pending(in: first.id).count == 9_999)
    }

    @Test func installedStoreNeverRecreatesMissingData() throws {
        let fixture = try Fixture()
        _ = try fixture.writeLegacy(version: 3)
        try fixture.openAndClose()
        let target = try fixture.archive().deletingLastPathComponent().appendingPathComponent("Records.store")
        try FileManager.default.removeItem(at: target)
        #expect(throws: StorageError.self) { try fixture.open() }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test @MainActor func mainActorAndBackgroundCallersShareOneWriter() async throws {
        let fixture = try Fixture()
        let store = try fixture.open()
        let another = try fixture.open()
        let folderID = UUID()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask {
                    let entry = Activity(folderID: folderID, ruleName: "Test", source: "\(index)", destination: "Archive")
                    try another.transaction { $0.history.insert(entry, at: 0) }
                }
            }
            try await group.waitForAll()
        }
        #expect(try store.read().history.count == 20)
        let target = try fixture.archive().deletingLastPathComponent().appendingPathComponent("Records.store")
        try FileManager.default.removeItem(at: target)
        #expect(throws: StorageError.self) { try store.transaction { $0.appUpdates = Data([1]) } }
        #expect(throws: StorageError.self) { try another.read() }
    }

    @Test func interruptedFreshInstallCanContinueWithTheSameGeneration() throws {
        let fixture = try Fixture()
        let id = UUID()
        try fixture.files.write(.installing(id))
        let store = try fixture.open()
        #expect(try store.read() == StoreRecords())
        let marker = try StoreDatabase(url: fixture.files.legacy, create: false, readOnly: true)
        #expect(try fixture.files.marker(in: marker) == .active(id))
    }

    @Test func migratedArchiveRetiresOnlyAfterAnotherSessionVerifiesTheStore() throws {
        let fixture = try Fixture()
        let expected = try fixture.writeLegacy(version: 3)
        do {
            let store = try fixture.open()
            try store.retireLegacyArchiveAfterVerifiedRestart()
        }
        let files = try fixture.files
        let archive = try fixture.archive()
        #expect(FileManager.default.fileExists(atPath: archive.path))
        let generation = try #require(UUID(uuidString: archive.deletingLastPathComponent().lastPathComponent))
        // Simulate a cutover committed by an earlier app process without touching the real Keychain.
        try files.write(.active(generation, migratedBy: UUID()))
        let verified = try fixture.open()
        #expect(try verified.read() == expected)
        try verified.retireLegacyArchiveAfterVerifiedRestart()
        #expect(!FileManager.default.fileExists(atPath: archive.path))
        #expect(try verified.read() == expected)
    }

    @Test @MainActor func missingOptionalRecordFailsClosedOnReopen() throws {
        let fixture = try Fixture()
        _ = try fixture.writeLegacy(version: 3)
        try fixture.openAndClose()
        let target = try fixture.archive().deletingLastPathComponent().appendingPathComponent("Records.store")
        try deleteUpdatesRow(at: target)
        #expect(throws: StorageError.self) { try fixture.open() }
    }

    @Test func authenticatesGenerationAndOrdinalForSwiftDataOnly() throws {
        let fixture = try Fixture()
        let generation = UUID()
        let payload = try fixture.codec.seal("private", kind: .activity, generation: generation, ordinal: 13)
        #expect(try fixture.codec.decode(String.self, from: payload, kind: .activity, generation: generation, ordinal: 13) == "private")
        #expect(throws: StorageError.self) {
            try fixture.codec.decode(String.self, from: payload, kind: .activity, generation: generation, ordinal: 14)
        }
        #expect(throws: StorageError.self) {
            try fixture.codec.decode(String.self, from: payload, kind: .activity, generation: UUID(), ordinal: 13)
        }
        #expect(throws: StorageError.self) {
            try fixture.codec.decode(String.self, from: payload, kind: .activity)
        }
    }

    @Test func historyRetentionAndEditsStillVerifyAfterReopen() throws {
        let fixture = try Fixture()
        let folder = UUID()
        let oldest = (0..<500).map { index in
            Activity(folderID: folder, ruleName: "Invoices", source: "receipt-\(index)", destination: "Archive")
        }
        let latest = Activity(folderID: folder, ruleName: "Invoices", source: "Latest", destination: "Archive")
        let restoredAt = Date(timeIntervalSince1970: 2_000)
        do {
            let store = try fixture.open()
            try store.transaction { $0.history = oldest }
            try store.transaction { $0.intent = Data([0]) }
            try store.transaction {
                $0.intent = nil
                $0.history.insert(latest, at: 0)
                $0.history[50].undoneAt = restoredAt
            }
        }
        let recovered = try fixture.open().read()
        #expect(recovered.history.count == 500)
        #expect(recovered.history.first == latest)
        #expect(recovered.history[50].undoneAt == restoredAt)
        #expect(recovered.history.last == oldest[498])
        #expect(recovered.intent == nil)
    }

    @MainActor private func deleteUpdatesRow(at url: URL) throws {
        let schema = Schema(versionedSchema: LocalStoreSchema.self)
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, migrationPlan: LocalStoreMigrations.self, configurations: [configuration])
        let context = ModelContext(container)
        let rows = try context.fetch(FetchDescriptor<LocalStoreSchema.Record>())
        context.delete(try #require(rows.first { $0.kind == RecordKind.appUpdates.rawValue }))
        try context.save()
    }

    @Test func publicationAndArchiveRemovalFollowTheCommittedHistory() throws {
        let fixture = try Fixture()
        let expected = try fixture.writeLegacy(version: 3)
        let store = try fixture.open()
        let archive = try fixture.archive()
        #expect(FileManager.default.fileExists(atPath: archive.path))

        #expect(throws: StorageError.self) {
            try store.transaction {
                $0.configuration.checkUpdates.toggle()
                $0.history.append($0.history[0])
            }
        }
        #expect(try store.read() == expected)
        #expect(FileManager.default.fileExists(atPath: archive.path))

        try store.transaction { $0.history.removeAll() }
        let reopened = try fixture.open()
        #expect(try reopened.read().history.isEmpty)
        #expect(try reopened.read().configuration == expected.configuration)
        #expect(try reopened.loadAppUpdates() == expected.appUpdates)
        #expect(!FileManager.default.fileExists(atPath: archive.path))
    }
}

private final class Fixture {
    let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let filename = "Fixture.sqlite"
    let codec = StoreCodec(key: SymmetricKey(size: .bits256))

    init() throws { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: directory) }

    var files: StoreFiles { get throws { try StoreFiles(directory: directory, filename: filename) } }

    func open() throws -> Store {
        let key = codec.key
        return try Store(directory: directory, filename: filename, resolveKey: { _ in key })
    }

    func openAndClose() throws { _ = try open() }

    func markerVersion() throws -> Int {
        try StoreDatabase(url: files.legacy, create: false, readOnly: true).scalar("PRAGMA user_version")
    }

    func archive() throws -> URL {
        let files = try files
        let database = try StoreDatabase(url: files.legacy, create: false, readOnly: true)
        let marker = try #require(try files.marker(in: database))
        return files.generation(marker.generation).appendingPathComponent("Legacy.sqlite")
    }

    @MainActor func workPages() throws -> [String: Data] {
        let url = try archive().deletingLastPathComponent().appendingPathComponent("Records.store")
        let schema = Schema(versionedSchema: LocalStoreSchema.self)
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, migrationPlan: LocalStoreMigrations.self, configurations: [configuration])
        let rows = try ModelContext(container).fetch(FetchDescriptor<LocalStoreSchema.Record>())
        return Dictionary(uniqueKeysWithValues: rows.filter {
            $0.kind.hasPrefix(RecordKind.workPage.rawValue + ":")
        }.map { ($0.kind, $0.payload) })
    }

    func writeLegacy(version: Int, updates: Data? = nil, journal: FixtureJournal = .staged) throws -> StoreRecords {
        let database = try StoreDatabase(url: files.legacy)
        var folder = WatchedFolder(path: "/Users/Example/PrivateInbox", watching: true,
                                   rules: [Rule(name: "PrivateInvoice", extensions: ["pdf"], destination: "Tax")])
        let stamp = FolderStamp(inode: 40, seconds: 100, nanos: 500)
        let timestamp = FileTimestamp(seconds: 100, nanoseconds: 700)
        let fingerprint = Snapshot(identity: Identity(device: 1, inode: 100), size: 127, birth: timestamp,
                                   modified: timestamp, changed: timestamp)
        var first = Activity(folderID: folder.id, ruleName: "PrivateInvoice", source: "PrivateDocument", destination: "Tax")
        if version >= 2 {
            folder.selection = stamp
            first.receipt = MoveReceipt(rootPath: folder.path, source: first.source, folder: "Tax", target: first.source,
                                        isExternal: false, original: fingerprint, rootID: Identity(device: 1, inode: 40),
                                        destinationID: Identity(device: 1, inode: 41), rootStamp: stamp,
                                        destinationStamp: stamp, retainedCount: nil, retained: [:]).completed(fingerprint)
        }
        let last = Activity(folderID: folder.id, ruleName: "PrivateInvoice", source: "PrivateDocument-2", destination: "Tax")
        var expected = StoreRecords()
        expected.configuration.folders = [folder]
        expected.history = [last, first]
        try database.transaction {
            try database.execute("PRAGMA user_version = \(version)")
            try database.execute("CREATE TABLE settings(id INTEGER PRIMARY KEY, record BLOB NOT NULL)")
            try database.execute("CREATE TABLE history(id INTEGER PRIMARY KEY, record BLOB NOT NULL)")
            try put(expected.configuration, kind: .configuration, in: "settings", database: database)
            try put(first, kind: .activity, in: "history", database: database)
            try put(last, kind: .activity, in: "history", database: database)
            if version >= 2 {
                try database.execute("CREATE TABLE journal(id INTEGER PRIMARY KEY, record BLOB NOT NULL)")
                try database.execute("CREATE TABLE exclusions(id INTEGER PRIMARY KEY, record BLOB NOT NULL)")
                var pending = Activity(folderID: folder.id, ruleName: "PrivateInvoice",
                                       source: "PrivateDocument-3", destination: "Tax")
                if journal == .prepared {
                    pending.receipt = MoveReceipt(rootPath: folder.path, source: pending.source, folder: "Tax",
                                                  target: pending.source, isExternal: false, original: fingerprint,
                                                  rootID: Identity(device: 1, inode: 40),
                                                  destinationID: Identity(device: 1, inode: 41), rootStamp: stamp,
                                                  destinationStamp: stamp, retainedCount: nil, retained: [:])
                } else if journal == .undo { pending = first }
                let intent = FixtureIntent(entry: pending, reversing: journal == .undo,
                                           stagingSource: journal == .staged ? fingerprint : nil)
                try put(intent, kind: .intent, in: "journal", database: database)
                expected.exclusions = [WatchExclusion(folderID: folder.id, filename: first.source, restored: true, fingerprint: fingerprint)]
                try put(expected.exclusions, kind: .exclusions, in: "exclusions", database: database)
            }
            if version == 3 {
                try database.execute("CREATE TABLE checkpoints(id INTEGER PRIMARY KEY, record BLOB NOT NULL)")
                expected.checkpoints = [WatchBaseline(folderID: folder.id, stamp: stamp, protected: [first.source: FileOrigin(fingerprint)])]
                try put(expected.checkpoints, kind: .checkpoints, in: "checkpoints", database: database)
                try database.execute("CREATE TABLE app_updates(id INTEGER PRIMARY KEY, record BLOB NOT NULL)")
                var updateRecord = AppUpdateRecord()
                updateRecord.cadence = .manual
                let app = InstalledApp(url: URL(filePath: "/Applications/PrivateApp.app"), bundleID: "test.app", name: "PrivateApp",
                                       version: "1.0", build: "10", available: "2.0", route: .review)
                updateRecord.apps = [app]
                updateRecord.inProgress = app
                let data = try updates ?? JSONEncoder().encode(updateRecord)
                expected.appUpdates = data
                try put(data, kind: .appUpdates, in: "app_updates", database: database)
            }
        }
        if version >= 2 {
            let journal = try SQLiteStatement(database.handle, "SELECT record FROM journal WHERE id = 1")
            try #require(try journal.step())
            expected.intent = try codec.unseal(journal.data(), kind: .intent)
        }
        return expected
    }

    private func put(_ payload: some Encodable, kind: RecordKind, in table: String, database: StoreDatabase) throws {
        try database.insertLegacy(codec.seal(payload, kind: kind), into: table)
    }

    func checkNoPlaintext() throws {
        let files = try #require(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]))
        for case let url as URL in files where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            let bytes = try Data(contentsOf: url)
            #expect(bytes.range(of: Data("PrivateApp".utf8).base64EncodedData()) == nil)
            for marker in ["PrivateInbox", "PrivateInvoice", "PrivateDocument", "PrivateApp"] {
                #expect(bytes.range(of: Data(marker.utf8)) == nil)
            }
        }
    }
}

private enum FixtureJournal: Sendable { case staged, prepared, undo, invalid }

private struct MigratedEndpoints: FileEffects {
    func prepare(_ plan: Plan, in folder: WatchedFolder) throws -> MoveReceipt { throw unexpectedEffect() }
    func perform(_ receipt: MoveReceipt) throws -> MoveReceipt { throw unexpectedEffect() }
    func undo(_ receipt: MoveReceipt) throws { throw unexpectedEffect() }
    func preview(_ folder: WatchedFolder, only names: Set<String>) throws -> [Plan] { throw unexpectedEffect() }
    func recover(_ receipt: MoveReceipt) throws -> MoveReceipt? { receipt.completed(receipt.original) }
    func recoveredUndo(_ receipt: MoveReceipt) throws -> Bool { true }
    func matches(_ original: Snapshot, _ name: String, in folder: WatchedFolder) -> Bool { true }
    func isCurrent(_ exclusion: WatchExclusion, in folder: WatchedFolder) throws -> Bool { true }
    func exclusion(_ folder: WatchedFolder, name: String, restored: Bool) throws -> WatchExclusion? {
        let stamp = FileTimestamp(seconds: 100, nanoseconds: 700)
        let file = Snapshot(identity: Identity(device: 1, inode: 100), size: 127, birth: stamp, modified: stamp, changed: stamp)
        return WatchExclusion(folderID: folder.id, filename: name, restored: restored, fingerprint: file)
    }
    private func unexpectedEffect() -> StorageError {
        Issue.record("Legacy recovery attempted a new file operation.")
        return StorageError("Unexpected file operation.")
    }
}

private extension StoreDatabase {
    func insertLegacy(_ record: Data, into table: String) throws {
        let hex = record.map { String(format: "%02x", $0) }.joined()
        try execute("INSERT INTO \(table)(record) VALUES (X'\(hex)')")
    }
}

private struct FixtureIntent: Codable {
    let entry: Activity
    let reversing: Bool
    let stagingSource: Snapshot?
}
