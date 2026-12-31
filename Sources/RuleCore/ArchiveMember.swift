import Foundation

/// Authority to review one file transferred by Folder Rules. A batch name
/// alone never authorizes cleanup, even if it looks like a date.
package struct ArchiveMember: Codable, Equatable, Sendable, Identifiable {
    package let id: UUID
    package let folderID: UUID
    package let ruleID: UUID
    package let archivedAt: Date
    package let transfer: MoveReceipt

    package var relativePath: String { transfer.folder + "/" + transfer.target }

    package init(id: UUID, folderID: UUID, ruleID: UUID, archivedAt: Date, transfer: MoveReceipt) {
        self.id = id
        self.folderID = folderID
        self.ruleID = ruleID
        self.archivedAt = archivedAt
        self.transfer = transfer
    }

    package func isDue(days: Int, now: Date) -> Bool {
        guard let boundary = Self.reviewBoundary(days: days, now: now) else { return false }
        return archivedAt <= boundary
    }

    package static func reviewBoundary(days: Int, now: Date) -> Date? {
        guard (1...36_500).contains(days) else { return nil }
        return Calendar.current.date(byAdding: .day, value: -days, to: now)
    }
}
