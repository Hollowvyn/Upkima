import Darwin
import FileSafety
import Foundation
import RuleCore

extension Engine {
    package static func archiveDay(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func archiveComponents(_ path: String) throws -> (base: String, batch: String) {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, safeName(parts[0]), safeName(parts[1]),
              parts[1].range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else {
            throw RuleError("The recorded archive path is invalid.")
        }
        return (parts[0], parts[1])
    }

    /// Expand only the one authorized base and one dated child. Each open or
    /// creation is descriptor-relative and rejects links or another volume.
    static func inspectArchiveTarget(root: Directory, base: String, batch: String, target: String) throws
        -> (base: FolderStamp?, batch: Identity?) {
        if try root.vacant(base) { return (nil, nil) }
        let archive = try Directory(parent: root, child: base)
        if try archive.vacant(batch) { return (archive.stamp, nil) }
        let output = try Directory(parent: archive, child: batch)
        guard try output.vacant(target) else { throw RuleError("A file with that name already exists in this archive batch.") }
        return (archive.stamp, output.identity)
    }

    static func prepareArchiveTarget(root: Directory, path: String, baseStamp: FolderStamp?, batchID: Identity?) throws
        -> (base: Directory, batch: Directory) {
        let parts = try archiveComponents(path)
        if baseStamp == nil, mkdirat(root.fd, parts.base, 0o700) != 0, errno != EEXIST {
            throw fileError("Couldn’t create the archive")
        }
        let base = try Directory(parent: root, child: parts.base)
        if let baseStamp, base.stamp != baseStamp { throw RuleError("The archive folder changed after preview.") }
        if batchID == nil, mkdirat(base.fd, parts.batch, 0o700) != 0, errno != EEXIST {
            throw fileError("Couldn’t create the dated archive batch")
        }
        let batch = try Directory(parent: base, child: parts.batch)
        if let batchID, batch.identity != batchID { throw RuleError("The archive batch changed after preview.") }
        return (base, batch)
    }

    static func recordedBatch(root: Directory, path: String, baseStamp: FolderStamp?, batchStamp: FolderStamp?) throws -> Directory {
        let parts = try archiveComponents(path)
        let base = try Directory(parent: root, child: parts.base)
        guard let baseStamp, base.stamp == baseStamp else { throw RuleError("The original archive folder changed.") }
        let batch = try Directory(parent: base, child: parts.batch)
        guard let batchStamp, batch.stamp == batchStamp else { throw RuleError("The original archive batch changed.") }
        return batch
    }

    /// Preview only recorded transfers. No recursive scan, no inference from
    /// batch names, and no authority derived from files other apps place here.
    package static func reviewArchive(_ folder: WatchedFolder, members: [ArchiveMember], now: Date = Date(),
                                     userProtectedDirectories: [String] = [],
                                     resolveTrash: (URL) throws -> Destination = TrashLocation.resolve(for:)) throws -> PreviewReport {
        guard let days = folder.archiveRetentionDays,
              let boundary = ArchiveMember.reviewBoundary(days: days, now: now) else { return PreviewReport(plans: [], unmatched: []) }
        let due = members.filter { $0.folderID == folder.id && $0.archivedAt <= boundary }
        guard !due.isEmpty else { return PreviewReport(plans: [], unmatched: []) }
        let root = try Directory(folder.path, expected: folder.selection)
        let rootURL = URL(filePath: folder.path, directoryHint: .isDirectory)
        if let reason = try root.ruleProtectionReason(asWatched: true, userProtectedDirectories: userProtectedDirectories) {
            return PreviewReport(plans: [], unmatched: due.map { UnmatchedFile(name: $0.relativePath, reason: reason) })
        }
        var plans: [Plan] = []
        var unmatched: [UnmatchedFile] = []
        var trash: Destination?
        var checkedTrash = false
        var reserved: Set<String> = []
        for member in due.sorted(by: { $0.relativePath < $1.relativePath }) {
            try Task.checkCancellation()
            let receipt = member.transfer
            do {
                guard receipt.matches(folder), receipt.rootID == root.identity,
                      let archived = receipt.result, let base = receipt.datedArchiveBase,
                      folder.rules.contains(where: { $0.enabled && $0.id == member.ruleID && $0.datedArchive == true && $0.destination == base }),
                      Engine.safeName(receipt.target) else {
                    throw RuleError("The original transfer or archive rule changed.")
                }
                let batch = try recordedBatch(root: root, path: receipt.folder, baseStamp: receipt.archiveBaseStamp,
                                              batchStamp: receipt.destinationStamp)
                try batch.requireRuleEndpoint(receipt.target, asWatched: true, userProtectedDirectories: userProtectedDirectories)
                guard batch.identity == receipt.destinationID, try batch.readyFile(receipt.target) == archived else {
                    throw RuleError("The archived file moved, changed, was replaced or is busy. Review it manually.")
                }
                if !checkedTrash { trash = try? resolveTrash(rootURL); checkedTrash = true }
                let source = rootURL.appendingPathComponent(receipt.folder, isDirectory: true).appendingPathComponent(receipt.target)
                let destination = (trash.map { URL(filePath: $0.path, directoryHint: .isDirectory) }
                                   ?? rootURL.appendingPathComponent("Trash")).appendingPathComponent(receipt.target)
                var plan = Plan(folderID: folder.id, ruleID: member.ruleID, ruleName: "Archive review · Move to Trash",
                                source: source, destination: destination, trash: true, externalDestination: trash,
                                root: root.identity, original: archived)
                plan.archiveSource = member
                do {
                    guard let trash else { throw RuleError("Can’t access macOS Trash.") }
                    let output = try root.selectedDestination(trash)
                    try output.requireRuleEndpoint(receipt.target, userProtectedDirectories: userProtectedDirectories)
                    plan.destinationFolder = try root.inspectTarget("", receipt.target, external: trash)
                    guard reserved.insert(destination.path.lowercased()).inserted else {
                        throw RuleError("Another file in this review has the same name in Trash.")
                    }
                } catch {
                    plan.blockedReason = error.localizedDescription
                }
                plans.append(plan)
            } catch {
                unmatched.append(UnmatchedFile(name: member.relativePath, reason: error.localizedDescription))
            }
        }
        return PreviewReport(plans: plans, unmatched: unmatched)
    }
}

extension Engine {
    static func prepareArchivePlan(_ plan: Plan, userProtectedDirectories: [String]) throws -> MoveReceipt {
        let source = plan.source.lastPathComponent
        let target = plan.destination.lastPathComponent
        guard safeName(source), safeName(target) else { throw RuleError("Check the archive filenames and preview again.") }
        if let member = plan.archiveSource {
            let transfer = member.transfer
            guard plan.trash, let selected = plan.externalDestination,
                  transfer.target == source, source == target, transfer.result == plan.original else {
                throw RuleError("The archive review changed. Preview again.")
            }
            let root = try Directory(transfer.rootPath, expected: transfer.rootStamp)
            guard root.identity == plan.root else { throw RuleError("The original source folder changed.") }
            if let reason = try root.ruleProtectionReason(asWatched: true, userProtectedDirectories: userProtectedDirectories) { throw RuleError(reason) }
            let batch = try recordedBatch(root: root, path: transfer.folder, baseStamp: transfer.archiveBaseStamp,
                                          batchStamp: transfer.destinationStamp)
            try batch.requireRuleEndpoint(source, asWatched: true, userProtectedDirectories: userProtectedDirectories)
            guard batch.identity == transfer.destinationID, try batch.readyFile(source) == plan.original else {
                throw RuleError("The archived file moved, changed or is busy. Preview again.")
            }
            let output = try root.selectedDestination(selected)
            try output.requireRuleEndpoint(target, userProtectedDirectories: userProtectedDirectories)
            guard output.identity == plan.destinationFolder, try output.vacant(target) else {
                throw RuleError("The Trash destination changed or is already occupied.")
            }
            var receipt = MoveReceipt(rootPath: transfer.rootPath, source: source, folder: selected.path, target: target,
                                      isExternal: true, original: plan.original, rootID: root.identity,
                                      destinationID: output.identity, rootStamp: root.stamp, destinationStamp: output.stamp,
                                      retainedCount: nil, retained: [:])
            receipt.archiveSourcePath = transfer.folder
            receipt.archiveSourceParentStamp = transfer.archiveBaseStamp
            receipt.archiveSourceStamp = batch.stamp
            receipt.archiveSourceID = batch.identity
            return receipt
        }
        guard let base = plan.datedArchiveBase, !plan.trash, plan.externalDestination == nil, source == target else {
            throw RuleError("An archive transfer must preserve the filename.")
        }
        let rootPath = plan.source.deletingLastPathComponent().path
        let root = try Directory(rootPath)
        guard root.identity == plan.root, try root.readyFile(source) == plan.original else {
            throw RuleError("The source changed or is busy. Preview again.")
        }
        try root.requireRuleEndpoint(source, asWatched: true, userProtectedDirectories: userProtectedDirectories)
        let day = archiveDay(Date())
        guard plan.destination.deletingLastPathComponent().lastPathComponent == day else {
            throw RuleError("The archive transfer date changed. Preview again.")
        }
        for (name, expected) in plan.retained {
            guard try root.readyFile(name) == expected else { throw RuleError("A retained file changed. Preview again.") }
        }
        let path = base + "/" + day
        let targetDirectory = try root.currentPath() + "/" + path
        if let reason = ruleLocationProtectionReason(targetDirectory, userProtectedDirectories: userProtectedDirectories)
            ?? ApplicationPathProtection.reason(for: target)
            ?? ApplicationPathProtection.userProtectionReason(for: targetDirectory + "/" + target, userProtectedDirectories: userProtectedDirectories) {
            throw RuleError(reason)
        }
        let output = try prepareArchiveTarget(root: root, path: path, baseStamp: plan.archiveBaseStamp,
                                              batchID: plan.destinationFolder)
        try output.batch.requireRuleEndpoint(target, userProtectedDirectories: userProtectedDirectories)
        guard try output.batch.vacant(target) else { throw RuleError("The archive destination name is already taken.") }
        var receipt = MoveReceipt(rootPath: rootPath, source: source, folder: path, target: target,
                                  isExternal: false, original: plan.original, rootID: root.identity,
                                  destinationID: output.batch.identity, rootStamp: root.stamp,
                                  destinationStamp: output.batch.stamp,
                                  retainedCount: plan.retained.isEmpty ? nil : plan.retained.count, retained: plan.retained)
        receipt.datedArchiveBase = base
        receipt.archiveBaseStamp = output.base.stamp
        return receipt
    }

    static func archiveSourceMatches(_ member: ArchiveMember, folder: WatchedFolder) -> Bool {
        let transfer = member.transfer
        guard transfer.matches(folder), let result = transfer.result else { return false }
        do {
            let root = try Directory(folder.path, expected: transfer.rootStamp)
            let batch = try recordedBatch(root: root, path: transfer.folder, baseStamp: transfer.archiveBaseStamp,
                                          batchStamp: transfer.destinationStamp)
            guard root.identity == transfer.rootID, batch.identity == transfer.destinationID else { return false }
            return try batch.readyFile(transfer.target, includeBusy: true) == result
        } catch { return false }
    }
}
