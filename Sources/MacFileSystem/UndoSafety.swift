import Darwin
import FileSafety
import Foundation
import RuleCore

extension MoveReceipt {
    /// Resolve both names anew at each operation. A receipt can outlive the
    /// process, the mounted volume and either of the selected directories.
    fileprivate func endpoints() throws -> (from: Entry, to: Entry) {
        guard Engine.safeName(source), Engine.safeName(target) else {
            throw RuleError("The recorded filenames are invalid.")
        }
        if let nested {
            guard URL(filePath: nested.path).appending(path: nested.relative).path == rootPath,
                  try nested.verifiedDirectory().identity == rootID else { throw RuleError("The nested source changed.") }
        }
        let origin = try Directory(rootPath, expected: rootStamp)
        guard origin.identity == rootID else {
            throw RuleError("The watched folder has changed. Select the original folder.")
        }
        let input: Directory
        if let archiveSourcePath {
            input = try Engine.recordedBatch(root: origin, path: archiveSourcePath,
                                             baseStamp: archiveSourceParentStamp, batchStamp: archiveSourceStamp)
            guard input.identity == archiveSourceID else { throw RuleError("The recorded source batch changed.") }
        } else { input = origin }
        let output: Directory
        if var route = dateRoute {
            guard isInPlace != true, archiveSourcePath == nil, datedArchiveBase == nil,
                  route.path == folder, (route.base != nil) == isExternal,
                  let recorded = try route.traverse(from: origin, for: .reopen) else {
                throw RuleError("The recorded date folders are invalid.")
            }
            output = recorded
        } else if isInPlace == true {
            guard archiveSourcePath == nil, datedArchiveBase == nil, !isExternal, folder == rootPath else {
                throw RuleError("The in-place rename receipt is invalid.")
            }
            output = origin
        } else if isExternal {
            output = try origin.selectedDestination(Destination(path: folder, stamp: destinationStamp))
        } else if datedArchiveBase != nil {
            output = try Engine.recordedBatch(root: origin, path: folder, baseStamp: archiveBaseStamp,
                                              batchStamp: destinationStamp)
        } else {
            output = try Directory(parent: origin, child: folder)
        }
        guard output.identity == destinationID, output.stamp == destinationStamp else {
            throw RuleError("The destination folder has changed. Check both locations in Finder.")
        }
        return (Entry(parent: input, name: source), Entry(parent: output, name: target))
    }
}

extension Snapshot {
    package func matchesStagedSource(_ name: String, in folder: WatchedFolder) -> Bool {
        let current = try? WatchRoot(folder: folder).current(name, includeBusy: true)
        return current == self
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

    func rename(to end: Entry, expecting file: Snapshot, reversing: Bool = false,
                userProtectedDirectories: [String]) throws -> Snapshot? {
        // Revalidate both pinned locations immediately before any mutation.
        // An older receipt or a newly initialized repository grants no exception.
        try parent.requireRuleEndpoint(name, asWatched: !reversing, userProtectedDirectories: userProtectedDirectories)
        try end.parent.requireRuleEndpoint(end.name, asWatched: reversing, userProtectedDirectories: userProtectedDirectories)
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
    package static func prepare(_ plan: Plan, in folder: WatchedFolder, userProtectedDirectories: [String] = []) throws -> MoveReceipt {
        if plan.timeSensitive, plan.blockedReason == nil {
            // A day boundary can change the winning rule without a write.
            let refreshed = try preview(folder, only: [plan.displaySource],
                                        userProtectedDirectories: userProtectedDirectories).first
            guard let refreshed, refreshed.ruleID == plan.ruleID,
                  refreshed.trash == plan.trash, refreshed.destination == plan.destination,
                  refreshed.original == plan.original, refreshed.outputs == plan.outputs, refreshed.blockedReason == nil else {
                throw RuleError("The cleanup conditions changed. Preview again before moving this file.")
            }
        }
        return try prepare(plan, userProtectedDirectories: userProtectedDirectories)
    }
}

public extension Engine {
    static func prepare(_ plan: Plan, userProtectedDirectories: [String] = []) throws -> MoveReceipt {
        if let reason = plan.blockedReason { throw RuleError(reason, temporary: plan.temporaryBlock) }
        if plan.archiveSource != nil || plan.datedArchiveBase != nil { return try prepareArchivePlan(plan, userProtectedDirectories: userProtectedDirectories) }

        let rootPath = plan.source.deletingLastPathComponent().path
        let source = plan.source.lastPathComponent
        let target = plan.destination.lastPathComponent
        guard safeName(source), safeName(target) else { throw RuleError("Check the filenames and preview again.") }

        if let nested = plan.nested {
            guard try nested.verifiedDirectory().identity == plan.root else { throw RuleError("The nested folder changed.") }
        }
        let root = try Directory(rootPath)
        guard root.identity == plan.root, try root.readyFile(source) == plan.original else {
            throw RuleError("The source changed or is busy. Preview again.")
        }
        try root.requireRuleEndpoint(source, asWatched: true, userProtectedDirectories: userProtectedDirectories)
        try root.verifyRetained(plan.retained)
        if !plan.invoiceValues.isEmpty {
            let fields = plan.invoiceValues.keys.compactMap(InvoiceField.init(rawValue:))
            guard let text = readLocalText(root, source, plan.original),
                  InvoiceField.extract(fields, from: text) == plan.invoiceValues else {
                throw RuleError("The invoice fields changed. Preview this file again.")
            }
        }

        let folder: String
        let output: Directory
        var dateRoute = plan.dateRoute
        if var route = dateRoute {
            guard route.base == plan.externalDestination, !plan.renameInPlace, !plan.trash else {
                throw RuleError("Invalid date folder destination.")
            }
            if let reason = ApplicationPathProtection.reason(for: target)
                ?? ApplicationPathProtection.userProtectionReason(for: plan.destination.path, userProtectedDirectories: userProtectedDirectories) {
                throw RuleError(reason)
            }
            guard let prepared = try route.traverse(from: root, for: .prepare, protected: userProtectedDirectories) else {
                throw RuleError("The date folders could not be prepared.")
            }
            folder = route.path
            output = prepared
            dateRoute = route
        } else if plan.renameInPlace {
            guard !plan.trash, plan.externalDestination == nil,
                  plan.destination.deletingLastPathComponent().path == rootPath, source != target else {
                throw RuleError("The in-place target is invalid. Preview again.")
            }
            folder = rootPath
            output = root
        } else if let selected = plan.externalDestination {
            folder = selected.path
            output = try root.selectedDestination(selected)
        } else {
            folder = plan.destination.deletingLastPathComponent().lastPathComponent
            guard !plan.trash, safeName(folder) else { throw RuleError("Choose a valid destination.") }
            let path = try root.currentPath() + "/" + folder
            if let reason = ruleLocationProtectionReason(path, userProtectedDirectories: userProtectedDirectories) { throw RuleError(reason) }
            // Check the final filename before creating a missing folder.
            if let reason = ApplicationPathProtection.reason(for: target)
                ?? ApplicationPathProtection.userProtectionReason(for: path + "/" + target, userProtectedDirectories: userProtectedDirectories) {
                throw RuleError(reason)
            }
            // An earlier file in the same preview may already have created it.
            if plan.destinationFolder == nil, mkdirat(root.fd, folder, 0o700) != 0, errno != EEXIST {
                throw fileError("Couldn’t create the destination folder")
            }
            output = try Directory(parent: root, child: folder)
        }
        try output.requireRuleEndpoint(target, userProtectedDirectories: userProtectedDirectories)
        if let previewed = plan.destinationFolder, output.identity != previewed {
            throw RuleError("The destination changed after preview. Check it and preview again.")
        }
        guard try output.vacant(target) else { throw RuleError("The destination name is already taken.") }
        var receipt = MoveReceipt(rootPath: rootPath, source: source, folder: folder, target: target,
                           isExternal: plan.externalDestination != nil, original: plan.original,
                           rootID: root.identity, destinationID: output.identity,
                           rootStamp: root.stamp, destinationStamp: output.stamp,
                           retainedCount: plan.retained.isEmpty ? nil : plan.retained.count,
                           retained: plan.retained)
        receipt.copied = plan.copyFile ? true : nil
        receipt.nested = plan.nested
        receipt.dateRoute = dateRoute
        receipt.isInPlace = plan.renameInPlace ? true : nil
        return receipt
    }

    static func perform(_ receipt: MoveReceipt, userProtectedDirectories: [String] = []) throws -> MoveReceipt {
        guard case .prepared = receipt.state, receipt.retainedCount ?? 0 == receipt.retained.count else {
            throw RuleError("This move needs a new preview.")
        }
        if receipt.datedArchiveBase != nil, try archiveComponents(receipt.folder).batch != archiveDay(Date()) {
            throw RuleError("The archive transfer date changed. Preview again.")
        }
        let (from, to) = try receipt.endpoints()
        try from.parent.verifyRetained(receipt.retained)
        if receipt.copied == true {
            try from.parent.requireRuleEndpoint(from.name, asWatched: true, userProtectedDirectories: userProtectedDirectories)
            try to.parent.requireRuleEndpoint(to.name, userProtectedDirectories: userProtectedDirectories)
            let fd = openat(from.parent.fd, from.name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { throw fileError("Cannot open the file for copying") }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, Identity(info) == receipt.original.identity,
                  try from.parent.readyFile(from.name) == receipt.original else {
                throw RuleError("The source changed before copying.")
            }
            // APFS creates the clone exclusively. Never fall back to a partial stream copy.
            guard fclonefileat(fd, to.parent.fd, to.name, 0) == 0 else {
                throw fileError("Cannot create an exclusive copy. Check the name and use a volume that supports cloning")
            }
            guard (try? from.parent.readyFile(from.name)) == receipt.original else { return receipt.completed(nil) }
            return receipt.completed(try? to.parent.readyFile(to.name))
        }
        return try receipt.completed(from.rename(to: to, expecting: receipt.original,
                                                 userProtectedDirectories: userProtectedDirectories))
    }

    static func undo(_ receipt: MoveReceipt, userProtectedDirectories: [String] = []) throws {
        guard let expected = receipt.result else { throw RuleError("No verified move is available to undo.") }
        let (from, to) = try receipt.endpoints()
        if receipt.copied == true {
            guard try from.parent.readyFile(from.name) == receipt.original else {
                throw RuleError("The original changed. Keep the copy and review both files.")
            }
            let trash = try TrashLocation.resolve(for: URL(filePath: receipt.rootPath))
            let bin = try to.parent.selectedDestination(trash)
            let suffix = (to.name as NSString).pathExtension
            let name = "Upkima copy \(UUID())" + (suffix.isEmpty ? "" : "." + suffix)
            guard safeName(name), try to.rename(to: Entry(parent: bin, name: name), expecting: expected,
                                                 userProtectedDirectories: userProtectedDirectories) != nil else {
                throw RuleError("Check the copy and macOS Trash before continuing.")
            }
            return
        }
        guard try to.rename(to: from, expecting: expected, reversing: true,
                            userProtectedDirectories: userProtectedDirectories) != nil else {
            throw RuleError("The file was returned but couldn’t be verified. Check it in Finder.")
        }
    }

    static func recover(_ receipt: MoveReceipt) throws -> MoveReceipt? {
        guard case .prepared = receipt.state else { throw RuleError("This move was already recorded.") }
        let (from, to) = try receipt.endpoints()
        if receipt.copied == true {
            guard try to.parent.vacant(to.name), try from.parent.readyFile(from.name) == receipt.original else {
                throw RuleError("Copy was interrupted. Check both locations before retrying.")
            }
            return nil
        }
        return try from.reconcile(to: to, expecting: receipt.original).map { receipt.completed($0) }
    }

    static func recoveredUndo(_ receipt: MoveReceipt) throws -> Bool {
        guard let expected = receipt.result else { throw RuleError("No verified move is available to reconcile.") }
        let (from, to) = try receipt.endpoints()
        if receipt.copied == true {
            guard try to.parent.readyFile(to.name) == expected else {
                throw RuleError("Copy undo was interrupted. Check macOS Trash and both locations.")
            }
            return false
        }
        return try to.reconcile(to: from, expecting: expected) != nil
    }
}
