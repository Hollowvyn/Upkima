import AppUpdates
import Foundation
import InstalledApps

// A cask can append a build or an opaque download ID after a comma. Neither
// participates in ordering marketing versions. Never sort prereleases as numbers.
struct AppVersion: Comparable {
    let number: String
    let build: Int?
    private let parts: [Int]
    var major: Int { parts[0] }

    init?(_ raw: String) {
        guard raw.utf8.count <= 128, raw.wholeMatch(of: /[0-9]+(\.[0-9]+)*(,[a-zA-Z0-9._-]+)?/) != nil
        else { return nil }
        let fields = raw.split(separator: ",")
        number = String(fields[0])
        if fields.count > 1 {
            let suffix = String(fields[1])
            if suffix.wholeMatch(of: /[0-9]+/) != nil, let value = Int(suffix) {
                build = value
            } else {
                // Melodics appends a download UUID, not a comparable build.
                guard UUID(uuidString: suffix) != nil else { return nil }
                build = nil
            }
        } else { build = nil }
        let segments = number.split(separator: ".")
        var values = segments.compactMap { Int($0) }
        guard values.count == segments.count else { return nil }
        while values.count > 1 && values.last == 0 { values.removeLast() }
        parts = values
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.parts == rhs.parts }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
}

package func inspectInstalledCopy(_ app: InstalledApp) -> InstallationState {
    guard app.url.isFileURL, app.url.resolvingSymlinksInPath().path == app.id,
          !app.bundleID.isEmpty else { return .changed }
    guard let copy = ApplicationBundleMetadata(at: app.url),
          copy.bundleID == app.bundleID, copy.hasExecutable, !copy.fromStore, !copy.build.isEmpty else { return .changed }
    if copy.version == app.version && copy.build == app.build {
        guard app.copyIdentity == nil || app.copyIdentity == copy.identity.token else { return .changed }
        return .original
    }
    guard case let .homebrew(offer) = app.route, let target = AppVersion(offer.release),
          copy.version == target.number, target.build == nil || target.build == Int(copy.build)
    else { return .changed }
    return .target(version: copy.version, build: copy.build)
}
