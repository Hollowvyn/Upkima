import Foundation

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

    // The journal needs to distinguish a ranked move from an ordinary one.
    // Only the live preview knows which peers to verify before execution.
    package var retained: [String: Snapshot] = [:]

    package enum Phase: Codable, Equatable, Sendable {
        case prepared
        case moved(Snapshot?)
    }

    private enum CodingKeys: CodingKey {
        case rootPath, source, folder, target, isExternal, original
        case rootID, destinationID, rootStamp, destinationStamp, state, retainedCount
    }

    public var destination: String {
        folder + (folder.hasSuffix("/") ? "" : "/") + target
    }

    public func matches(_ folder: WatchedFolder) -> Bool {
        guard Engine.validDirectoryPath(folder.path),
              URL(filePath: folder.path, directoryHint: .isDirectory).path == rootPath else { return false }
        return folder.selection == nil || folder.selection == rootStamp
    }

    package var result: Snapshot? {
        guard case let .moved(snapshot?) = state, original.matchesAcrossRename(snapshot) else { return nil }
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

extension Plan {
    /// A new local subfolder may be created before a full receipt exists.
    package var stagingSource: Snapshot? {
        guard blockedReason == nil, destinationFolder == nil, externalDestination == nil else { return nil }
        return original
    }
}
