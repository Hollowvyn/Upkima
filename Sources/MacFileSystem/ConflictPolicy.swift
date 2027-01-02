import FileSafety
import Foundation
import RuleCore

extension Engine {
    /// Choose once during planning. Execution must never pick a new destination.
    static func resolveConflict(_ target: String, parent: URL, output: Directory?,
                                policy: ConflictPolicy, reserved: Set<String>, next: inout [String: Int],
                                protected: [String]) throws -> String? {
        let intended = parent.appending(component: target, directoryHint: .notDirectory).path
        let key = intended.lowercased()
        if !reserved.contains(key), try output?.vacant(target) != false { return target }
        if let reason = ApplicationPathProtection.reason(for: intended, userProtectedDirectories: protected) {
            throw RuleError(reason)
        }
        guard policy == .unique else { return nil }
        let ext = (target as NSString).pathExtension
        let ending = ext.isEmpty ? "" : "." + ext
        let stem = ext.isEmpty ? target : (target as NSString).deletingPathExtension
        for number in (next[key] ?? 2)...10_001 {
            try Task.checkCancellation()
            let suffix = " \(number)" + ending
            var short = stem
            while !short.isEmpty && short.utf8.count + suffix.utf8.count > 255 { short.removeLast() }
            let candidate = short + suffix
            guard !short.isEmpty, safeName(candidate), RenameTemplate.keepsExtension(of: target, in: candidate) else {
                throw RuleError("The name has no room for a safe number before its extension.")
            }
            let path = parent.appending(component: candidate, directoryHint: .notDirectory).path
            if !reserved.contains(path.lowercased()), try output?.vacant(candidate) != false {
                next[key] = min(number + 1, 10_001)
                return candidate
            }
        }
        throw RuleError("Too many names are taken. Edit this rule and preview again.")
    }
}
