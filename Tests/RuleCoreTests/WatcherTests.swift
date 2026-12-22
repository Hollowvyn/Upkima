import RuleApplication
import Foundation
@testable import RuleCore
@testable import MacFileSystem
import LocalStore
import Testing

@MainActor
final class WatchFixture {
    let folder: WatchedFolder
    let directory: URL
    var deliveries: [Set<String>] = []
    var issues: [String] = []

    lazy var watcher = ArrivalWatcher(
        onArrival: { [weak self] id, files in
            guard let self, id == folder.id else { return }
            deliveries.append(files)
        },
        onIssue: { [weak self] _, message in self?.issues.append(message) }
    )

    init() throws {
        let path = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(path) }
        let url = URL(filePath: String(cString: path), directoryHint: .isDirectory)
            .appending(component: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        directory = url
        folder = WatchedFolder(path: url.path, watching: true, rules: [
            Rule(name: "File receipts", extensions: ["pdf"], destination: "Receipts", prefix: "paid-")
        ])
    }

    func cleanup() throws {
        watcher.stop(folder.id)
        try FileManager.default.removeItem(at: directory)
    }

    func write(_ name: String, value: String = "receipt") throws {
        try Data(value.utf8).write(to: directory.appending(component: name))
    }

    func wait(until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !ready() && issues.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(ready(), "Watcher timed out or failed: \(issues)")
    }
}

@Test @MainActor func watchPreviewAndApplyOnlyNewFiles() async throws {
    let fixture = try WatchFixture()
    defer { try? fixture.cleanup() }
    let storage = fixture.directory.appending(component: "AppData", directoryHint: .isDirectory)
    let store = try Store(directory: storage, testing: true)
    var config = Configuration()
    config.folders = [fixture.folder]
    try store.save(config)
    let folder = try #require(try store.load().folders.first)
    try fixture.write("old.pdf")
    try await fixture.watcher.start(folder)
    try fixture.write("old.pdf", value: "edit to existing file")
    try fixture.write(".hidden.pdf")
    try fixture.write("unfinished.pdf.part")
    try fixture.write("unfinished.pdf", value: "")
    try Data("nested".utf8).write(to: storage.appending(component: "ignored.pdf"))
    try FileManager.default.createSymbolicLink(
        at: fixture.directory.appending(component: "alias.pdf"),
        withDestinationURL: fixture.directory.appending(component: "old.pdf")
    )
    try fixture.write("invoice.PDF")
    try await Task.sleep(for: .milliseconds(600))
    #expect(fixture.deliveries.isEmpty)
    let secondWrite = ContinuousClock.now
    try fixture.write("invoice.PDF", value: "second write")
    try await fixture.wait { !fixture.deliveries.isEmpty }
    #expect(secondWrite.duration(to: .now) >= .milliseconds(1500))
    #expect(fixture.deliveries == [["invoice.PDF"]])
    let names = try #require(fixture.deliveries.first)
    let plans = try Engine.preview(folder, only: names)
    let plan = try #require(plans.first)
    #expect(!FileManager.default.fileExists(atPath: plan.destination.path))
    #expect(try store.history().isEmpty)
    try #require(fixture.watcher.isCurrent(folderID: folder.id, filename: plan.source.lastPathComponent))
    try Engine.apply(plan)
    try store.append([Activity(folderID: folder.id, ruleName: plan.ruleName,
                               source: plan.source.lastPathComponent,
                               destination: plan.destination.lastPathComponent)])
    let log = try Store(directory: storage, testing: true).history()
    #expect(log.count == 1)
    #expect(log.first?.source == "invoice.PDF")
    #expect(log.first?.destination == "paid-invoice.PDF")
    #expect(log.first?.ruleName == "File receipts")
    #expect(!FileManager.default.fileExists(atPath: plan.source.path))
    #expect(try String(contentsOf: plan.destination, encoding: .utf8) == "second write")
    #expect(plan.destination.lastPathComponent == "paid-invoice.PDF")
    #expect(FileManager.default.fileExists(atPath: fixture.directory.appending(component: "old.pdf").path))
}

@Test @MainActor func changedDeliveriesSettleAgainAndStopCancels() async throws {
    let fixture = try WatchFixture()
    defer { try? fixture.cleanup() }
    let id = fixture.folder.id
    try await fixture.watcher.start(fixture.folder)
    try fixture.write("new.pdf")
    try await fixture.wait { fixture.deliveries.count == 1 }
    try fixture.write("new.pdf", value: "revised receipt")
    #expect(!fixture.watcher.isCurrent(folderID: id, filename: "new.pdf"))
    try await fixture.wait { fixture.deliveries.count == 2 }
    #expect(fixture.watcher.isCurrent(folderID: id, filename: "new.pdf"))
    try fixture.write("pending.pdf")
    try await Task.sleep(for: .milliseconds(700))
    fixture.watcher.stop(id)
    #expect(!fixture.watcher.isCurrent(folderID: id, filename: "new.pdf"))
    try fixture.write("while-paused.pdf")
    try await fixture.watcher.start(fixture.folder)
    try fixture.write("after-resume.pdf")
    try await fixture.wait { fixture.deliveries.count >= 3 }
    #expect(fixture.deliveries == [["new.pdf"], ["new.pdf"], ["after-resume.pdf"]])
}

@Test @MainActor func replacingRootStopsMonitoring() async throws {
    let fixture = try WatchFixture()
    defer { try? fixture.cleanup() }
    try await fixture.watcher.start(fixture.folder)
    let moved = fixture.directory.deletingLastPathComponent().appending(component: UUID().uuidString)
    try FileManager.default.moveItem(at: fixture.directory, to: moved)
    defer { try? FileManager.default.removeItem(at: moved) }
    try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: false)
    try fixture.write("unrelated.pdf")
    try await fixture.wait { !fixture.issues.isEmpty }
    #expect(fixture.deliveries.isEmpty)
}

@Test @MainActor func symlinkCannotStartASession() async throws {
    let fixture = try WatchFixture()
    defer { try? fixture.cleanup() }
    let link = fixture.directory.appending(component: "alias")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.directory)
    var folder = fixture.folder
    folder.path = link.path
    do {
        try await fixture.watcher.start(folder)
        Issue.record("Watching a symbolic link must fail")
    } catch {
        #expect(!error.localizedDescription.isEmpty)
    }
}

@Test @MainActor func reopeningReplacedFolderRequiresNewSelection() async throws {
    let fixture = try WatchFixture()
    defer { try? fixture.cleanup() }
    var picked = try WatchedFolder.selected(path: fixture.directory.path)
    picked.rules = fixture.folder.rules
    let saved = try JSONEncoder().encode(picked)
    let moved = fixture.directory.deletingLastPathComponent().appending(component: UUID().uuidString)
    try FileManager.default.moveItem(at: fixture.directory, to: moved)
    defer { try? FileManager.default.removeItem(at: moved) }
    try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: false)
    try fixture.write("unrelated.pdf")
    let restored = try JSONDecoder().decode(WatchedFolder.self, from: saved)
    #expect(throws: (any Error).self) { try Engine.preview(restored) }
    do {
        try await fixture.watcher.start(restored)
        Issue.record("The replacement folder was accepted silently")
    } catch { #expect(!error.localizedDescription.isEmpty) }
    let selectedAgain = try WatchedFolder.selected(path: fixture.directory.path)
    #expect(!selectedAgain.hasSameSelection(as: restored))
}

@Test @MainActor func immediateReuseAfterSuccessfulMoveIsANewArrival() async throws {
    let fixture = try WatchFixture()
    defer { try? fixture.cleanup() }
    let name = "receipt.pdf"
    try await fixture.watcher.start(fixture.folder)
    try fixture.write(name)
    try await fixture.wait { fixture.deliveries.count == 1 }
    let first = try #require(try Engine.preview(fixture.folder).first)
    try Engine.apply(first)
    try fixture.write(name, value: "second")
    fixture.watcher.didMove(folderID: fixture.folder.id, names: [name])
    try await fixture.wait { fixture.deliveries.count == 2 }
    #expect(fixture.deliveries == [[name], [name]])
    let second = try #require(try Engine.preview(fixture.folder).first)
    #expect(second.blockedReason != nil)
}

@Test @MainActor func autoCatchUpRunsExistingAndOfflineArrivalsOnlyWhenEnabled() async throws {
    let fixture = try WatchFixture()
    defer { try? fixture.cleanup() }
    let folder = fixture.folder
    let old = "old.pdf"
    try fixture.write(old)
    try await fixture.watcher.start(folder)
    fixture.watcher.rescan(folderID: folder.id)
    try fixture.write("fresh.pdf")
    try await fixture.wait { !fixture.deliveries.isEmpty }
    #expect(fixture.deliveries == [["fresh.pdf"]])
    fixture.watcher.stop(folder.id)
    try fixture.write("offline.pdf")
    fixture.deliveries.removeAll()
    let start = ContinuousClock.now
    try await fixture.watcher.start(folder, includingExisting: true)
    try await fixture.wait { !fixture.deliveries.isEmpty }
    #expect(start.duration(to: .now) >= .milliseconds(1500))
    #expect(fixture.deliveries == [[old, "fresh.pdf", "offline.pdf"]])
    let plans = try Engine.preview(folder, only: fixture.deliveries[0])
    #expect(plans.count == 3)
    for plan in plans {
        try #require(fixture.watcher.isCurrent(folderID: folder.id, filename: plan.source.lastPathComponent))
        try Engine.apply(plan)
        #expect(FileManager.default.fileExists(atPath: plan.destination.path))
    }
}

@Test @MainActor func undoSuppressesQueuedMovesAndSurvivesChangedRulesAndRestart() async throws {
    let fixture = try WatchFixture()
    defer { try? fixture.cleanup() }
    let folder = fixture.folder
    let restored = "restored.pdf"
    try fixture.write(restored)
    try await fixture.watcher.start(folder, includingExisting: true)
    try await fixture.wait { !fixture.deliveries.isEmpty }
    let plan = try #require(try Engine.preview(folder).first)
    let receipt = try Engine.perform(Engine.prepare(plan))
    fixture.watcher.didMove(folderID: folder.id, names: [restored])
    try Engine.undo(receipt)
    fixture.watcher.didRestore(folderID: folder.id, names: [restored])
    #expect(!fixture.watcher.isCurrent(folderID: folder.id, filename: restored))
    let exclusion = try #require(try WatchExclusion.capture(folder, filename: restored))
    let encoded = try JSONEncoder().encode(exclusion)
    let decoded = try JSONDecoder().decode(WatchExclusion.self, from: encoded)
    #expect(decoded == exclusion)
    fixture.deliveries.removeAll()
    try fixture.write(restored, value: "edited after undo")
    try fixture.write("second.pdf")
    fixture.watcher.rescan(folderID: folder.id)
    try await fixture.wait { !fixture.deliveries.isEmpty }
    #expect(fixture.deliveries == [["second.pdf"]])
    #expect(try decoded.isCurrent(in: folder))
    #expect(try Engine.preview(folder).contains { $0.source.lastPathComponent == restored })

    fixture.watcher.stop(folder.id)
    fixture.deliveries.removeAll()
    try await fixture.watcher.start(folder, includingExisting: true, excluding: [decoded])
    try await fixture.wait { !fixture.deliveries.isEmpty }
    #expect(fixture.deliveries == [["second.pdf"]])

    // Reusing the name for a different file should not inherit an undo.
    let file = fixture.directory.appending(component: restored)
    try Data("new download".utf8).write(to: file, options: .atomic)
    #expect(try !decoded.isCurrent(in: folder))
    try await fixture.wait { fixture.deliveries.count == 2 }
    #expect(fixture.deliveries.last == [restored])
}

@Test @MainActor func failedFileWaitsForChangeOrRuleEdit() async throws {
    let fixture = try WatchFixture()
    defer { try? fixture.cleanup() }
    let failed = "failed.pdf"
    let folder = fixture.folder
    try fixture.write(failed)
    try fixture.write("new.pdf")
    let exclusion = try #require(try WatchExclusion.capture(folder, filename: failed, restored: false))
    try await fixture.watcher.start(folder, includingExisting: true, excluding: [exclusion])
    try await fixture.wait { !fixture.deliveries.isEmpty }
    #expect(fixture.deliveries == [["new.pdf"]])
    try fixture.write(failed, value: "revision 2")
    #expect(try !exclusion.isCurrent(in: folder))
    try await fixture.wait { fixture.deliveries.count == 2 }
    #expect(fixture.deliveries.last == [failed])
    try fixture.write("another.pdf")
    try await fixture.wait { fixture.deliveries.count == 3 }
    #expect(fixture.deliveries.last == ["another.pdf"])
    fixture.watcher.rescan(folderID: folder.id)
    try await fixture.wait { fixture.deliveries.count == 4 }
    #expect(fixture.deliveries.last == ["new.pdf", "another.pdf", failed])
}

@Test @MainActor func sidecarBlocksPartialOrPreallocatedTransfersUntilCompletion() async throws {
    let fixture = try WatchFixture()
    defer { try? fixture.cleanup() }
    let folder = fixture.folder
    let names = ["partial.pdf": ".part", "allocated.pdf": ".aria2", "chrome.pdf": ".crdownload"]
    for (name, suffix) in names {
        try fixture.write(name, value: "non-empty placeholder")
        try fixture.write(name + suffix)
    }
    try fixture.write("ready.pdf")
    #expect(try Engine.preview(folder).map(\.source.lastPathComponent) == ["ready.pdf"])
    try await fixture.watcher.start(folder, includingExisting: true)
    try await fixture.wait { !fixture.deliveries.isEmpty }
    #expect(fixture.deliveries == [["ready.pdf"]])
    for (name, suffix) in names {
        try FileManager.default.removeItem(at: fixture.directory.appending(component: name + suffix))
    }
    try await fixture.wait { Set(fixture.deliveries.dropFirst().flatMap { $0 }) == Set(names.keys) }
}

@Test @MainActor func periodicReconciliationSignalsWithoutFileEvents() async throws {
    let first = try WatchFixture()
    defer { try? first.cleanup() }
    let second = try WatchFixture()
    defer { try? second.cleanup() }
    var scans = 0
    let watcher = ArrivalWatcher(now: { scans += 1; return Date() }, reconciliationInterval: .milliseconds(150),
                                 onArrival: { _, _ in Issue.record("No files expected") },
                                 onIssue: { _, message in Issue.record("Watch failed: \(message)") })
    try await watcher.start(first.folder)
    try await watcher.start(second.folder)
    try await first.wait { scans >= 2 }
    watcher.stop(first.folder.id)
    let before = scans
    try await second.wait { scans > before }
    watcher.stop(second.folder.id)
    let finished = scans
    try await Task.sleep(for: .milliseconds(350))
    #expect(scans == finished)
}
