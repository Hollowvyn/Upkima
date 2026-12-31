import Foundation
import RuleApplication
import RuleCore

package struct LiveFileOperations: FileEffects {
    private let userProtectedDirectories: @Sendable () throws -> [String]

    package init(userProtectedDirectories: @escaping @Sendable () throws -> [String] = { [] }) {
        self.userProtectedDirectories = userProtectedDirectories
    }

    package func prepare(_ plan: Plan, in folder: WatchedFolder) throws -> MoveReceipt {
        try Engine.prepare(plan, in: folder, userProtectedDirectories: userProtectedDirectories())
    }
    package func perform(_ receipt: MoveReceipt) throws -> MoveReceipt {
        try Engine.perform(receipt, userProtectedDirectories: userProtectedDirectories())
    }
    package func undo(_ receipt: MoveReceipt) throws {
        try Engine.undo(receipt, userProtectedDirectories: userProtectedDirectories())
    }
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
        try Engine.preview(folder, only: names, userProtectedDirectories: userProtectedDirectories())
    }
    package func archivePreview(_ folder: WatchedFolder, members: [ArchiveMember], now: Date) throws -> PreviewReport {
        try Engine.reviewArchive(folder, members: members, now: now, userProtectedDirectories: userProtectedDirectories())
    }
    package func archiveSourceMatches(_ member: ArchiveMember, in folder: WatchedFolder) -> Bool {
        Engine.archiveSourceMatches(member, folder: folder)
    }
}

extension ArrivalWatcher: FolderObserving {}
