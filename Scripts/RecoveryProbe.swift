import CryptoKit
import Darwin
import Foundation
import LocalStore
import MacFileSystem
import RuleApplication
import RuleCore

private enum Scenario: String {
    case beforeRename = "before-rename"
    case afterRename = "after-rename"
    case manualBatch = "manual-batch"
    case automaticResume = "automatic-resume"
    case afterUndo = "after-undo"
}

private struct ProbeFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw ProbeFailure(message: message) }
}

// Only this standalone child can die. Neither the shell nor the application
// takes a crash flag, sets an environment hook, or calls a fake file effect.
private func crash() -> Never {
    if raise(SIGKILL) != 0 {
        perror("Could not send SIGKILL to the probe")
        _exit(2)
    }
    // Do not race pending signal delivery with a normal process exit.
    while true { _ = pause() }
}

private struct CrashEffects: FileEffects {
    enum Boundary { case beforeRename, afterRename, afterUndo }
    let boundary: Boundary
    private let live = LiveFileOperations()

    func prepare(_ plan: Plan, in folder: WatchedFolder) throws -> MoveReceipt {
        try live.prepare(plan, in: folder)
    }

    func perform(_ receipt: MoveReceipt) throws -> MoveReceipt {
        if boundary == .beforeRename { crash() }
        let result = try live.perform(receipt)
        if boundary == .afterRename { crash() }
        return result
    }

    func undo(_ receipt: MoveReceipt) throws {
        try live.undo(receipt)
        if boundary == .afterUndo { crash() }
    }

    func recoveredUndo(_ receipt: MoveReceipt) throws -> Bool { try live.recoveredUndo(receipt) }
    func recover(_ receipt: MoveReceipt) throws -> MoveReceipt? { try live.recover(receipt) }
    func matches(_ original: Snapshot, _ name: String, in folder: WatchedFolder) -> Bool {
        live.matches(original, name, in: folder)
    }
    func exclusion(_ folder: WatchedFolder, name: String, restored: Bool) throws -> WatchExclusion? {
        try live.exclusion(folder, name: name, restored: restored)
    }
    func isCurrent(_ exclusion: WatchExclusion, in folder: WatchedFolder) throws -> Bool {
        try live.isCurrent(exclusion, in: folder)
    }
    func preview(_ folder: WatchedFolder, only names: Set<String>) throws -> [Plan] {
        try live.preview(folder, only: names)
    }
}

private struct Fixture {
    let root: URL
    let store: Store
    let repository: FolderRepository

    var inbox: URL { root.appending(component: "Inbox") }
    var filed: URL { inbox.appending(component: "Filed") }

    init(root: URL, creating: Bool) throws {
        self.root = root
        let keyFile = root.appending(component: "probe.key")
        if creating {
            try FileManager.default.createDirectory(at: root.appending(component: "Inbox"),
                                                    withIntermediateDirectories: false)
            let syntheticKey = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            try syntheticKey.write(to: keyFile, options: .withoutOverwriting)
        }
        let syntheticKey = try Data(contentsOf: keyFile)
        try check(syntheticKey.count == 32, "Invalid probe key")
        store = try Store(directory: root.appending(component: "Data"), filename: "Testing.sqlite") { _ in
            SymmetricKey(data: syntheticKey)
        }
        repository = FolderRepository(store)
    }

    func configure(watching: Bool, existing: Bool = false) throws -> WatchedFolder {
        var folder = try WatchedFolder.selected(path: inbox.path)
        folder.rules = [Rule(name: "File probe documents", extensions: ["pdf"], destination: "Filed")]
        folder.watching = watching
        folder.includeExisting = existing
        var next = Configuration()
        next.folders = [folder]
        try repository.commit(next, replacing: Configuration())
        return folder
    }

    func savedFolder() throws -> WatchedFolder {
        guard let folder = try repository.load().folders.first else {
            throw ProbeFailure(message: "Missing the original folder configuration")
        }
        return folder
    }

    func write(_ name: String, contents: String? = nil) throws {
        try Data((contents ?? name).utf8).write(to: inbox.appending(component: name), options: .atomic)
    }

    func verifyFile(_ name: String, moved: Bool, contents: String? = nil) throws {
        let source = inbox.appending(component: name)
        let destination = filed.appending(component: name)
        let present = moved ? destination : source
        let absent = moved ? source : destination
        try check(try Data(contentsOf: present) == Data((contents ?? name).utf8), "Unexpected contents for \(name)")
        try check(!FileManager.default.fileExists(atPath: absent.path), "Unexpected second copy of \(name)")
    }

    func coordinator(_ files: any FileEffects = LiveFileOperations()) -> FileCoordinator {
        FileCoordinator(repository: repository, files: files)
    }
}

@MainActor
private final class RuntimeEvents {
    weak var runtime: AutomationRuntime?
    var fault: String?
    var reported: [Activity] = []
}

@MainActor
private final class RunningRuntime {
    let runtime: AutomationRuntime
    private let events: RuntimeEvents

    init(_ fixture: Fixture, coordinator: FileCoordinator) {
        let events = RuntimeEvents()
        self.events = events
        let watcher = ArrivalWatcher(reconciliationInterval: .seconds(1),
            onArrival: { [weak events] id, names in events?.runtime?.receive(id, names: names) },
            onIssue: { [weak events] id, issue in events?.runtime?.failed(id, message: issue) })
        runtime = AutomationRuntime(repository: fixture.repository, coordinator: coordinator, watcher: watcher) {
            [weak events] event in
            switch event {
            case .changed(_, let rows): events?.reported += rows
            case .retrying: break
            case .unavailable(_, let message), .recovery(let message): events?.fault = message
            }
        }
        events.runtime = runtime
    }

    func waitForAutomatic(_ names: Set<String>) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(12)
        repeat {
            if let fault = events.fault { throw ProbeFailure(message: fault) }
            let reported = events.reported
            if Set(reported.map(\.source)) == names, runtime.executing == nil {
                try check(reported.count == names.count, "Automatic work was reported more than once")
                try check(reported.allSatisfy { $0.automatic == true && $0.error == nil },
                          "An automatic operation did not complete")
                return
            }
            try await clock.sleep(for: .milliseconds(25))
        } while clock.now < deadline
        throw ProbeFailure(message: "Expected automatic results \(names.sorted()), received \(events.reported.map(\.source))")
    }
}

@main
private struct RecoveryProbe {
    private static let single = "file.pdf"
    private static let control = "control.pdf"
    private static let valid = "a-valid.pdf"
    private static let replacement = "z-replaced.pdf"
    private static let grandfathered = "preexisting.pdf"
    private static let batch = (1...100).map { String(format: "file-%03d.pdf", $0) }

    @MainActor
    static func main() async {
        do {
            let args = CommandLine.arguments
            guard args.count == 4, ["crash", "verify"].contains(args[1]),
                  let scenario = Scenario(rawValue: args[2]) else {
                throw ProbeFailure(message: "Usage: recovery-probe crash|verify scenario fixture-directory")
            }
            let root = URL(filePath: args[3], directoryHint: .isDirectory).resolvingSymlinksInPath()
            guard root.lastPathComponent == scenario.rawValue,
                  root.deletingLastPathComponent().lastPathComponent.hasPrefix("UpkimaRestart.") else {
                throw ProbeFailure(message: "Use a fresh synthetic fixture from Scripts/test-restart.sh.")
            }
            let fixture = try Fixture(root: root, creating: args[1] == "crash")
            if args[1] == "crash" {
                try await runUntilCrash(scenario, fixture)
                throw ProbeFailure(message: "The crash boundary was never reached")
            }
            try await verify(scenario, fixture)
            print("PASS \(scenario.rawValue)")
        } catch {
            FileHandle.standardError.write(Data("Recovery probe: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    @MainActor
    private static func runUntilCrash(_ scenario: Scenario, _ fixture: Fixture) async throws {
        switch scenario {
        case .beforeRename, .afterRename:
            try fixture.write(single)
            let folder = try fixture.configure(watching: false)
            let plan = try onePlan(folder, name: single)
            let boundary: CrashEffects.Boundary = scenario == .beforeRename ? .beforeRename : .afterRename
            _ = try await fixture.coordinator(CrashEffects(boundary: boundary))
                .move(plan, in: folder, batchID: UUID(), automatic: false)
        case .manualBatch:
            for name in batch { try fixture.write(name) }
            let folder = try fixture.configure(watching: true, existing: true)
            let plans = try Engine.preview(folder)
            try check(plans.count == 100, "Manual fixture did not produce 100 plans")
            let running = RunningRuntime(fixture, coordinator: fixture.coordinator())
            _ = try await running.runtime.apply(plans, in: folder) { completed in
                if completed == 37 { crash() }
            }
        case .automaticResume:
            for name in [valid, replacement, grandfathered] { try fixture.write(name) }
            let folder = try fixture.configure(watching: true)
            let inventory = try WatchRoot(folder: folder).snapshot()
            try fixture.repository.admit(inventory.filter { $0.key == valid || $0.key == replacement }, in: folder)
            let running = RunningRuntime(fixture, coordinator: fixture.coordinator(CrashEffects(boundary: .beforeRename)))
            try await running.runtime.start(folder)
            try await running.waitForAutomatic([valid])
        case .afterUndo:
            try fixture.write(single)
            let folder = try fixture.configure(watching: true, existing: true)
            let running = RunningRuntime(fixture, coordinator: fixture.coordinator(CrashEffects(boundary: .afterUndo)))
            try await running.runtime.start(folder)
            try await running.waitForAutomatic([single])
            _ = try await running.runtime.undo(try fixture.repository.history(), in: folder)
        }
    }

    private static func onePlan(_ folder: WatchedFolder, name: String) throws -> Plan {
        guard let plan = try Engine.preview(folder, only: [name]).first else {
            throw ProbeFailure(message: "No plan for \(name)")
        }
        return plan
    }

    @MainActor
    private static func verify(_ scenario: Scenario, _ fixture: Fixture) async throws {
        let coordinator = fixture.coordinator()
        let before = try fixture.store.read()
        try check((before.intent == nil) == (scenario == .manualBatch), "Unexpected durable intent at restart")
        let recovered = try coordinator.reconcile()
        try check(try coordinator.reconcile() == nil, "A reconciled intent was recovered twice")
        let folder = try fixture.savedFolder()

        switch scenario {
        case .beforeRename, .afterRename:
            let moved = scenario == .afterRename
            try check(before.history.isEmpty, "The interrupted child unexpectedly committed Activity")
            try check(recovered?.source == single && recovered?.canUndo == moved
                        && (recovered?.error == nil) == moved, "Wrong recovery result")
            try check(try fixture.repository.history().count == 1, "Recovery duplicated Activity")
            try fixture.verifyFile(single, moved: moved)
        case .manualBatch:
            try check(recovered == nil && before.history.count == 37, "Expected 37 completed manual moves")
            try check(before.history.allSatisfy { $0.automatic == false && $0.canUndo },
                      "Completed manual moves lost Undo")
            try check(Set(before.history.map(\.source)) == Set(batch.prefix(37)), "Wrong committed manual selection")
            try check(try fixture.repository.pending(in: folder.id).isEmpty, "Manual Apply created queued jobs")
            try fixture.write(control)
            try await runWatcher(fixture, folder: folder, coordinator: coordinator, expecting: [control])
            for (index, name) in batch.enumerated() { try fixture.verifyFile(name, moved: index < 37) }
            try fixture.verifyFile(control, moved: true)
            try check(try fixture.repository.history().count == 38, "The manual tail continued")
        case .automaticResume:
            try check(before.history.isEmpty && recovered?.source == valid && recovered?.automatic == true
                        && recovered?.error != nil, "Expected a prepared automatic move to be interrupted")
            try check(try fixture.repository.history().isEmpty, "A retryable automatic attempt entered Activity")
            let pending = try fixture.repository.pending(in: folder.id)
            try check(Set(pending.keys) == [valid, replacement], "Automatic authorization was not durable")
            try fixture.write(replacement, contents: "a different file")
            try await runWatcher(fixture, folder: folder, coordinator: coordinator, expecting: [valid])
            try fixture.verifyFile(valid, moved: true)
            try fixture.verifyFile(replacement, moved: false, contents: "a different file")
            try fixture.verifyFile(grandfathered, moved: false)
            try check(try fixture.repository.history().count == 1, "Automatic work was lost or duplicated")
        case .afterUndo:
            try check(before.history.count == 1 && before.history.first?.undoneAt == nil,
                      "The interrupted Undo unexpectedly updated Activity")
            try check(recovered?.id == before.history.first?.id && recovered?.automatic == true
                        && recovered?.undoneAt != nil, "Recovery did not update the original automatic Activity")
            let exclusions = try coordinator.exclusions(for: folder)
            try check(exclusions.contains { $0.filename == single && $0.restored }, "Restore protection was not durable")
            try fixture.write(control)
            try await runWatcher(fixture, folder: folder, coordinator: coordinator, expecting: [control])
            try fixture.verifyFile(single, moved: false)
            try fixture.verifyFile(control, moved: true)
            try check(try fixture.repository.history().count == 2, "Undo or restored file was run again")
            _ = try onePlan(folder, name: single)
        }
    }

    @MainActor
    private static func runWatcher(
        _ fixture: Fixture, folder: WatchedFolder, coordinator: FileCoordinator, expecting names: Set<String>
    ) async throws {
        let running = RunningRuntime(fixture, coordinator: coordinator)
        defer { running.runtime.shutdown() }
        try await running.runtime.start(folder)
        try await running.waitForAutomatic(names)
        try check(try fixture.repository.pending(in: folder.id).isEmpty, "Pending automatic work was not retired")
    }
}
