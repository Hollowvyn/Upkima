import FileSafety
import Foundation

/// Fresh user settings are read at every effect boundary. A lock follows a
/// known bundle identifier across installed versions, or an explicitly locked
/// exact path when the identifier is unavailable.
package struct ApplicationCleanerProtection: Sendable {
    package let userProtectedDirectories: [String]
    package let lockedBundleIDs: Set<String>
    package let lockedPaths: Set<String>
    package let protectRunningApplications: Bool

    package init(userProtectedDirectories: [String] = [], lockedBundleIDs: Set<String> = [],
                 lockedPaths: Set<String> = [], protectRunningApplications: Bool = true) {
        self.userProtectedDirectories = userProtectedDirectories
        self.lockedBundleIDs = lockedBundleIDs
        self.lockedPaths = lockedPaths
        self.protectRunningApplications = protectRunningApplications
    }

    package func protectionReason(for application: InstalledApplication) -> String? {
        if let reason = persistentReason(for: application) { return reason }
        if protectRunningApplications && application.running {
            return "Running applications are protected by your settings."
        }
        return nil
    }

    func persistentReason(for application: InstalledApplication) -> String? {
        Self.intrinsicReason(for: application) ?? personalReason(bundleID: application.bundleID, url: application.url)
    }

    func personalReason(bundleID: String, url: URL) -> String? {
        if !bundleID.isEmpty && lockedBundleIDs.contains(where: {
            $0.caseInsensitiveCompare(bundleID) == .orderedSame
        }) { return "This application is personally locked." }
        if lockedPaths.contains(where: { path in
            ApplicationPathProtection.userProtectionReason(for: url.path, userProtectedDirectories: [path]) != nil &&
                ApplicationPathProtection.userProtectionReason(for: path, userProtectedDirectories: [url.path]) != nil
        }) { return "This application path is personally locked." }
        if ApplicationPathProtection.overlapsUserProtectedDirectory(url.path, protectedDirectories: userProtectedDirectories) {
            return "This application is inside or contains a user-designated protected directory."
        }
        return nil
    }

    static func intrinsicReason(for application: InstalledApplication) -> String? {
        if ["local.folderrules.app", "local.folderrules.debug.app"].contains(application.bundleID.lowercased()) {
            return "Upkima is always protected from its own Cleaner."
        }
        if application.location == .system || ApplicationPathProtection.kind(of: application.url.path) == .systemManaged {
            return "System applications are always protected."
        }
        return DuplicateApplicationReview.backupOrDevelopmentReason(application)
    }
}
