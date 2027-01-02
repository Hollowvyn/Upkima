import Darwin
import FileSafety
import Foundation
import RuleCore

extension DateRoute {
    enum Purpose { case preview, prepare, reopen }

    /// Always start from an authorized root. Missing children are created only
    /// during prepare. Reopen requires the complete stamped chain.
    mutating func traverse(from root: Directory, for purpose: Purpose, protected: [String] = []) throws -> Directory? {
        let dates = names.dropFirst(base == nil ? 1 : 0)
        guard (1...3).contains(dates.count), names.allSatisfy(Engine.safeName),
              stamps.count <= names.count, purpose != .reopen || stamps.count == names.count else {
            throw RuleError("Invalid date folder route.")
        }
        for (index, name) in dates.enumerated() {
            guard name.utf8.count == (index == 0 ? 4 : 2), name.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(name), value > 0, value <= [9999, 12, 31][index] else {
                throw RuleError("Invalid date folder component.")
            }
        }
        var parent = try base.map { try root.selectedDestination($0) } ?? root
        let path = try parent.currentPath()
        if let reason = ruleLocationProtectionReason(path, userProtectedDirectories: protected) { throw RuleError(reason) }
        var intended = path
        for name in names {
            intended += "/" + name
            if let reason = ApplicationPathProtection.reason(for: intended, userProtectedDirectories: protected) { throw RuleError(reason) }
        }
        for (index, name) in names.enumerated() {
            if index >= stamps.count {
                if purpose == .preview, try parent.vacant(name) { return nil }
                if purpose == .prepare {
                    try parent.requireRuleEndpoint(name, userProtectedDirectories: protected)
                    if mkdirat(parent.fd, name, 0o700) != 0 && errno != EEXIST {
                        throw fileError("Couldn’t create the date folder")
                    }
                }
            }
            let child = try Directory(parent: parent, child: name)
            if index < stamps.count {
                guard child.stamp == stamps[index] else { throw RuleError("A destination folder changed. Preview again.") }
            } else {
                stamps.append(child.stamp)
            }
            if let reason = try child.ruleProtectionReason(userProtectedDirectories: protected) { throw RuleError(reason) }
            parent = child
        }
        return parent
    }
}
