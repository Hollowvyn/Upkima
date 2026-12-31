import Foundation
import RuleCore

package struct StorageError: LocalizedError {
    package let message: String
    package var errorDescription: String? { message }
    package init(_ message: String) { self.message = message }
}

/// A copy-on-write snapshot of an atomic unit of work. No SwiftData objects cross the boundary.
package struct StoreRecords: Sendable, Equatable {
    package var configuration: Configuration
    package var history: [Activity]
    package var intent: Data?
    package var exclusions: [WatchExclusion]
    package var checkpoints: [WatchBaseline]
    package var work: WorkLedger?
    package var appUpdates: Data?
    package var applicationManagement: Data?

    package init(configuration: Configuration = Configuration(), history: [Activity] = [],
                 intent: Data? = nil, exclusions: [WatchExclusion] = [],
                 checkpoints: [WatchBaseline] = [], appUpdates: Data? = nil, applicationManagement: Data? = nil) {
        self.configuration = configuration
        self.history = history
        self.intent = intent
        self.exclusions = exclusions
        self.checkpoints = checkpoints
        self.appUpdates = appUpdates
        self.applicationManagement = applicationManagement
    }

    package func validatePendingOperation() throws {
        _ = try FileIntent.read(self)?.recoveryFolder(in: self)
    }
}

package protocol RecordStore: Sendable {
    func read() throws -> StoreRecords
    func transaction<T>(_ body: (inout StoreRecords) throws -> T) throws -> T
}

package protocol FileEffects: Sendable {
    func prepare(_ plan: Plan, in folder: WatchedFolder) throws -> MoveReceipt
    func perform(_ receipt: MoveReceipt) async throws -> MoveReceipt
    func undo(_ receipt: MoveReceipt) async throws
    func recoveredUndo(_ receipt: MoveReceipt) throws -> Bool
    func recover(_ receipt: MoveReceipt) throws -> MoveReceipt?
    func matches(_ original: Snapshot, _ name: String, in folder: WatchedFolder) -> Bool
    func exclusion(_ folder: WatchedFolder, name: String, restored: Bool) throws -> WatchExclusion?
    func isCurrent(_ exclusion: WatchExclusion, in folder: WatchedFolder) throws -> Bool
    func preview(_ folder: WatchedFolder, only names: Set<String>) throws -> [Plan]
    func archivePreview(_ folder: WatchedFolder, members: [ArchiveMember], now: Date) throws -> PreviewReport
    func archiveSourceMatches(_ member: ArchiveMember, in folder: WatchedFolder) -> Bool
}

extension FileEffects {
    package func archivePreview(_ folder: WatchedFolder, members: [ArchiveMember], now: Date) throws -> PreviewReport {
        PreviewReport(plans: [], unmatched: [])
    }
    package func archiveSourceMatches(_ member: ArchiveMember, in folder: WatchedFolder) -> Bool { false }
}
