import Foundation

public struct WatchExclusion: Codable, Sendable, Equatable {
    public let folderID: UUID
    public let filename: String
    public let restored: Bool
    package let fingerprint: Snapshot
    package var renamed: Bool?

    package init(folderID: UUID, filename: String, restored: Bool, fingerprint: Snapshot) {
        self.folderID = folderID
        self.filename = filename
        self.restored = restored
        self.fingerprint = fingerprint
    }

    package func matches(_ item: Snapshot) -> Bool {
        // Edits to an undone file preserve the user's choice. Edits to a
        // failed file allow a retry as soon as the new version settles.
        (restored || renamed == true) ? item.sameFile(as: fingerprint) : item.unchanged(as: fingerprint)
    }
}
