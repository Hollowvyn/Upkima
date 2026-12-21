import Foundation
import Observation

@Observable @MainActor
final class Updates {
    private static let repository = "tobiolutimehin/FolderRules"
    static let endpoint = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    static let releasePage = URL(string: "https://github.com/\(repository)/releases/latest")!
    private static let installedVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    static let version = installedVersion ?? "Development build"
    var status = ""
    var isChecking = false
    var newer = false
    @ObservationIgnored private var request: Task<Void, Never>?

    func stop() {
        request?.cancel()
        request = nil
        newer = false
        isChecking = false
        status = ""
    }

    static func result(for tag: String, installed: String?) throws -> (newer: Bool, status: String) {
        let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard latest.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil else {
            throw URLError(.cannotParseResponse)
        }
        // A bare SwiftPM executable has no app bundle version to compare.
        guard let installed else { return (false, "Latest Folder Rules release: \(latest).") }
        if latest.compare(installed, options: .numeric) == .orderedDescending {
            return (true, "Folder Rules \(latest) is available.")
        }
        return (false, "Folder Rules \(installed) is up to date.")
    }

    func check() {
        guard !isChecking else { return }
        status = ""
        newer = false
        isChecking = true
        request = Task {
            struct Release: Decodable { let tag_name: String }
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            do {
                var query = URLRequest(url: Self.endpoint, timeoutInterval: 15)
                query.setValue("FolderRules", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await session.data(for: query)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let tag = try JSONDecoder().decode(Release.self, from: data).tag_name
                guard !Task.isCancelled else { return }
                (newer, status) = try Self.result(for: tag, installed: Self.installedVersion)
            } catch {
                guard !Task.isCancelled else { return }
                status = "Couldn’t check releases. Check your connection and try again."
            }
            isChecking = false
        }
    }
}
