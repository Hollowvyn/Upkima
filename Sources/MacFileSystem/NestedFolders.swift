import Darwin
import Foundation
import RuleCore

extension NestedParent {
    func verifiedDirectory() throws -> Directory {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == chain.count, (1...10).contains(parts.count) else {
            throw RuleError("Invalid nested folder receipt.")
        }
        var directory = try Directory(path, expected: root)
        var url = URL(filePath: path)
        for (name, expected) in zip(parts, chain) {
            url.append(component: name)
            directory = try directory.visibleChild(name, at: url)
            guard directory.identity == expected else {
                throw RuleError("A nested folder changed. Review the source again.")
            }
        }
        return directory
    }
}

extension Directory {
    func visibleChild(_ name: String, at url: URL) throws -> Directory {
        guard Engine.safeName(name), !name.hasPrefix(".") else { throw RuleError("Hidden or invalid child folder.") }
        let child = try Directory(parent: self, child: name)
        let values = try url.resourceValues(forKeys: [.isPackageKey, .isHiddenKey, .isReadableKey])
        guard values.isPackage == false, values.isHidden == false, values.isReadable == true else {
            throw RuleError("Skipped package, hidden or inaccessible folder.")
        }
        return child
    }
}

extension WatchedFolder {
    /// Each child is a separate ordinary-rule scope. The visible and durable
    /// watch stays on the approved root. Never start another event stream.
    func walkChildren(protected: [String], visit: (WatchedFolder, NestedParent) throws -> Void) throws {
        guard let depth = recursionDepth else { return }
        guard (1...5).contains(depth) else { throw RuleError("Invalid subfolder depth.") }
        let root = try Directory(path, expected: selection)
        var visited = Set([root.identity.inode])
        let outputs = rules.filter { $0.externalDestination == nil && $0.renameInPlace != true &&
            $0.trash != true && $0.ignore != true && !$0.destination.isEmpty }.map(\.destination) + rules.flatMap { rule in
            (rule.orderedActions ?? []).filter { $0.kind != .rename }.map(\.value)
        }
        let fixed = Set(outputs.filter { !$0.contains("{") }.map { $0.lowercased() })
        let dynamic = outputs.filter { $0.contains("{") }.map { template in
            (template.prefix { $0 != "{" }.lowercased(), template.reversed().prefix { $0 != "}" }.reversed().map(String.init).joined().lowercased())
        }
        func walk(_ dir: Directory, base: URL, relative: String, chain: [Identity]) throws {
            guard chain.count < depth,
                  try dir.ruleProtectionReason(asWatched: true, userProtectedDirectories: protected) == nil else { return }
            for name in try dir.list().sorted() {
                try Task.checkCancellation()
                var info = stat()
                guard !name.hasPrefix("."), fstatat(dir.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                      info.st_mode & S_IFMT == S_IFDIR, !fixed.contains(name.lowercased()),
                      !dynamic.contains(where: { name.lowercased().hasPrefix($0.0) && name.lowercased().hasSuffix($0.1) }) else { continue }
                let url = base.appending(component: name, directoryHint: .isDirectory)
                guard let child = try? dir.visibleChild(name, at: url),
                      visited.insert(child.identity.inode).inserted else { continue }
                let label = relative.isEmpty ? name : relative + "/" + name
                let node = NestedParent(path: path, root: root.stamp, relative: label, chain: chain + [child.identity])
                var scope = self
                scope.path = url.path
                scope.selection = child.stamp
                scope.recursionDepth = nil
                scope.rules.removeAll { $0.datedArchive == true }
                scope.archiveRetentionDays = nil
                do {
                    guard try child.ruleProtectionReason(asWatched: true, userProtectedDirectories: protected) == nil else { continue }
                    try visit(scope, node)
                    try walk(child, base: url, relative: label, chain: node.chain)
                } catch is CancellationError { throw CancellationError() }
                catch { continue } // An inaccessible child cannot disable an unrelated branch.
            }
        }
        try walk(root, base: URL(filePath: path), relative: "", chain: [])
        _ = try Directory(path, expected: root.stamp)
    }
}

extension Engine {
    static func nestedScan(_ folder: WatchedFolder, only names: Set<String>?, now: Date,
                           protected: [String], inspected: ((String, Snapshot) -> Void)?,
                           report: ((UnmatchedFile) -> Void)?, reader: DocumentReader) throws -> [Plan] {
        var direct = folder
        direct.recursionDepth = nil
        var result = try scan(direct, only: names?.filter { !$0.contains("/") }, now: now,
                              userProtectedDirectories: protected, reader: reader, inspected: inspected, report: report)
        var destinations = Set(result.filter { $0.blockedReason == nil }.map { $0.destination.path.lowercased() })
        try folder.walkChildren(protected: protected) { scope, node in
            let selected = names?.filter { $0.hasPrefix(node.prefix) }.map { String($0.dropFirst(node.prefix.count)) }
                .filter { !$0.contains("/") }
            if selected?.isEmpty == true { return }
            let record: ((UnmatchedFile) -> Void)? = report.map { append in
                { item in
                    append(UnmatchedFile(name: node.prefix + item.name, reason: item.reason, protectedBy: item.protectedBy,
                                         stoppedBy: item.stoppedBy, skippedBy: item.skippedBy))
                }
            }
            let plans = try scan(scope, only: selected.map(Set.init), now: now, userProtectedDirectories: protected,
                                 reader: reader, approvedRoot: folder.selection,
                                 inspected: { inspected?(node.prefix + $0, $1) }, report: record)
            for var plan in plans {
                plan.nested = node
                if plan.blockedReason == nil, !destinations.insert(plan.destination.path.lowercased()).inserted {
                    plan.blockedReason = "Another nested file reserves this destination."
                }
                result.append(plan)
            }
        }
        return result
    }
}
