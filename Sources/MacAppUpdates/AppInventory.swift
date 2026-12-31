import AppUpdates
import InstalledApps

// Independent update eligibility is attached to shared local facts only in
// the App Updates feature.
extension InstalledApplication {
    func row(_ route: UpdateRoute, _ note: String = "", available: String? = nil, major: Bool = false) -> InstalledApp {
        InstalledApp(
            url: url, bundleID: bundleID, name: name, version: version.isEmpty ? "Unknown" : version, build: build,
            available: available, route: route, note: note, isMajor: major, copyIdentity: identity?.token
        )
    }
}
