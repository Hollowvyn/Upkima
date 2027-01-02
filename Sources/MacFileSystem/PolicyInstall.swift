import Foundation
import RuleCore

package enum PolicyInstall {
    /// Update only the sources named in this policy. A source at the same path
    /// retains its installed identifier, so applying the same policy is a no-op.
    /// Replacing that source's ordered rules is intentional and reversible.
    package static func proposal(_ policy: PolicyDocument, root: String?, previous: Configuration,
                                 protectedPath: String) throws -> Configuration {
        let proposed = try policy.resolved(root: root, protectedPath: protectedPath)
        var next = previous
        if policy.updatesSpecified { next.checkUpdates = proposed.checkUpdates }
        // A portable policy may add protections; it cannot revoke existing ones.
        var protected = Set(next.effectiveProtectedDirectoryPaths)
        let additions = proposed.protectedDirectoryPaths.filter { protected.insert($0).inserted }
        if !additions.isEmpty { next.protectedDirectoryPaths += additions }
        for source in proposed.folders {
            let key = PolicyDocument.normalized(source.path).lowercased()
            let matching = next.folders.firstIndex { PolicyDocument.normalized($0.path).lowercased() == key }
            if let owner = next.folders.firstIndex(where: { $0.id == source.id }), owner != matching {
                throw PolicyError("Folder id \(source.id) already belongs to a different path.")
            }
            let old = matching.map { next.folders[$0] }
            var pinned = try WatchedFolder.selected(path: source.path)
            if let old, let stamp = old.selection, pinned.selection != stamp {
                throw PolicyError("The selected source folder was replaced: \(source.path). Reselect it in Upkima first.")
            }
            pinned.id = old?.id ?? source.id
            pinned.watching = source.watching
            pinned.includeExisting = source.includeExisting
            pinned.recursionDepth = source.recursionDepth
            pinned.archiveRetentionDays = source.archiveRetentionDays
            let directory = try Directory(pinned.path, expected: pinned.selection)
            pinned.rules = try source.rules.map { rule in
                var selected = rule
                if let target = rule.externalDestination {
                    let destination = try Destination.selected(path: target.path)
                    _ = try directory.selectedDestination(destination)
                    if let prior = old?.rules.first(where: { $0.id == rule.id })?.externalDestination,
                       prior.path == target.path, prior.stamp != destination.stamp {
                        throw PolicyError("The selected destination was replaced: \(target.path). Reselect it in Upkima first.")
                    }
                    selected.externalDestination = destination
                }
                return selected
            }
            if let matching { next.folders[matching] = pinned }
            else { next.folders.append(pinned) }
        }
        try PolicyDocument.validate(next, protectedPath: protectedPath)
        try next.validateProtectedLocations(replacing: previous)
        return next
    }

    /// A rollback may restore previously enabled watches. Verify all pinned
    /// directories before reauthorizing them, including external destinations.
    package static func verifySelections(_ configuration: Configuration) throws {
        for folder in configuration.folders where folder.watching {
            let selected = try WatchedFolder.selected(path: folder.path)
            guard folder.hasSameSelection(as: selected) else {
                throw PolicyError("The source has changed: \(folder.path). Pause and reselect the folder first.")
            }
            for rule in folder.rules where rule.enabled {
                if let destination = rule.externalDestination,
                   try Destination.selected(path: destination.path) != destination {
                    throw PolicyError("The destination has changed: \(destination.path). Reselect it first.")
                }
            }
        }
    }
}
