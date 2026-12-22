import CryptoKit
import Foundation
import RuleApplication
import RuleCore
import SwiftData
import Testing
@testable import AppUpdates
@testable import LocalStore

@Suite struct LocalStoreTests {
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

    func writeLegacy(version: Int, updates: Data? = nil) throws -> StoreRecords {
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
                let intent = FixtureIntent(entry: last, reversing: false)
                try put(intent, kind: .intent, in: "journal", database: database)
                expected.exclusions = [WatchExclusion(folderID: folder.id, filename: first.source, restored: true, fingerprint: fingerprint)]
                try put(expected.exclusions, kind: .exclusions, in: "exclusions", database: database)
            }
            if version == 3 {
                try database.execute("CREATE TABLE checkpoints(id INTEGER PRIMARY KEY, record BLOB NOT NULL)")
                expected.checkpoints = [WatchBaseline(folderID: folder.id, stamp: stamp, observed: [first.source: fingerprint])]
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
        try SQLiteStatement(database.handle, "INSERT INTO \(table)(record) VALUES (?)").run(codec.seal(payload, kind: kind))
    }

    func checkNoPlaintext() throws {
        let files = try #require(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]))
        for case let url as URL in files where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            let bytes = try Data(contentsOf: url)
            for marker in ["PrivateInbox", "PrivateInvoice", "PrivateDocument", "PrivateApp"] {
                #expect(bytes.range(of: Data(marker.utf8)) == nil)
            }
        }
    }
}

private struct FixtureIntent: Codable {
    let entry: Activity
    let reversing: Bool
}
