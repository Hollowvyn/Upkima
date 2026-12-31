import AppUpdates
import Foundation
import HomebrewUpdate
import InstalledApps

package struct AppDiscovery: Sendable {
    private let inventory: InstalledAppsService
    let catalog: CaskCatalog

    package init(inventory: InstalledAppsService = InstalledAppsService()) {
        self.inventory = inventory
        catalog = .live()
    }

    init(roots: [URL], prefixes: [URL], catalog: CaskCatalog,
         owns: @escaping @Sendable (URL, String, URL, String) -> Bool) {
        inventory = InstalledAppsService(roots: roots, prefixes: prefixes, owns: owns)
        self.catalog = catalog
    }

    package func scan() async throws -> ScanResult {
        try Task.checkCancellation()
        let local = try await inventory.refresh()
        var warning: String?
        var releases: [String: CaskRelease] = [:]
        do {
            let tokens = Set(local.caskLinks.values.joined().filter(\.hasReceipt).map(\.token))
            releases = try await catalog.fetch(tokens: tokens)
        } catch {
            try Task.checkCancellation()
            warning = "Couldn’t refresh Homebrew’s catalog. Check again before updating."
        }
        if local.incomplete {
            warning = "Some application or Homebrew locations couldn’t be read. Check access and try again."
        }
        let groups = Dictionary(grouping: local.applications) { $0.bundleID.lowercased() }
        // App Updates retains its original scope and feature-specific policy.
        // Other copies can still make a replacement ambiguous.
        let rows = try local.applications.filter { $0.location == .applicationRoot }.map { app in
            try Task.checkCancellation()
            return classify(app, duplicate: groups[app.bundleID.lowercased()]?.count != 1, links: app.homebrewLinks,
                            releases: releases, incomplete: local.incomplete)
        }
        return ScanResult(apps: rows, warning: warning)
    }

    private func classify(
        _ app: InstalledApplication, duplicate: Bool, links: [CaskLink], releases: [String: CaskRelease], incomplete: Bool
    ) -> InstalledApp {
        if app.bundleID == "local.FolderRules.app" {
            return app.row(.selfUpdate, "Use Check for Updates in Upkima.")
        }
        guard !app.bundleID.isEmpty else { return app.row(.unknown, "The app identifier couldn’t be read.") }
        guard !duplicate else { return app.row(.review, "More than one copy has this app identifier.") }
        if app.fromStore {
            return links.isEmpty ? app.row(.appStore, "Check the App Store for updates.")
                : app.row(.review, "Both Homebrew and the App Store have records for this app.")
        }
        if app.bundleID.hasPrefix("com.native-instruments."), app.bundleID != "com.native-instruments.nativeaccess2" {
            return app.row(.nativeAccess, "Check this edition in Native Access.")
        }
        guard let link = links.first else {
            if app.hasUpdater || ["com.google.Chrome", "com.spotify.client", "com.native-instruments.nativeaccess2",
                                    "com.runningwithcrayons.Alfred", "com.valvesoftware.steam"].contains(app.bundleID) {
                return app.row(.openApp, "Check for updates in the app.")
            }
            return app.row(.unknown, "No verified update source.")
        }
        guard links.count == 1, link.path == app.url.path, link.hasReceipt, link.isSymbolicLink else {
            return app.row(.review, "Homebrew’s records don’t identify this exact copy.")
        }
        guard let entry = releases[link.token], entry.appName == app.url.lastPathComponent else {
            return app.row(.unknown, "No compatible Homebrew release could be verified.")
        }
        guard entry.identifiers.isEmpty || entry.identifiers.contains(app.bundleID) else {
            return app.row(.review, "The app identifier differs from Homebrew’s record.")
        }
        let candidate = compare(app, link: link, entry: entry)
        if incomplete, case .homebrew = candidate.route {
            return app.row(.review, "The installed application inventory is incomplete.",
                           available: candidate.available, major: candidate.isMajor)
        }
        return candidate
    }

    private func compare(_ app: InstalledApplication, link: CaskLink, entry: CaskRelease) -> InstalledApp {
        guard let installed = AppVersion(app.version), installed.number == app.version,
              let receipt = AppVersion(link.installed),
              let target = AppVersion(entry.release) else {
            return app.row(.unknown, "The version numbers can’t be compared reliably.")
        }
        guard receipt <= installed,
              receipt != installed || receipt.build == nil || receipt.build == Int(app.build) else {
            return app.row(.review, "The installed version or build conflicts with Homebrew’s receipt.")
        }
        if target < installed { return app.row(.current, "This copy is newer than Homebrew’s release.") }
        if target == installed {
            guard let build = target.build else { return app.row(.current) }
            guard let actual = Int(app.build) else { return app.row(.unknown, "Couldn’t compare build numbers.") }
            if build <= actual { return app.row(.current) }
            return app.row(.review, "Only the build number changed.", available: "\(target.number) (\(build))")
        }
        let major = installed.major != target.major
        if let build = target.build {
            guard let actual = Int(app.build), build > actual else {
                return app.row(.review, "Couldn’t confirm that this build is newer.")
            }
        }
        if entry.identifiers.isEmpty {
            return app.row(.review, "Homebrew didn’t provide an app identifier to verify.")
        }
        if let reason = entry.reviewReason {
            return app.row(.review, reason, available: target.number, major: major)
        }
        guard app.hasExecutable, !app.build.isEmpty,
              link.verified else {
            return app.row(.review, "Check Homebrew’s installation record, permissions and pins.",
                           available: target.number, major: major)
        }
        let offer = CaskOffer(brew: link.brew, token: link.token, installed: link.installed, release: entry.release)
        return app.row(.homebrew(offer), available: target.number, major: major)
    }
}
