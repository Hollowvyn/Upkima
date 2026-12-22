import CryptoKit
import Foundation
import XCTest
@testable import RuleCore
@testable import RuleStorage

final class StoreTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private func entry(_ index: Int) -> Activity {
        Activity(folderID: UUID(), ruleName: "Invoices", source: "PrivateDocument-\(index).pdf",
                 destination: "Tax/PrivateDocument-\(index).pdf")
    }

    func testConfigurationAndHistorySurviveReopenWithoutPlaintext() throws {
        var configuration = Configuration()
        configuration.folders = [WatchedFolder(path: "/Users/Example/PrivateInbox", rules: [
            Rule(name: "Invoices", extensions: ["pdf"], destination: "Tax")
        ])]
        configuration.checkUpdates = true
        let first = entry(0)
        let second = entry(1)
        do {
            let store = try Store(directory: directory, testing: true)
            XCTAssertEqual(try store.load(), Configuration())
            XCTAssertEqual(try store.history(), [])
            try store.save(configuration)
            try store.append([first, second])
        }

        let bytes = try Data(contentsOf: directory.appendingPathComponent("Testing.sqlite"))
        for text in ["PrivateDocument", "PrivateInbox", "Invoices"] {
            XCTAssertNil(bytes.range(of: Data(text.utf8)))
        }

        let reopened = try Store(directory: directory, testing: true)
        XCTAssertEqual(try reopened.load(), configuration)
        XCTAssertEqual(try reopened.history(), [second, first])
        try reopened.clearHistory()
        XCTAssertEqual(try reopened.history(), [])
        XCTAssertEqual(try reopened.load(), configuration)
    }

    func testBatchRetentionKeepsLatest500AcrossTransactions() throws {
        let store = try Store(directory: directory, testing: true)
        let entries = (0..<520).map(entry)
        try store.append(Array(entries.prefix(510)))
        try store.append(Array(entries.suffix(10)))
        XCTAssertEqual(try store.history(), Array(entries.suffix(500).reversed()))
    }

    func testAppUpdateDataStaysEncryptedAndSeparateFromFolderSettings() throws {
        let record = Data("ApplicationInventory-PrivateApp".utf8)
        let config = Configuration()
        do {
            let store = try Store(directory: directory, testing: true)
            XCTAssertNil(try store.loadAppUpdates())
            try store.saveAppUpdates(record)
            XCTAssertEqual(try store.load(), config)
        }
        let bytes = try Data(contentsOf: directory.appendingPathComponent("Testing.sqlite"))
        XCTAssertNil(bytes.range(of: record))
        let reopened = try Store(directory: directory, testing: true)
        XCTAssertEqual(try reopened.loadAppUpdates(), record)
        XCTAssertEqual(try reopened.load(), config)
        XCTAssertEqual(try reopened.history(), [])
    }

    func testMissingOrWrongKeyDoesNotReplaceExistingRecords() throws {
        let filename = "Testing.sqlite"
        let saved = entry(1)
        try Store(directory: directory, testing: true).append([saved])

        XCTAssertThrowsError(try Store(directory: directory, filename: filename) { allowCreation in
            XCTAssertFalse(allowCreation)
            throw StorageError("Simulated missing key")
        })
        XCTAssertThrowsError(try Store(directory: directory, filename: filename) { _ in
            SymmetricKey(size: .bits256)
        })
        let store = try Store(directory: directory, testing: true)
        XCTAssertEqual(try store.history(), [saved])
    }

    func testRefusesLinkToAnotherDatabase() throws {
        let other = directory.appendingPathComponent("Other")
        let original = try Store(directory: other, testing: true)
        let saved = entry(0)
        try original.append([saved])
        try FileManager.default.createSymbolicLink(
            at: directory.appendingPathComponent("Testing.sqlite"),
            withDestinationURL: other.appendingPathComponent("Testing.sqlite")
        )
        XCTAssertThrowsError(try Store(directory: directory, testing: true))
        XCTAssertEqual(try original.history(), [saved])
    }

    func testUnknownSchemaIsPreserved() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("Testing.sqlite")
        let initial = Data("A different file".utf8)
        try initial.write(to: url)
        XCTAssertThrowsError(try Store(directory: directory, testing: true))
        XCTAssertEqual(try Data(contentsOf: url), initial)
    }

    func testFailedBatchRollsBackAndReleasesLock() throws {
        let store = try Store(directory: directory, testing: true)
        let first = entry(0)
        let invalid = Activity(date: Date(timeIntervalSinceReferenceDate: .infinity), folderID: UUID(),
                               ruleName: "Invalid", source: "a", destination: "b")
        XCTAssertThrowsError(try store.append([first, invalid]))
        XCTAssertEqual(try store.history(), [])
        try store.append([first])
        XCTAssertEqual(try store.history(), [first])
    }
}
