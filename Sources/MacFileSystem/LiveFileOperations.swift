import Foundation
import RuleApplication
import RuleCore

package struct LiveFileOperations: FileEffects {
    package init() {}
    package func prepare(_ plan: Plan, in folder: WatchedFolder) throws -> MoveReceipt {
        try Engine.prepare(plan, in: folder)
    }
    package func perform(_ receipt: MoveReceipt) throws -> MoveReceipt { try Engine.perform(receipt) }
    package func undo(_ receipt: MoveReceipt) throws { try Engine.undo(receipt) }
    package func recover(_ receipt: MoveReceipt) throws -> MoveReceipt? { try Engine.recover(receipt) }
    package func recoveredUndo(_ receipt: MoveReceipt) throws -> Bool { try Engine.recoveredUndo(receipt) }
    package func matches(_ original: Snapshot, _ name: String, in folder: WatchedFolder) -> Bool {
        original.matchesStagedSource(name, in: folder)
    }
    package func exclusion(_ folder: WatchedFolder, name: String, restored: Bool) throws -> WatchExclusion? {
        try WatchExclusion.capture(folder, filename: name, restored: restored)
    }
    package func isCurrent(_ exclusion: WatchExclusion, in folder: WatchedFolder) throws -> Bool {
        try exclusion.isCurrent(in: folder)
    }
    package func preview(_ folder: WatchedFolder, only names: Set<String>) throws -> [Plan] {
        try Engine.preview(folder, only: names)
    }
}

extension ArrivalWatcher: FolderObserving {}
