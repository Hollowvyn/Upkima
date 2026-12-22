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

    package init(configuration: Configuration = Configuration(), history: [Activity] = [],
                 intent: Data? = nil, exclusions: [WatchExclusion] = [],
                 checkpoints: [WatchBaseline] = [], work: WorkLedger? = nil, appUpdates: Data? = nil) {
        self.configuration = configuration
        self.history = history
        self.intent = intent
        self.exclusions = exclusions
        self.checkpoints = checkpoints
        self.work = work
        self.appUpdates = appUpdates
    }
}

package protocol RecordStore: Sendable {
    func read() throws -> StoreRecords
    func transaction<T>(_ body: (inout StoreRecords) throws -> T) throws -> T
}

package protocol RuleRepository: Sendable {
    func load() throws -> Configuration
    func revision(_ id: UUID) throws -> UInt64
    func commit(_ next: Configuration, replacing previous: Configuration) throws
}

package protocol ActivityReading: Sendable {
    func history() throws -> [Activity]
}

package protocol FileEffects: Sendable {
    func prepare(_ plan: Plan, in folder: WatchedFolder) throws -> MoveReceipt
    func perform(_ receipt: MoveReceipt) throws -> MoveReceipt
    func undo(_ receipt: MoveReceipt) throws
    func recoveredUndo(_ receipt: MoveReceipt) throws -> Bool
    func recover(_ receipt: MoveReceipt) throws -> MoveReceipt?
    func matches(_ original: Snapshot, _ name: String, in folder: WatchedFolder) -> Bool
    func exclusion(_ folder: WatchedFolder, name: String, restored: Bool) throws -> WatchExclusion?
    func isCurrent(_ exclusion: WatchExclusion, in folder: WatchedFolder) throws -> Bool
    func preview(_ folder: WatchedFolder, only names: Set<String>) throws -> [Plan]
}
