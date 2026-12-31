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
    }

    private var operation: Operation?

    package init() {}

    package func reserve(kind: Kind, url: URL, bundleID: String) -> UUID? {
        guard operation == nil else { return nil }
        let id = UUID()
        operation = Operation(id: id, kind: kind, url: url, bundleID: bundleID)
        return id
    }

    package func release(_ ticket: UUID) {
        guard operation?.id == ticket else { return }
        operation = nil
    }

    package func active() -> Operation? { operation }
}
