import AppUpdates
import Foundation
import HomebrewUpdate

package struct AppDiscovery: Sendable {
    let roots: [URL]
    let prefixes: [URL]
    let catalog: CaskCatalog
    let owns: @Sendable (URL, String, URL, String) -> Bool

    package init() {
        self.init(
            roots: [URL(fileURLWithPath: "/Applications"), URL.homeDirectory.appendingPathComponent("Applications")],
            prefixes: [URL(fileURLWithPath: "/opt/homebrew"), URL(fileURLWithPath: "/usr/local")],
            catalog: .live(), owns: CaskTarget.owns
        )
    }

    init(roots: [URL], prefixes: [URL], catalog: CaskCatalog,
         owns: @escaping @Sendable (URL, String, URL, String) -> Bool) {
        self.roots = roots
        self.prefixes = prefixes
        self.catalog = catalog
        self.owns = owns
    }

    package func scan() async throws -> ScanResult {
        try Task.checkCancellation()
        let links = try CaskLink.find(in: prefixes)
        var warning: String?
        var releases: [String: CaskRelease] = [:]
        do {
            let tokens = Set(links.values.joined().filter(\.hasReceipt).map(\.token))
            releases = try await catalog.fetch(tokens: tokens)
        } catch {
            try Task.checkCancellation()
            warning = "Couldn’t refresh Homebrew’s catalog. Check again before updating."
        }
        let inventory = try AppInventory(roots: roots)
        if inventory.incomplete {
            warning = "Some application folders couldn’t be read. Check access and try again."
        }
        let groups = Dictionary(grouping: inventory.bundles, by: \.id)
        let rows = try inventory.bundles.map { app in
            try Task.checkCancellation()
            return classify(
                app, duplicate: groups[app.id]?.count != 1, links: links[app.url.lastPathComponent] ?? [],
                releases: releases
            )
        }
        return ScanResult(apps: rows, warning: warning)
    }

    private func classify(
        _ app: AppBundle, duplicate: Bool, links: [CaskLink], releases: [String: CaskRelease]
    ) -> InstalledApp {
        if app.id == "local.FolderRules.app" {
            return app.row(.selfUpdate, "Use Check for Updates in Folder Rules.")
        }
        guard !app.id.isEmpty else { return app.row(.unknown, "The app identifier couldn’t be read.") }
        guard !duplicate else { return app.row(.review, "More than one copy has this app identifier.") }
        if app.fromStore {
            return links.isEmpty ? app.row(.appStore, "Check the App Store for updates.")
                : app.row(.review, "Both Homebrew and the App Store have records for this app.")
        }
        if app.id.hasPrefix("com.native-instruments."), app.id != "com.native-instruments.nativeaccess2" {
            return app.row(.nativeAccess, "Check this edition in Native Access.")
        }
        guard let link = links.first else {
            if app.hasUpdater || ["com.google.Chrome", "com.spotify.client", "com.native-instruments.nativeaccess2",
                                    "com.runningwithcrayons.Alfred", "com.valvesoftware.steam"].contains(app.id) {
                return app.row(.openApp, "Check for updates in the app.")
            }
            return app.row(.unknown, "No verified update source.")
        }
        guard links.count == 1, link.path == app.url.path, link.hasReceipt else {
            return app.row(.review, "Homebrew’s records don’t identify this exact copy.")
        }
        guard let entry = releases[link.token], entry.appName == app.url.lastPathComponent else {
            return app.row(.unknown, "No compatible Homebrew release could be verified.")
        }
        guard entry.identifiers.isEmpty || entry.identifiers.contains(app.id) else {
            return app.row(.review, "The app identifier differs from Homebrew’s record.")
        }
        return compare(app, link: link, entry: entry)
    }

    private func compare(_ app: AppBundle, link: CaskLink, entry: CaskRelease) -> InstalledApp {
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
              owns(link.brew, link.token, app.url, link.installed) else {
            return app.row(.review, "Check Homebrew’s installation record, permissions and pins.",
                           available: target.number, major: major)
        }
        let offer = CaskOffer(brew: link.brew, token: link.token, installed: link.installed, release: entry.release)
        return app.row(.homebrew(offer), available: target.number, major: major)
    }
}
