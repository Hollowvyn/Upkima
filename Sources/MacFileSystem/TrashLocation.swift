import Foundation
import RuleCore

/// Ask macOS for this volume's Trash. Never guess a path or create a
/// replacement directory. Only the exact destination name is inspected.
enum TrashLocation {
    static func resolve(for root: URL) throws -> Destination {
        let url = try FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                               appropriateFor: root, create: false)
        guard url.isFileURL, !root.standardizedFileURL.path.hasPrefix(url.standardizedFileURL.path + "/")
        else { throw RuleError("Choose a source outside Trash.") }
        return try Destination.selected(path: url.path)
    }
}
