import Foundation

package struct NestedParent: Codable, Equatable, Sendable {
    package let path: String
    package let root: FolderStamp
    package let relative: String
    package let chain: [Identity]

    package init(path: String, root: FolderStamp, relative: String, chain: [Identity]) {
        self.path = path
        self.root = root
        self.relative = relative
        self.chain = chain
    }
    package var prefix: String { relative + "/" }
}

public struct MoveReceipt: Codable, Equatable, Sendable {
    public let rootPath: String
    public let source: String
    public let folder: String
    public let target: String
    package let isExternal: Bool
    package let original: Snapshot
    package let rootID: Identity
    package let destinationID: Identity
    package let rootStamp: FolderStamp
    package let destinationStamp: FolderStamp
    package var state: Phase = .prepared
    package let retainedCount: Int?
    // Optional fields decode pre-archive receipts without migration.
    package var copied: Bool?
    package var nested: NestedParent?
    package var dateRoute: DateRoute?
    package var isInPlace: Bool?
    package var datedArchiveBase: String?
    package var archiveBaseStamp: FolderStamp?
    package var archiveSourcePath: String?
    package var archiveSourceParentStamp: FolderStamp?
    package var archiveSourceStamp: FolderStamp?
    package var archiveSourceID: Identity?

    // The journal needs to distinguish a ranked move from an ordinary one.
    // Only the live preview knows which peers to verify before execution.
    package var retained: [String: Snapshot] = [:]

    package enum Phase: Codable, Equatable, Sendable {
        case prepared
        case moved(Snapshot?)
    }

    private enum CodingKeys: CodingKey {
        case rootPath, source, folder, target, isExternal, original, nested, copied
        case rootID, destinationID, rootStamp, destinationStamp, state, retainedCount
        case dateRoute, isInPlace, datedArchiveBase, archiveBaseStamp, archiveSourcePath, archiveSourceParentStamp, archiveSourceStamp, archiveSourceID
    }

    public func matches(_ folder: WatchedFolder) -> Bool {
        if let nested {
            return folder.path == nested.path && (folder.selection == nil || folder.selection == nested.root)
                && URL(filePath: nested.path).appending(path: nested.relative).path == rootPath
        }
        guard Engine.validDirectoryPath(folder.path),
              URL(filePath: folder.path, directoryHint: .isDirectory).path == rootPath else { return false }
        return folder.selection == nil || folder.selection == rootStamp
    }

    package var result: Snapshot? {
        guard case let .moved(snapshot?) = state else { return nil }
        if copied == true {
            guard original.identity != snapshot.identity, original.size == snapshot.size,
                  original.modified == snapshot.modified else { return nil }
        } else if !original.matchesAcrossRename(snapshot) { return nil }
        return snapshot
    }

    public var canUndo: Bool { result != nil }

    package func completed(_ observation: Snapshot?) -> Self {
        var copy = self
        copy.retained = [:]
        copy.state = .moved(observation)
        return copy
    }

    package init(rootPath: String, source: String, folder: String, target: String, isExternal: Bool,
                 original: Snapshot, rootID: Identity, destinationID: Identity, rootStamp: FolderStamp,
                 destinationStamp: FolderStamp, retainedCount: Int?, retained: [String: Snapshot]) {
        self.rootPath = rootPath
        self.source = source
        self.folder = folder
        self.target = target
        self.isExternal = isExternal
        self.original = original
        self.rootID = rootID
        self.destinationID = destinationID
        self.rootStamp = rootStamp
        self.destinationStamp = destinationStamp
        self.retainedCount = retainedCount
        self.retained = retained
    }
}
