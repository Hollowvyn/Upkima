import AppUpdatesFeature
import Darwin
@testable import FolderFeatures
@testable import FolderRules
import Foundation
import LocalStore
import MacFileSystem
import RuleApplication
import RuleCore
import Testing

@MainActor
struct AutomationIntegrationTests {
    private func waitFor(_ condition: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while try !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(try condition(), "Timed out waiting for the committed operation")
    }

    private func watch(_ url: URL) throws -> WatchedFolder {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var folder = try WatchedFolder.selected(path: url.path)
        folder.watching = true
        folder.rules = [Rule(name: "Receipts", extensions: ["pdf"], destination: "Old")]
        return folder
    }

    @Test(arguments: [true, false])
    func editorHoldsOneFolderDuringAnotherMoveAndAppScan(save: Bool) async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        let desktop = root.appending(component: "Desktop")
        let a = try watch(inbox)
        let b = try watch(desktop)
        var configuration = Configuration()
        configuration.folders = [a, b]
        let session = AppSession(directory: root.appending(component: "Store"), testing: true)
        let store = try Store(directory: session.directory, testing: true)
        try FolderRepository(store).commit(configuration, replacing: Configuration())
        await session.open()
        defer { session.runtime?.shutdown() }
        try #require(session.active == [a.id, b.id])
        let repository = try #require(session.repository)
        let rule = a.rules[0]
        session.editRule(rule, in: a.id)
        let token = try #require(session.editSession?.id)
        let stale = session.screen(for: a)
        let presentation = try #require(session.presentedSheet?.id)
        let held = inbox.appending(component: "Held.pdf")
        try Data("one".utf8).write(to: held)
        try Data("two".utf8).write(to: desktop.appending(component: "Background.pdf"))
        try await waitFor {
            try repository.pending(in: a.id)["Held.pdf"] != nil &&
            session.history.contains { $0.folderID == b.id && $0.error == nil } && !session.appUpdates.isScanning
        }
        #expect(!session.appUpdates.apps.isEmpty)
        #expect(session.selection == a.id && session.editSession?.id == token)
        #expect(FileManager.default.fileExists(atPath: held.path))
        var draft = rule
        draft.destination = "../Escape"
        #expect(throws: (any Error).self) { try session.saveRule(draft) }
        #expect(session.editSession?.id == token)
        #expect(session.history.count == 1)
        draft.destination = "New"
        if save { try #require(try session.saveRule(draft)) }
        session.sheet = nil
        try await waitFor { session.history.count == 2 }
        let target = inbox.appending(path: save ? "New/Held.pdf" : "Old/Held.pdf")
        #expect(try Data(contentsOf: target) == Data("one".utf8))
        #expect(try repository.pending(in: a.id).isEmpty)
        #expect(session.selection == a.id)
        session.newRule()
        session.dismissSheet(presentation)
        #expect(session.sheet != nil)
        #expect(throws: StorageError.self) { try stale.save(rule, nil) }
        #expect(session.editSession?.id != token)
        session.sheet = nil
    }

    @Test func failedSaveAllowsCorrectionAndSuccessfulSaveIsOneShot() {
        let rule = Rule(name: "File", extensions: ["pdf"], destination: "Filed")
        let folder = WatchedFolder(path: "/Inbox", rules: [rule])
        var attempts = 0
        let editor = RuleEditorViewModel(original: rule, folder: folder, watching: true) { _, mode in
            attempts += 1
            #expect(mode == nil)
            if attempts == 1 { throw StorageError("Try again") }
        }
        editor.send(.save)
        #expect(!editor.saved && editor.problem == "Try again")
        var draft = editor.draft
        draft.rule.destination = "Updated"
        editor.send(.edit(draft))
        editor.send(.save)
        editor.send(.save)
        #expect(editor.saved && editor.problem == nil && editor.draft.rule.destination == "Updated")
        #expect(attempts == 2)
    }

    @Test func replacedFileCannotChangeFreshPreviewWithAStaleRow() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try watch(root)
        let url = root.appending(component: "Reused.pdf")
        try Data([1]).write(to: url)
        let old = try #require(Engine.review(folder).plans.first)
        try Data([2, 3]).write(to: url, options: .atomic)
        let fresh = try await PreviewSelection.prepare(Engine.review(folder))
        fresh.setSelected(old, selected: false)
        #expect(!fresh.isSelected(old))
        #expect(fresh.selectedCount == 1)
    }

    // Run separately to keep fixture creation and memory sampling out of the default suite.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TEST_JOURNALED_BURST"] == "1"))
    func journaledBurst() async throws {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(component: "Inbox")
        let archive = inbox.appending(component: "Old")
        let folder = try watch(inbox)
        let arrivals = (0..<524).map { "invoice-\($0).pdf" }
        let occupied = Set(arrivals.prefix(12))
        try await Task.detached {
            try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: false)
            for name in occupied { try Data([42]).write(to: archive.appending(component: name)) }
            for index in 0..<9_475 { try Data().write(to: inbox.appending(component: "prior-\(index).pdf")) }
        }.value
        var configuration = Configuration()
        configuration.folders = [folder]
        let session = AppSession(directory: root.appending(component: "Store"), testing: true)
        let store = try Store(directory: session.directory, testing: true)
        try FolderRepository(store).commit(configuration, replacing: Configuration())
        let start = ContinuousClock.now
        await session.open()
        defer { session.runtime?.shutdown() }
        try #require(session.active == [folder.id])
        let activated = ContinuousClock.now
        try await Task.detached {
            for name in arrivals { try Data(name.utf8).write(to: inbox.appending(component: name)) }
        }.value
        let repository = try #require(session.repository)
        let deadline = activated + .seconds(90)
        while ContinuousClock.now < deadline && session.failure == nil {
            if session.history.count == 500, try repository.pending(in: folder.id).isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let end = ContinuousClock.now
        try #require(session.failure == nil)
        try #require(try repository.pending(in: folder.id).isEmpty)
        try #require(session.history.count == 500)
        let snapshot = try store.read()
        #expect(snapshot.intent == nil)
        #expect(snapshot.history == session.history)
        #expect(Set(snapshot.exclusions.map(\.filename)) == occupied)
        for name in arrivals {
            let expected = occupied.contains(name) ? Data([42]) : Data(name.utf8)
            #expect(try Data(contentsOf: archive.appending(component: name)) == expected)
            #expect(FileManager.default.fileExists(atPath: inbox.appending(component: name).path) == occupied.contains(name))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.path).count == 9_488)
        var usage = rusage()
        try #require(getrusage(RUSAGE_SELF, &usage) == 0)
        print("Journaled 10,000 entries | activate \(start.duration(to: activated)) | 512 moves + 12 blocked " +
              "including settle \(activated.duration(to: end)) | peak RSS \(usage.ru_maxrss / 1_048_576) MiB")
    }
}
