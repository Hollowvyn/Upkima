import Foundation
import LocalStore
import MacFileSystem
@testable import RuleApplication
import RuleCore

// Adapt the legacy integration fixtures to the production repository and
// coordinator. Only tests can stage a synthetic interrupted operation.
extension Store {
    var repository: FolderRepository { FolderRepository(self) }
    var coordinator: FileCoordinator { FileCoordinator(repository: repository, files: LiveFileOperations()) }

    func load() throws -> Configuration { try repository.load() }
    func history() throws -> [Activity] { try repository.history() }
    func clearHistory() throws { try repository.clearHistory() }
    func save(_ config: Configuration) throws { try repository.commit(config, replacing: load()) }

    func append(_ entries: [Activity]) throws {
        try transaction { $0.history = Array((entries.reversed() + $0.history).prefix(500)) }
    }

    func saveCheckpoints(_ checkpoints: [WatchBaseline]) throws { try repository.saveCheckpoints(checkpoints) }
    func takeCheckpoints() throws -> [WatchBaseline] {
        try transaction { state in
            let checkpoints = state.checkpoints
            state.checkpoints = []
            return checkpoints
        }
    }

    func exclusions(for folder: WatchedFolder) throws -> [WatchExclusion] { try coordinator.exclusions(for: folder) }
    func begin(_ entry: Activity, reversing: Bool) throws { try coordinator.stage(entry, reversing: reversing) }
    func stage(_ entry: Activity, source: Snapshot) throws { try coordinator.stage(entry, source: source) }
    func reconcile() throws -> Activity? { try coordinator.reconcile() }
    func move(_ plan: Plan, in folder: WatchedFolder, batchID: UUID, automatic: Bool) async throws -> Activity {
        try await coordinator.move(plan, in: folder, batchID: batchID, automatic: automatic)
    }
    func undo(_ id: UUID, in folder: WatchedFolder) async throws -> Activity {
        try await coordinator.undo(id, in: folder)
    }
}

func storeBytes(_ directory: URL) throws -> Data {
    let root = directory.appending(component: "Testing.sqlite.stores")
    guard let urls = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { throw StorageError("Missing test store.") }
    var bytes = Data()
    for case let url as URL in urls {
        if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            bytes.append(try Data(contentsOf: url))
        }
    }
    guard !bytes.isEmpty else { throw StorageError("Missing test store.") }
    return bytes
}
