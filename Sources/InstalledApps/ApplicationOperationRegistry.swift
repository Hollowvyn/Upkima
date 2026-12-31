import Foundation

/// Session-owned reservation for changes to installed applications and related data.
/// One mutation at a time also protects resources whose sharing relationship is uncertain.
package actor ApplicationOperationRegistry {
    package enum Kind: Sendable { case update, removal, recovery, backup }

    package struct Operation: Sendable {
        package let id: UUID
        package let kind: Kind
        package let url: URL
        package let bundleID: String
        package let copyIdentity: String?
        package let startedAt: Date
        package let finishedAt: Date?
    }

    private var operation: Operation?
    // SmartDelete handles its delayed filesystem events after a reservation
    // may already have completed. Keep bounded session evidence, not a log.
    private var recent: [Operation] = []
    private static let historyLimit = 128

    package init() {}

    package func reserve(kind: Kind, url: URL, bundleID: String, copyIdentity: String? = nil,
                         now: Date = Date()) -> UUID? {
        guard operation == nil else { return nil }
        let id = UUID()
        operation = Operation(id: id, kind: kind, url: url, bundleID: bundleID, copyIdentity: copyIdentity,
                              startedAt: now, finishedAt: nil)
        return id
    }

    package func release(_ ticket: UUID, now: Date = Date()) {
        guard let finished = operation, finished.id == ticket else { return }
        recent.append(Operation(id: finished.id, kind: finished.kind, url: finished.url, bundleID: finished.bundleID,
                                copyIdentity: finished.copyIdentity, startedAt: finished.startedAt, finishedAt: now))
        if recent.count > Self.historyLimit { recent.removeFirst(recent.count - Self.historyLimit) }
        operation = nil
    }

    package func active() -> Operation? { operation }

    /// Current or recent reservations overlapping a reviewed inventory epoch.
    /// A reservation is conservative evidence of Upkima-originated work, even
    /// if its effect was canceled. It does not grant mutation permission.
    package func operations(since date: Date) -> [Operation] {
        recent.filter { ($0.finishedAt ?? $0.startedAt) >= date } + (operation.map { [$0] } ?? [])
    }
}
