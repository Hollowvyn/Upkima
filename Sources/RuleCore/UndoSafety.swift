// Forel - A native macOS file-automation app
// Copyright (C) 2026  Lab421
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

// Modified for Folder Rules, 2026-12-19. Adapted from Forel's UndoSafety.swift.
// Keep the move checks. Resolve names relative to pinned directories and
// compare the file's metadata as well as its identity. Watcher suppression
// is handled by the caller so a restored arrival can stay in a watched folder.

import Darwin
import Foundation

/// Internal journal payload. Only replay receipts from the authenticated local
/// store. A configuration backup never contains or supplies undo authority.
public struct MoveReceipt: Codable, Equatable, Sendable {
    public let rootPath: String
    public let source: String
    public let folder: String
    public let target: String
    public var destination: String { (folder as NSString).appendingPathComponent(target) }
    fileprivate let isExternal: Bool

    let original: Snapshot
    fileprivate let rootID, destinationID: Identity
    fileprivate let rootStamp, destinationStamp: FolderStamp
    fileprivate enum State: Codable, Equatable, Sendable {
        case prepared
        case moved(Snapshot?)
    }
    fileprivate var state: State = .prepared

    // Peer names are needed only during execution. A recovered operation
    // never replays the rename, so keep them out of both journal and history.
    fileprivate var retainedCount: Int?
    fileprivate var retained: [String: Snapshot] = [:]
    private enum CodingKeys: String, CodingKey {
        case rootPath, source, folder, target, isExternal, original, rootID, destinationID
        case rootStamp, destinationStamp, state, retainedCount
    }

    public var canUndo: Bool {
        guard case .moved(let result?) = state else { return false }
        return original.matchesAcrossRename(result)
    }

    public func matches(_ folder: WatchedFolder) -> Bool {
        folder.path == rootPath && (folder.selection == nil || rootStamp == folder.selection)
    }

    fileprivate func openDirectories() throws -> (Directory, Directory) {
        guard Engine.safeName(source), Engine.safeName(target), RenameTemplate.keepsExtension(of: source, in: target) else {
            throw RuleError("Invalid move paths. Check the files in Finder.")
        }
        let root = try Directory(rootPath, expected: rootStamp)
        guard root.identity == rootID else { throw RuleError("The watched folder changed. Check its location.") }
        let child = try isExternal
            ? root.selectedDestination(Destination(path: folder, stamp: destinationStamp))
            : Directory(parent: root, child: folder)
        guard child.identity == destinationID, child.stamp == destinationStamp else {
            throw RuleError("The destination folder changed. Check its location.")
        }
        return (root, child)
    }

    fileprivate func completed(with snapshot: Snapshot?) -> Self {
        var copy = self
        copy.state = .moved(snapshot)
        copy.retained = [:]
        return copy
    }
}

private extension Snapshot {
    // renameatx_np can advance ctime. Compare every other field across a
    // rename and require full equality (including ctime) before any mutation.
    func matchesAcrossRename(_ other: Snapshot) -> Bool {
        identity == other.identity && size == other.size && birth == other.birth && modified == other.modified
    }
}

private extension Directory {
    func verifyRetained(_ files: [String: Snapshot]) throws {
        for (name, expected) in files {
            guard try readyFile(name) == expected else {
                throw RuleError("The newest files changed. Preview again to check which files should stay.")
            }
        }
    }

    func move(_ name: String, to destination: Directory, as target: String) throws {
        let flags = UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)
        guard renameatx_np(fd, name, destination.fd, target, flags) == 0 else {
            throw fileError("Couldn’t move the file. Check access and filename conflicts")
        }
    }
}

private enum UndoSafety {
    case safe
    case unsafe(reason: String)
}

/// Forel's move-only safety gate, against live directory descriptors.
private enum UndoChecker {
    static func evaluate(_ receipt: MoveReceipt, root: Directory, child: Directory) throws -> UndoSafety {
        guard receipt.canUndo, case .moved(let expected?) = receipt.state else {
            return .unsafe(reason: "There’s no verified move to undo.")
        }
        guard try root.vacant(receipt.source) else {
            return .unsafe(reason: "The original name is occupied. Move the other item and retry.")
        }
        guard let actual = try child.readyFile(receipt.target) else {
            return .unsafe(reason: "The moved file is missing or busy. Check its location and retry.")
        }
        guard actual.identity == expected.identity else {
            return .unsafe(reason: "A different file is now at the destination. Check it in Finder.")
        }
        guard actual == expected else {
            return .unsafe(reason: "The file changed after the move. Review it in Finder.")
        }
        return .safe
    }
}

public extension Engine {
    /// Pin the destination identity. Only a direct child may be created.
    /// Persist this receipt before calling perform.
    static func prepare(_ plan: Plan) throws -> MoveReceipt {
        if let reason = plan.blockedReason { throw RuleError(reason) }
        let path = plan.source.deletingLastPathComponent().path
        let root = try Directory(path)
        let source = plan.source.lastPathComponent
        let parent = plan.destination.deletingLastPathComponent()
        let external = plan.externalDestination
        let folder = external == nil ? parent.lastPathComponent : parent.path
        let target = plan.destination.lastPathComponent
        let stale = RuleError("The file or folder changed. Preview again before moving it.")
        guard root.identity == plan.root, try root.readyFile(source) == plan.original,
              safeName(target), RenameTemplate.keepsExtension(of: source, in: target) else { throw stale }

        try root.verifyRetained(plan.retained)
        guard !plan.trash || (external != nil && target == source) else {
            throw RuleError("Couldn’t verify this file’s Trash location. The original was left in place.")
        }

        let child: Directory
        if let external {
            child = try root.selectedDestination(external)
            guard try child.vacant(target) else { throw RuleError("A file now occupies the destination. Preview again.") }
        } else {
            guard safeName(folder) else { throw stale }
            let existing = try root.inspectTarget(folder, target, external: nil)
            if plan.destinationFolder != nil && existing == nil { throw stale }
            if existing == nil, mkdirat(root.fd, folder, 0o700) != 0 {
                throw fileError("Couldn’t create the destination folder")
            }
            child = try Directory(parent: root, child: folder)
            if let existing, child.identity != existing { throw stale }
        }
        if let prior = plan.destinationFolder, child.identity != prior { throw stale }
        return MoveReceipt(rootPath: path, source: source, folder: folder, target: target,
                           isExternal: external != nil, original: plan.original,
                           rootID: root.identity, destinationID: child.identity, rootStamp: root.stamp,
                           destinationStamp: child.stamp, retainedCount: plan.retained.isEmpty ? nil : plan.retained.count,
                           retained: plan.retained)
    }

    /// Once a rename succeeds, it is always reported as a move. If metadata is
    /// unavailable after the rename, the completed receipt won't offer Undo.
    static func perform(_ receipt: MoveReceipt) throws -> MoveReceipt {
        guard case .prepared = receipt.state else { throw RuleError("This move already ran.") }
        let (root, child) = try receipt.openDirectories()
        guard receipt.retained.count == (receipt.retainedCount ?? 0) else {
            throw RuleError("This retention preview expired. Preview again before moving files.")
        }
        try root.verifyRetained(receipt.retained)
        guard try root.readyFile(receipt.source) == receipt.original else {
            throw RuleError("The file changed. Preview again before moving it.")
        }
        try root.move(receipt.source, to: child, as: receipt.target)
        return receipt.completed(with: try? child.readyFile(receipt.target, includeBusy: true))
    }

    static func undo(_ receipt: MoveReceipt) throws {
        let (root, child) = try receipt.openDirectories()
        switch try UndoChecker.evaluate(receipt, root: root, child: child) {
        case .unsafe(let reason): throw RuleError(reason)
        case .safe: try child.move(receipt.target, to: root, as: receipt.source)
        }
    }

    /// Reconcile a pending move without ever replaying it. Exactly one of the
    /// two names must exist, and its metadata must agree with the journal.
    static func recover(_ receipt: MoveReceipt) throws -> MoveReceipt? {
        guard case .prepared = receipt.state else { throw RuleError("Expected a pending move.") }
        let (root, child) = try receipt.openDirectories()
        if try root.vacant(receipt.source) {
            if let result = try child.readyFile(receipt.target, includeBusy: true),
               receipt.original.matchesAcrossRename(result) {
                return receipt.completed(with: result)
            }
        } else if try child.vacant(receipt.target),
                  try root.readyFile(receipt.source, includeBusy: true) == receipt.original {
            return nil
        }
        throw RuleError("Couldn’t verify the interrupted move. Check both locations in Finder.")
    }

    /// Reconcile an interrupted reversal by the same rule in the other direction.
    static func recoveredUndo(_ receipt: MoveReceipt) throws -> Bool {
        guard receipt.canUndo, case .moved(let expected?) = receipt.state else {
            throw RuleError("Expected a verified move to reverse.")
        }
        let (root, child) = try receipt.openDirectories()
        if try child.vacant(receipt.target) {
            if let result = try root.readyFile(receipt.source, includeBusy: true),
               expected.matchesAcrossRename(result) { return true }
        } else if try root.vacant(receipt.source),
                  try child.readyFile(receipt.target, includeBusy: true) == expected {
            return false
        }
        throw RuleError("Couldn’t verify the interrupted undo. Check both locations in Finder.")
    }
}
