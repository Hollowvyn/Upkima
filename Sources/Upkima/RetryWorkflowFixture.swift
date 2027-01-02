#if DEBUG
import Foundation
import MacFileSystem
import os
import RuleApplication
import RuleCore

/// Simulate only a busy destination. All planning, journaling, retry timing,
/// file effects, recovery and undo remain live in the private test directory.
final class RetryWorkflowFixture: FileEffects {
    private let live = LiveFileOperations()
    private let attempts = OSAllocatedUnfairLock(initialState: 0)
    private let failures: Int
    private let temporary: Bool
    var count: Int { attempts.withLock { $0 } }

    init(failures: Int, temporary: Bool = true) {
        self.failures = failures
        self.temporary = temporary
    }

    func prepare(_ plan: Plan, in folder: WatchedFolder) throws -> MoveReceipt {
        let attempt = attempts.withLock { $0 += 1; return $0 }
        if plan.blockedReason == nil, attempt <= failures {
            throw RuleError("Destination temporarily busy.", temporary: temporary)
        }
        return try live.prepare(plan, in: folder)
    }

    func perform(_ receipt: MoveReceipt) throws -> MoveReceipt { try live.perform(receipt) }
    func undo(_ receipt: MoveReceipt) throws { try live.undo(receipt) }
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
#endif
