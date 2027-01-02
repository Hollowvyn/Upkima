import Foundation
import LocalStore
@testable import MacFileSystem
@testable import RuleApplication
@testable import RuleCore
import Testing

@Suite struct ArchiveTests {
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        var inbox: URL { root.appending(component: "Inbox") }
        var bin: URL { root.appending(component: "SimulatedTrash") }
        var folder: WatchedFolder

        init() throws {
            folder = WatchedFolder(path: "/unused")
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            folder = try WatchedFolder.selected(path: inbox.path)
            var rule = Rule(name: "Archive downloads", extensions: ["pdf"], destination: "Archive")
            rule.datedArchive = true
            folder.rules = [rule]
            folder.archiveRetentionDays = 30
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        func file(_ name: String) throws -> URL {
            let url = inbox.appending(component: name)
            try Data("fixture".utf8).write(to: url)
            return url
        }

        func store() throws -> Store { try Store(directory: root.appending(component: "Data"), testing: true) }

        func configure(_ store: Store) throws {
            var config = Configuration()
            config.folders = [folder]
            try store.save(config)
        }

        @MainActor func archive(_ names: [String], in store: Store) async throws -> [Activity] {
            for name in names { _ = try file(name) }
            var entries: [Activity] = []
            for plan in try Engine.preview(folder) {
                entries.append(try await store.move(plan, in: folder, batchID: UUID(), automatic: false))
            }
            return entries
        }

        func tracked(_ store: Store) throws -> [ArchiveMember] {
            Array((try store.read().work?.archives ?? [:]).values)
        }

        func review(_ store: Store, now: Date = Date()) throws -> PreviewReport {
            let target = try Destination.selected(path: bin.path)
            return try Engine.reviewArchive(folder, members: tracked(store), now: now, resolveTrash: { _ in target })
        }

        func backdate(_ store: Store, by days: Double = 31) throws {
            try store.transaction { state in
                let archived = state.work?.archives?.mapValues {
                    ArchiveMember(id: $0.id, folderID: $0.folderID, ruleID: $0.ruleID,
                                  archivedAt: Date(timeIntervalSinceNow: -days * 86_400), transfer: $0.transfer)
                }
                state.work?.archives = archived
            }
        }
    }

    @Test func datedMovePreviewDoesNotCreateFoldersAndCollisionIsBlocked() throws {
        let f = try Fixture()
        let source = try f.file("plain.pdf")
        let day = Engine.archiveDay(Date())
        let archive = f.inbox.appending(component: "Archive")
        let batch = archive.appending(component: day)
        let destination = batch.appending(component: "plain.pdf")
        let plan = try #require(Engine.preview(f.folder).first)
        #expect(plan.displayDestination == "Archive/" + day + "/plain.pdf")
        #expect(!FileManager.default.fileExists(atPath: archive.path))
        try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
        try Data("existing".utf8).write(to: destination)
        #expect(try Engine.preview(f.folder).first?.blockedReason != nil)
        #expect(throws: RuleError.self) { _ = try Engine.perform(Engine.prepare(plan)) }
        #expect(try Data(contentsOf: source) == Data("fixture".utf8))
        #expect(try Data(contentsOf: destination) == Data("existing".utf8))
    }

    @Test func archiveTransferAndExpiryRespectNewProtectedDirectories() async throws {
        let f = try Fixture()
        let source = try f.file("protected.pdf")
        let archive = f.inbox.appending(component: "Archive")
        let plan = try #require(Engine.preview(f.folder).first)
        #expect(try Engine.preview(f.folder, userProtectedDirectories: [archive.path]).first?.blockedReason != nil)
        let prepared = try Engine.prepare(plan)
        #expect(throws: RuleError.self) { _ = try Engine.perform(prepared, userProtectedDirectories: [archive.path]) }
        #expect(FileManager.default.fileExists(atPath: source.path))
        let receipt = try Engine.perform(prepared)
        let member = ArchiveMember(id: UUID(), folderID: f.folder.id, ruleID: plan.ruleID,
                                   archivedAt: Date(timeIntervalSinceNow: -31 * 86_400), transfer: receipt)
        let report = try Engine.reviewArchive(f.folder, members: [member], userProtectedDirectories: [archive.path]) { _ in
            Issue.record("A protected archive member reached Trash resolution")
            return try Destination.selected(path: f.bin.path)
        }
        #expect(report.plans.isEmpty && report.unmatched.count == 1)
        let available = try Engine.reviewArchive(f.folder, members: [member]) { _ in
            try Destination.selected(path: f.bin.path)
        }
        let expiry = try #require(available.plans.first)
        #expect(throws: RuleError.self) { _ = try Engine.prepare(expiry, userProtectedDirectories: [archive.path]) }
        #expect(FileManager.default.fileExists(atPath: expiry.source.path))
    }

    @Test func datedMoveRejectsSymlinkAtEitherArchiveLevel() throws {
        let f = try Fixture()
        _ = try f.file("one.pdf")
        let archive = f.inbox.appending(component: "Archive")
        try FileManager.default.createSymbolicLink(at: archive, withDestinationURL: f.bin)
        #expect(try Engine.preview(f.folder).first?.blockedReason != nil)
        try FileManager.default.removeItem(at: archive)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: false)
        let batch = archive.appending(component: Engine.archiveDay(Date()))
        try FileManager.default.createSymbolicLink(at: batch, withDestinationURL: f.bin)
        #expect(try Engine.preview(f.folder).first?.blockedReason != nil)
    }

    @Test @MainActor func successfulTransfersOwnIndependentClockSurvivingHistoryClear() async throws {
        let f = try Fixture()
        let store = try f.store()
        try f.configure(store)
        let before = Date()
        let entries = try await f.archive(["old.pdf"], in: store)
        #expect(entries.first?.canUndo == true)
        let member = try #require(f.tracked(store).first)
        #expect(member.archivedAt >= before && member.archivedAt <= Date())
        #expect(try f.review(store).plans.isEmpty)
        try store.clearHistory()
        let reopened = try f.store()
        #expect(try f.tracked(reopened) == [member])
        let tooEarly = try #require(Calendar.current.date(byAdding: .day, value: 29, to: member.archivedAt))
        #expect(try f.review(reopened, now: tooEarly).plans.isEmpty)
        let due = try #require(Calendar.current.date(byAdding: .day, value: 30, to: member.archivedAt))
        let plan = try #require(f.review(reopened, now: due).plans.first)
        #expect(plan.displaySource == member.relativePath)
        #expect(plan.trash && plan.blockedReason == nil)
        // A future preview cannot authorize a real transfer today.
        await #expect(throws: RuleError.self) {
            _ = try await reopened.move(plan, in: f.folder, batchID: UUID(), automatic: false)
        }
    }

    @Test @MainActor func reviewOnlyExactTrackedMembersAndUndoDoesNotRequeueRestoredArchive() async throws {
        let f = try Fixture()
        let store = try f.store()
        try f.configure(store)
        _ = try await f.archive(["clean.pdf", "changed.pdf", "replaced.pdf", "gone.pdf"], in: store)
        let batch = f.inbox.appending(component: "Archive").appending(component: Engine.archiveDay(Date()))
        try Data("untracked".utf8).write(to: batch.appending(component: "new.pdf"))
        try Data("edited".utf8).write(to: batch.appending(component: "changed.pdf"))
        try Data("replacement".utf8).write(to: batch.appending(component: "replaced.pdf"), options: .atomic)
        try FileManager.default.moveItem(at: batch.appending(component: "gone.pdf"), to: f.root.appending(component: "keeper.pdf"))
        try f.backdate(store)
        let review = try f.review(store)
        #expect(review.plans.map { $0.source.lastPathComponent } == ["clean.pdf"])
        #expect(review.unmatched.count == 3)
        let plan = try #require(review.plans.first)
        let item = try await store.move(plan, in: f.folder, batchID: UUID(), automatic: false)
        #expect(item.canUndo && item.trashed == true)
        #expect(!FileManager.default.fileExists(atPath: plan.source.path))
        #expect(try Data(contentsOf: plan.destination) == Data("fixture".utf8))
        let restored = try await store.undo(item.id, in: f.folder)
        #expect(restored.undoneAt != nil)
        #expect(FileManager.default.fileExists(atPath: plan.source.path))
        #expect(try f.review(store).plans.isEmpty)
        #expect(FileManager.default.fileExists(atPath: batch.appending(component: "new.pdf").path))
    }

    @Test @MainActor func undoTransferRemovesLedgerAndLeavesFileAtIntake() async throws {
        let f = try Fixture()
        let store = try f.store()
        try f.configure(store)
        let entry = try #require(try await f.archive(["back.pdf"], in: store).first)
        #expect(try f.tracked(store).count == 1)
        let restored = try await store.undo(entry.id, in: f.folder)
        #expect(restored.undoneAt != nil)
        #expect(try f.tracked(store).isEmpty)
        #expect(FileManager.default.fileExists(atPath: f.inbox.appending(component: "back.pdf").path))
    }

    @Test(arguments: [false, true])
    func interruptedTransferReconcilesOnceWithoutReplaying(preparedMoveCommitted: Bool) throws {
        let f = try Fixture()
        let store = try f.store()
        try f.configure(store)
        let source = try f.file("recover.pdf")
        let plan = try #require(Engine.preview(f.folder).first)
        var entry = Activity(folderID: f.folder.id, ruleName: plan.ruleName,
                             source: plan.displaySource, destination: plan.displayDestination)
        entry.archiveRuleID = plan.ruleID
        let prepared = try Engine.prepare(plan)
        entry.receipt = prepared
        try store.begin(entry, reversing: false)
        if preparedMoveCommitted { _ = try Engine.perform(prepared) }
        let recovered = try #require(try f.store().reconcile())
        #expect((recovered.error == nil) == preparedMoveCommitted)
        #expect(try f.tracked(store).count == (preparedMoveCommitted ? 1 : 0))
        #expect(FileManager.default.fileExists(atPath: source.path) != preparedMoveCommitted)
        #expect(try f.store().reconcile() == nil)
    }

    @Test @MainActor func activeWatchReviewsAfterStartAndWakeWithNoNestedWatcher() async throws {
        let f = try Fixture()
        let store = try f.store()
        try f.configure(store)
        _ = try await f.archive(["before-restart.pdf"], in: store)
        try f.backdate(store)
        f.folder.watching = true
        f.folder.includeExisting = false
        try f.configure(store)
        let files = SimulatedArchiveEffects(trash: try Destination.selected(path: f.bin.path))
        let repository = FolderRepository(store)
        let coordinator = FileCoordinator(repository: repository, files: files)
        let watcher = ArchiveWatchProbe()
        let runtime = AutomationRuntime(repository: repository, coordinator: coordinator, watcher: watcher) { event in
            if case .recovery(let error) = event { Issue.record("\(error)") }
        }
        try await runtime.start(f.folder)
        defer { runtime.shutdown() }
        let deadline = ContinuousClock.now + .seconds(5)
        while try !f.tracked(store).isEmpty,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(runtime.active == [f.folder.id])
        #expect(watcher.started == [f.folder.id])
        #expect(try f.tracked(store).isEmpty)
        #expect(FileManager.default.fileExists(atPath: f.bin.appending(component: "before-restart.pdf").path))
        _ = try await f.archive(["after-restart.pdf"], in: store)
        try f.backdate(store)
        runtime.reviewArchivesAfterWake()
        let wakeDeadline = ContinuousClock.now + .seconds(5)
        while try !f.tracked(store).isEmpty,
              ContinuousClock.now < wakeDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(try f.tracked(store).isEmpty)
        #expect(FileManager.default.fileExists(atPath: f.bin.appending(component: "after-restart.pdf").path))
        #expect(watcher.started == [f.folder.id])
    }
}

private struct SimulatedArchiveEffects: FileEffects {
    let trash: Destination
    private let live = LiveFileOperations()
    func prepare(_ plan: Plan, in folder: WatchedFolder) throws -> MoveReceipt { try live.prepare(plan, in: folder) }
    func perform(_ receipt: MoveReceipt) throws -> MoveReceipt { try live.perform(receipt) }
    func undo(_ receipt: MoveReceipt) throws { try live.undo(receipt) }
    func recoveredUndo(_ receipt: MoveReceipt) throws -> Bool { try live.recoveredUndo(receipt) }
    func recover(_ receipt: MoveReceipt) throws -> MoveReceipt? { try live.recover(receipt) }
    func matches(_ original: Snapshot, _ name: String, in folder: WatchedFolder) -> Bool { live.matches(original, name, in: folder) }
    func exclusion(_ folder: WatchedFolder, name: String, restored: Bool) throws -> WatchExclusion? {
        try live.exclusion(folder, name: name, restored: restored)
    }
    func isCurrent(_ exclusion: WatchExclusion, in folder: WatchedFolder) throws -> Bool { try live.isCurrent(exclusion, in: folder) }
    func preview(_ folder: WatchedFolder, only names: Set<String>) throws -> [Plan] { try live.preview(folder, only: names) }
    func archivePreview(_ folder: WatchedFolder, members: [ArchiveMember], now: Date) throws -> PreviewReport {
        try Engine.reviewArchive(folder, members: members, now: now, resolveTrash: { _ in trash })
    }
    func archiveSourceMatches(_ member: ArchiveMember, in folder: WatchedFolder) -> Bool { live.archiveSourceMatches(member, in: folder) }
}

@MainActor private final class ArchiveWatchProbe: FolderObserving {
    func pendingTransfers(in id: UUID) -> [String: Int] { [:] }
    private(set) var started: [UUID] = []
    func start(_ folder: WatchedFolder, includingExisting: Bool, excluding: [WatchExclusion],
               restoring: WatchBaseline?, resuming: [String: Snapshot]) async throws { started.append(folder.id) }
    func staleResumptions(folderID: UUID) -> Set<String> { [] }
    func catchUp(folderID: UUID) -> [String: Snapshot] { [:] }
    func delivery(folderID: UUID, names: Set<String>) -> [String: Snapshot] { [:] }
    func isCurrent(_ plan: Plan) -> Bool { false }
    func checkpoint(folderID: UUID, excluding queued: Set<String>) -> WatchBaseline? { nil }
    func updateRules(_ folder: WatchedFolder) {}
    func didRestore(folderID: UUID, names: Set<String>) {}
    func didMove(folderID: UUID, names: Set<String>) {}
    func didFail(folderID: UUID, names: Set<String>) {}
    func stop(_ id: UUID) {}
}

private extension Store {
    var archiveCoordinator: FileCoordinator { FileCoordinator(repository: FolderRepository(self), files: LiveFileOperations()) }
    func save(_ config: Configuration) throws {
        let repo = FolderRepository(self)
        try repo.commit(config, replacing: repo.load())
    }
    func clearHistory() throws { try FolderRepository(self).clearHistory() }
    func begin(_ entry: Activity, reversing: Bool) throws { try archiveCoordinator.stage(entry, reversing: reversing) }
    func reconcile() throws -> Activity? { try archiveCoordinator.reconcile() }
    func move(_ plan: Plan, in folder: WatchedFolder, batchID: UUID, automatic: Bool) async throws -> Activity {
        try await archiveCoordinator.move(plan, in: folder, batchID: batchID, automatic: automatic)
    }
    func undo(_ id: UUID, in folder: WatchedFolder) async throws -> Activity {
        try await archiveCoordinator.undo(id, in: folder)
    }
}
