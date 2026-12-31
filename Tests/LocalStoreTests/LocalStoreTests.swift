import CryptoKit
import Foundation
import RuleApplication
import RuleCore
import SwiftData
import Testing
@testable import AppUpdates
@testable import LocalStore

@Suite struct LocalStoreTests {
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

    @Test(arguments: [1, 2, 3])
    func migratesLegacyRecordsAndReopens(version: Int) throws {
        let fixture = try Fixture()
        let expected = try fixture.writeLegacy(version: version)
        try fixture.openAndClose()
        #expect(try fixture.markerVersion() > 3)
        let saved = try StoreDatabase(url: fixture.archive(), create: false, readOnly: true)
        #expect(try LegacyStore.read(saved, codec: fixture.codec) == expected)
        try fixture.checkNoPlaintext()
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

    @Test func unusableLegacyJournalBlocksCutover() throws {
        let fixture = try Fixture()
        _ = try fixture.writeLegacy(version: 3, journal: .invalid)
        let original = try Data(contentsOf: fixture.files.legacy)
        #expect(throws: StorageError.self) { try fixture.open() }
        #expect(try Data(contentsOf: fixture.files.legacy) == original)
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
        #expect(try fixture.open().read() == original)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
    }

    @Test func fullQueuePersistsWithoutBlockingOtherFolders() throws {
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
            try repository.admit(["receipt.pdf": snapshot], in: second)
        }
        let replacement = Snapshot(identity: Identity(device: 1, inode: 3), size: 64,
                                   birth: stamp, modified: stamp, changed: stamp)
        do {
            let repository = FolderRepository(try fixture.open())
            try repository.admit(["receipt.pdf": replacement], in: second)
        }
        let repository = FolderRepository(try fixture.open())
        #expect(try repository.pending(in: first.id) == backlog)
        #expect(try repository.pending(in: second.id) == ["receipt.pdf": replacement])
    }

    @Test func installedStoreNeverRecreatesMissingData() throws {
        let fixture = try Fixture()
        _ = try fixture.writeLegacy(version: 3)
        let target: URL
        do {
            let store = try fixture.open()
            target = try fixture.recordsFile()
            try FileManager.default.removeItem(at: target)
            #expect(throws: StorageError.self) { try store.read() }
            #expect(throws: StorageError.self) { try store.saveAppUpdates(Data([1])) }
        }
        #expect(throws: StorageError.self) { try fixture.open() }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test @MainActor func concurrentStoreHandlesDoNotLoseHistory() async throws {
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
        #expect(try Set(store.read().history.map(\.source)) == Set((0..<20).map { String($0) }))
    }

    @Test func lastStoreHandleReleasesOwnershipDuringConcurrentReopen() async throws {
        let fixture = try Fixture()
        let directory = fixture.directory
        let filename = fixture.filename
        let key = fixture.codec.key
        let payload = Data("Synthetic archive history".utf8)
        try fixture.open().saveAppUpdates(payload)

        // Repeatedly cross the last-handle boundary, with opens on different
        // tasks racing other handles' final releases in the same process.
        for _ in 0..<16 {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<3 {
                    group.addTask {
                        let store = try Store(directory: directory, filename: filename, resolveKey: { _ in key })
                        #expect(try store.loadAppUpdates() == payload)
                    }
                }
                try await group.waitForAll()
            }
        }
        #expect(try fixture.open().loadAppUpdates() == payload)
    }

    @Test func finalHandleUnlocksSynchronouslyAndFailedAuthenticationDoesNotRetainOwnership() throws {
        let fixture = try Fixture()
        let payload = Data("Synthetic application history".utf8)
        let lockURL = try fixture.files.lock
        func exerciseHandles() throws {
            var first: Store? = try fixture.open()
            var second: Store? = try fixture.open()
            try first?.saveAppUpdates(payload)
            #expect(try second?.loadAppUpdates() == payload)
            #expect(throws: StorageError.self) { try StoreOwnership(lockURL) }

            // Failed authentication on a shared handle must not increment
            // its reference count.
            #expect(throws: StorageError.self) {
                try Store(directory: fixture.directory, filename: fixture.filename) { _ in SymmetricKey(size: .bits256) }
            }
            first = nil
            #expect(throws: StorageError.self) { try StoreOwnership(lockURL) }
            #expect(try second?.loadAppUpdates() == payload)
            second = nil
        }
        try exerciseHandles()
        // No retry or delay. An independently opened file descriptor must
        // be able to acquire the exclusive ownership lock immediately.
        let independent = try StoreOwnership(lockURL)
        independent.release()

        // A failed open with no shared owner must also release that lock.
        #expect(throws: StorageError.self) {
            try Store(directory: fixture.directory, filename: fixture.filename) { _ in SymmetricKey(size: .bits256) }
        }
        let afterFailure = try StoreOwnership(lockURL)
        afterFailure.release()
        #expect(try fixture.open().loadAppUpdates() == payload)
    }

    @Test func theSameStoreThroughADataVolumeAliasSharesOneOwner() throws {
        let fixture = try Fixture()
        let files = try fixture.files
        let canonical = files.legacy.deletingLastPathComponent()
        let alias = URL(fileURLWithPath: "/System/Volumes/Data" + canonical.path, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: alias.path, isDirectory: &isDirectory), isDirectory.boolValue else { return }
        let aliasedFiles = try StoreFiles(directory: alias, filename: fixture.filename)
        #expect(aliasedFiles.rootIdentity == files.rootIdentity)

        let original = try fixture.open()
        let payload = Data("Same physical store".utf8)
        try original.saveAppUpdates(payload)
        let key = fixture.codec.key
        let another = try Store(directory: alias, filename: fixture.filename) { _ in key }
        #expect(try another.loadAppUpdates() == payload)
        let second = Data("Updated through the alias".utf8)
        try another.saveAppUpdates(second)
        #expect(try original.loadAppUpdates() == second)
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
        let target = try fixture.recordsFile()
        try deleteRecord(.appUpdates, at: target)
        #expect(throws: StorageError.self) { try fixture.open() }
    }

    @Test func applicationJournalPersistsIndependentlyOfFolderActivityAndRejectsStaleWriters() throws {
        let fixture = try Fixture()
        let pending = Data("PrivateApplicationManagement".utf8)
        let later = Data("Verified application move".utf8)
        let updates = Data([1, 2, 3])
        let folder = UUID()
        do {
            let store = try fixture.open()
            #expect(try store.loadApplicationManagement() == nil)
            try store.saveApplicationManagement(pending, replacing: nil)
            #expect(throws: StorageError.self) { try store.saveApplicationManagement(later, replacing: nil) }
            #expect(try store.loadApplicationManagement() == pending)
            try store.saveAppUpdates(updates)
            try store.transaction { state in
                state.history = (0..<501).map { Activity(folderID: folder, ruleName: "File", source: "receipt-\($0)", destination: "Filed") }
            }
            #expect(try store.read().history.count == 500)
            #expect(try store.loadApplicationManagement() == pending)
            try FolderRepository(store).clearHistory()
            #expect(try store.loadApplicationManagement() == pending)
        }
        try fixture.checkNoPlaintext()
        let reopened = try fixture.open()
        #expect(try reopened.loadApplicationManagement() == pending)
        #expect(try reopened.loadAppUpdates() == updates)
        #expect(try reopened.read().history.isEmpty)
        try reopened.saveApplicationManagement(later, replacing: pending)
        #expect(try reopened.loadApplicationManagement() == later)
        #expect(throws: StorageError.self) { try reopened.saveApplicationManagement(pending, replacing: pending) }
    }

    @Test @MainActor func missingApplicationJournalRecordFailsManifestVerificationOnReopen() throws {
        let fixture = try Fixture()
        do {
            let store = try fixture.open()
            try store.saveApplicationManagement(Data([1, 2, 3]), replacing: nil)
        }
        try deleteRecord(.applicationManagement, at: fixture.recordsFile())
        #expect(throws: StorageError.self) { try fixture.open() }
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

    @MainActor private func deleteRecord(_ kind: RecordKind, at url: URL) throws {
        let schema = Schema(versionedSchema: LocalStoreSchema.self)
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, migrationPlan: LocalStoreMigrations.self, configurations: [configuration])
        let context = ModelContext(container)
        let rows = try context.fetch(FetchDescriptor<LocalStoreSchema.Record>())
        context.delete(try #require(rows.first { $0.kind == kind.rawValue }))
        try context.save()
    }

    @Test func failedHistoryWriteRollsBackAndClearingHistoryPreservesOtherRecords() throws {
        let fixture = try Fixture()
        let expected = try fixture.writeLegacy(version: 3, journal: .none)
        let archive: URL
        do {
            let store = try fixture.open()
            archive = try fixture.archive()
            #expect(throws: StorageError.self) {
                try store.transaction {
                    $0.configuration.checkUpdates.toggle()
                    $0.history.append($0.history[0])
                }
            }
            #expect(try store.read() == expected)
        }
        #expect(FileManager.default.fileExists(atPath: archive.path))

        var cleared = expected
        let previousUpdates = try #require(expected.appUpdates)
        var updates = try JSONDecoder().decode(AppUpdateRecord.self, from: previousUpdates)
        updates.cadence = .daily
        let updatedData = try JSONEncoder().encode(updates)
        do {
            let store = try fixture.open()
            #expect(try store.read() == expected)
            try store.saveAppUpdates(updatedData)
            cleared.appUpdates = updatedData
            #expect(try store.read() == cleared)
            try FolderRepository(store).clearHistory()
        }
        cleared.history = []
        #expect(try fixture.open().read() == cleared)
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
        try generationDirectory().appendingPathComponent("Legacy.sqlite")
    }

    func recordsFile() throws -> URL {
        try generationDirectory().appendingPathComponent("Records.store")
    }

    private func generationDirectory() throws -> URL {
        let files = try files
        let database = try StoreDatabase(url: files.legacy, create: false, readOnly: true)
        let marker = try #require(try files.marker(in: database))
        return files.generation(marker.generation)
    }

    private func writeLegacyVersionOne() throws -> StoreRecords {
        let folderID = UUID()
        let ruleID = UUID()
        let activityID = UUID()
        let rule = Rule(id: ruleID, name: "PrivateInvoice", extensions: ["pdf"], destination: "Tax")
        var configuration = Configuration()
        configuration.folders = [WatchedFolder(id: folderID, path: "/PrivateInbox", watching: true, rules: [rule])]
        let activity = Activity(id: activityID, date: Date(timeIntervalSinceReferenceDate: 100),
                                folderID: folderID, ruleName: "PrivateInvoice",
                                source: "PrivateDocument.pdf", destination: "Tax/PrivateDocument.pdf")
        let database = try StoreDatabase(url: files.legacy)
        try database.execute("CREATE TABLE settings(id INTEGER PRIMARY KEY CHECK(id=1), record BLOB NOT NULL)")
        try database.execute("CREATE TABLE history(id INTEGER PRIMARY KEY, record BLOB NOT NULL)")
        try database.execute("PRAGMA user_version = 1")

        // Encode the original fields explicitly so new model properties cannot silently change this fixture.
        func seal(_ json: [String: Any], kind: String) throws -> Data {
            let data = try JSONSerialization.data(withJSONObject: json)
            let box = try AES.GCM.seal(data, using: codec.key, authenticating: Data(kind.utf8))
            return try #require(box.combined)
        }
        let ruleFields: [String: Any] = ["id": ruleID.uuidString, "name": "PrivateInvoice", "extensions": ["pdf"],
                                         "contains": "", "destination": "Tax", "prefix": "", "enabled": true]
        let folderFields: [String: Any] = ["id": folderID.uuidString, "path": "/PrivateInbox",
                                           "watching": true, "rules": [ruleFields]]
        let settings = try seal(["folders": [folderFields], "checkUpdates": false], kind: "configuration-v1")
        let history = try seal(["id": activityID.uuidString, "date": 100, "folderID": folderID.uuidString,
                                "ruleName": "PrivateInvoice", "source": "PrivateDocument.pdf",
                                "destination": "Tax/PrivateDocument.pdf"], kind: "activity-v1")
        try database.insertLegacy(settings, into: "settings")
        try database.insertLegacy(history, into: "history")
        return StoreRecords(configuration: configuration, history: [activity])
    }

    func writeLegacy(version: Int, updates: Data? = nil, journal: FixtureJournal = .staged) throws -> StoreRecords {
        if version == 1 { return try writeLegacyVersionOne() }
        let database = try StoreDatabase(url: files.legacy)
        var folder = WatchedFolder(path: "/Users/Example/PrivateInbox", watching: true,
                                   rules: [Rule(name: "PrivateInvoice", extensions: ["pdf"], destination: "Tax")])
        let stamp = FolderStamp(inode: 40, seconds: 100, nanos: 500)
        let timestamp = FileTimestamp(seconds: 100, nanoseconds: 700)
        let fingerprint = Snapshot(identity: Identity(device: 1, inode: 100), size: 127, birth: timestamp,
                                   modified: timestamp, changed: timestamp)
        var first = Activity(folderID: folder.id, ruleName: "PrivateInvoice", source: "PrivateDocument", destination: "Tax")
        folder.selection = stamp
        first.receipt = MoveReceipt(rootPath: folder.path, source: first.source, folder: "Tax", target: first.source,
                                    isExternal: false, original: fingerprint, rootID: Identity(device: 1, inode: 40),
                                    destinationID: Identity(device: 1, inode: 41), rootStamp: stamp,
                                    destinationStamp: stamp, retainedCount: nil, retained: [:]).completed(fingerprint)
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
            try database.execute("CREATE TABLE journal(id INTEGER PRIMARY KEY, record BLOB NOT NULL)")
            try database.execute("CREATE TABLE exclusions(id INTEGER PRIMARY KEY, record BLOB NOT NULL)")
            if journal != .none {
                let pending = Activity(folderID: folder.id, ruleName: "PrivateInvoice",
                                       source: "PrivateDocument-3", destination: "Tax")
                let intent = FixtureIntent(entry: pending, reversing: false,
                                           stagingSource: journal == .staged ? fingerprint : nil)
                try put(intent, kind: .intent, in: "journal", database: database)
            }
            expected.exclusions = [WatchExclusion(folderID: folder.id, filename: first.source, restored: true, fingerprint: fingerprint)]
            try put(expected.exclusions, kind: .exclusions, in: "exclusions", database: database)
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
        if journal != .none {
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
            for marker in ["PrivateInbox", "PrivateInvoice", "PrivateDocument", "PrivateApp", "PrivateApplicationManagement"] {
                #expect(bytes.range(of: Data(marker.utf8)) == nil)
            }
            #expect(bytes.range(of: Data("PrivateApplicationManagement".utf8).base64EncodedData()) == nil)
        }
    }
}

private enum FixtureJournal { case none, staged, invalid }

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
