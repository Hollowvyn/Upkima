import Darwin
import Foundation

public struct MoveReceipt: Codable, Equatable, Sendable {
    public let rootPath: String
    public let source: String
    public let folder: String
    public let target: String
    fileprivate let isExternal: Bool
    let original: Snapshot
    fileprivate let rootID: Identity
    fileprivate let destinationID: Identity
    fileprivate let rootStamp: FolderStamp
    fileprivate let destinationStamp: FolderStamp
    fileprivate var state: Phase = .prepared
    fileprivate let retainedCount: Int?

    // The journal needs to distinguish a ranked move from an ordinary one.
    // Only the live preview knows which peers to verify before execution.
    fileprivate var retained: [String: Snapshot] = [:]

    fileprivate enum Phase: Codable, Equatable, Sendable {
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

    fileprivate var result: Snapshot? {
        guard case let .moved(snapshot?) = state, original.matchesAcrossRename(snapshot) else { return nil }
        return snapshot
    }

    public var canUndo: Bool { result != nil }

    fileprivate func completed(_ observation: Snapshot?) -> Self {
        var copy = self
        copy.retained = [:]
        copy.state = .moved(observation)
        return copy
    }

    /// Resolve both names anew at each operation. A receipt can outlive the
    /// process, the mounted volume and either of the selected directories.
    fileprivate func endpoints() throws -> (from: Entry, to: Entry) {
        guard Engine.safeName(source), Engine.safeName(target) else {
            throw RuleError("The recorded filenames are invalid.")
        }
        let origin = try Directory(rootPath, expected: rootStamp)
        guard origin.identity == rootID else {
            throw RuleError("The watched folder has changed. Select the original folder.")
        }
        let output: Directory
        if isExternal {
            output = try origin.selectedDestination(Destination(path: folder, stamp: destinationStamp))
        } else {
            output = try Directory(parent: origin, child: folder)
        }
        guard output.identity == destinationID, output.stamp == destinationStamp else {
            throw RuleError("The destination folder has changed. Check both locations in Finder.")
        }
        return (Entry(parent: origin, name: source), Entry(parent: output, name: target))
    }
}

extension Plan {
    /// A new local subfolder may be created before a full receipt exists.
    package var stagingSource: Snapshot? {
        guard blockedReason == nil, destinationFolder == nil, externalDestination == nil else { return nil }
        return original
    }
}

extension Snapshot {
    package func matchesStagedSource(_ name: String, in folder: WatchedFolder) -> Bool {
        let current = try? Directory(folder.path, expected: folder.selection).readyFile(name, includeBusy: true)
        return current == self
    }

    /// Renaming can advance ctime. All preflight checks use full equality.
    func matchesAcrossRename(_ other: Snapshot) -> Bool {
        identity == other.identity && birth == other.birth && size == other.size && modified == other.modified
    }
}

private extension Directory {
    func verifyRetained(_ files: [String: Snapshot]) throws {
        for (name, expected) in files {
            guard try readyFile(name) == expected else {
                throw RuleError("A file this rule keeps has changed or is unavailable. Preview again.")
            }
        }
    }
}

/// A validated single filename in a pinned directory. Undo reverses these
/// endpoints, so the same conflict and recovery rules apply in both directions.
private struct Entry {
    let parent: Directory
    let name: String

    func rename(to end: Entry, expecting file: Snapshot) throws -> Snapshot? {
        let conflict = RuleError("Another item already uses that name. Resolve the conflict and retry.")
        guard try end.parent.vacant(end.name) else { throw conflict }
        guard try parent.readyFile(name) == file else {
            throw RuleError("The file changed, is busy or is no longer available. Check it in Finder.")
        }
        let flags = UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)
        guard renameatx_np(parent.fd, name, end.parent.fd, end.name, flags) == 0 else {
            if errno == EEXIST { throw conflict }
            throw fileError("Couldn’t move the file")
        }

        // The rename committed. Even a failed stat must be logged as a move.
        guard let observed = try? end.parent.readyFile(end.name, includeBusy: true),
              file.matchesAcrossRename(observed) else { return nil }
        return observed
    }

    /// A nil result means the original file is still in place. An unavailable
    /// or ineligible item (including a dangling link) never proves vacancy.
    func reconcile(to end: Entry, expecting file: Snapshot) throws -> Snapshot? {
        if try parent.vacant(name) {
            if let observed = try end.parent.readyFile(end.name), file.matchesAcrossRename(observed) {
                return observed
            }
        } else if try end.parent.vacant(end.name), try parent.readyFile(name) == file {
            return nil
        }
        throw RuleError("Couldn’t verify the file at exactly one of the recorded locations.")
    }
}

extension Engine {
    package static func prepare(_ plan: Plan, in folder: WatchedFolder) throws -> MoveReceipt {
        if plan.timeSensitive, plan.blockedReason == nil {
            // A day boundary can change the winning rule without a write.
            let refreshed = try preview(folder, only: [plan.source.lastPathComponent]).first
            guard let refreshed, refreshed.ruleID == plan.ruleID,
                  refreshed.trash == plan.trash, refreshed.destination == plan.destination,
                  refreshed.original == plan.original, refreshed.blockedReason == nil else {
                throw RuleError("The cleanup conditions changed. Preview again before moving this file.")
            }
        }
        return try prepare(plan)
    }
}

public extension Engine {
    static func prepare(_ plan: Plan) throws -> MoveReceipt {
        if let reason = plan.blockedReason { throw RuleError(reason) }

        let rootPath = plan.source.deletingLastPathComponent().path
        let source = plan.source.lastPathComponent
        let target = plan.destination.lastPathComponent
        guard safeName(source), safeName(target) else { throw RuleError("Check the filenames and preview again.") }

        let root = try Directory(rootPath)
        guard root.identity == plan.root, try root.readyFile(source) == plan.original else {
            throw RuleError("The source changed or is busy. Preview again.")
        }
        try root.verifyRetained(plan.retained)

        let folder: String
        let output: Directory
        if let selected = plan.externalDestination {
            folder = selected.path
            output = try root.selectedDestination(selected)
        } else {
            folder = plan.destination.deletingLastPathComponent().lastPathComponent
            guard !plan.trash, safeName(folder) else { throw RuleError("Choose a valid destination.") }
            // An earlier file in the same preview may already have created it.
            if plan.destinationFolder == nil, mkdirat(root.fd, folder, 0o700) != 0, errno != EEXIST {
                throw fileError("Couldn’t create the destination folder")
            }
            output = try Directory(parent: root, child: folder)
        }
        if let previewed = plan.destinationFolder, output.identity != previewed {
            throw RuleError("The destination changed after preview. Check it and preview again.")
        }
        guard try output.vacant(target) else { throw RuleError("The destination name is already taken.") }
        return MoveReceipt(rootPath: rootPath, source: source, folder: folder, target: target,
                           isExternal: plan.externalDestination != nil, original: plan.original,
                           rootID: root.identity, destinationID: output.identity,
                           rootStamp: root.stamp, destinationStamp: output.stamp,
                           retainedCount: plan.retained.isEmpty ? nil : plan.retained.count,
                           retained: plan.retained)
    }

    static func perform(_ receipt: MoveReceipt) throws -> MoveReceipt {
        guard case .prepared = receipt.state, receipt.retainedCount ?? 0 == receipt.retained.count else {
            throw RuleError("This move needs a new preview.")
        }
        let (from, to) = try receipt.endpoints()
        try from.parent.verifyRetained(receipt.retained)
        return try receipt.completed(from.rename(to: to, expecting: receipt.original))
    }

    static func undo(_ receipt: MoveReceipt) throws {
        guard let expected = receipt.result else { throw RuleError("No verified move is available to undo.") }
        let (from, to) = try receipt.endpoints()
        guard try to.rename(to: from, expecting: expected) != nil else {
            throw RuleError("The file was returned but couldn’t be verified. Check it in Finder.")
        }
    }

    static func recover(_ receipt: MoveReceipt) throws -> MoveReceipt? {
        guard case .prepared = receipt.state else { throw RuleError("This move was already recorded.") }
        let (from, to) = try receipt.endpoints()
        return try from.reconcile(to: to, expecting: receipt.original).map { receipt.completed($0) }
    }

    static func recoveredUndo(_ receipt: MoveReceipt) throws -> Bool {
        guard let expected = receipt.result else { throw RuleError("No verified move is available to reconcile.") }
        let (from, to) = try receipt.endpoints()
        return try to.reconcile(to: from, expecting: expected) != nil
    }
}
