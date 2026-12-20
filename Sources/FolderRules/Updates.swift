import Foundation
import Observation

@Observable @MainActor
final class Updates {
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0"
    private let repo = Bundle.main.infoDictionary?["PublicReleaseRepository"] as? String ?? ""
    private var upstream: Bool { repo.isEmpty }
    var repository: String { upstream ? "lab421/forel" : repo }
    var subject: String { upstream ? "Forel source" : "Folder Rules" }
    var current: String { upstream ? "1.3.0" : Self.version }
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

    func check() {
        guard !isChecking, let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else { return }
        status = ""
        isChecking = true
        request = Task {
            struct Release: Decodable { let tag_name: String }
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            do {
                var query = URLRequest(url: url, timeoutInterval: 15)
                query.setValue("FolderRules", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await session.data(for: query)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let tag = try JSONDecoder().decode(Release.self, from: data).tag_name
                let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                guard version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil
                else { throw URLError(.cannotParseResponse) }
                guard !Task.isCancelled else { return }
                newer = version.compare(current, options: .numeric) == .orderedDescending
                status = newer ? "\(subject) \(version) is available." : "\(subject) \(current) is up to date."
            } catch {
                guard !Task.isCancelled else { return }
                status = "Couldn’t check releases. Check your connection and try again."
            }
            isChecking = false
        }
    }
}
