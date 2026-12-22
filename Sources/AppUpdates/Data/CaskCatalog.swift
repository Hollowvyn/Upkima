import Foundation
import HomebrewUpdate

/// The only network request is for the public catalog. No installed identifiers,
/// cask names, versions or file paths are included in that request.
struct CaskCatalog: Sendable {
    typealias Request = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    let cache: URLCache
    let request: Request

    static func live() -> CaskCatalog {
        let directory = URL.cachesDirectory.appendingPathComponent("local.FolderRules.app/Homebrew")
        let cache = URLCache(memoryCapacity: 0, diskCapacity: 64 * 1024 * 1024, directory: directory)
        return CaskCatalog(cache: cache) { try await URLSession.shared.data(for: $0) }
    }

    func fetch(tokens: Set<String>) async throws -> [String: CaskRelease] {
        guard !tokens.isEmpty else { return [:] }
        let endpoint = URL(string: "https://formulae.brew.sh/api/cask.json")!
        let key = URLRequest(url: endpoint)
        let saved = cache.cachedResponse(for: key)
        var check = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        check.httpShouldHandleCookies = false
        check.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let tag = (saved?.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "ETag")
        check.setValue(tag, forHTTPHeaderField: "If-None-Match")
        let (data, response) = try await request(check)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url == endpoint else { throw URLError(.badServerResponse) }

        // Only a server-validated cache hit counts as a successful check.
        if http.statusCode == 304, let saved, tag != nil {
            do { return try Self.parse(saved.data, tokens: tokens) }
            catch {
                cache.removeCachedResponse(for: key)
                throw error
            }
        }
        guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
        let catalog = try Self.parse(data, tokens: tokens)
        cache.storeCachedResponse(CachedURLResponse(response: http, data: data), for: key)
        return catalog
    }

    static func parse(_ data: Data, tokens: Set<String>) throws -> [String: CaskRelease] {
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [Any], !rows.isEmpty else {
            throw URLError(.cannotParseResponse)
        }
        var releases: [String: CaskRelease] = [:]
        var seen: Set<String> = []
        var hasRecords = false
        for case let row as NSDictionary in rows {
            guard let token = row["token"] as? String else { continue }
            if !hasRecords, row["tap"] as? String == "homebrew/cask", row["version"] is String {
                hasRecords = true
            }
            guard tokens.contains(token) else { continue }
            guard seen.insert(token).inserted, let entry = row as? [String: Any] else {
                releases[token] = nil
                continue
            }
            releases[token] = CaskRelease(entry, token: token)
        }
        guard hasRecords else { throw URLError(.cannotParseResponse) }
        return releases
    }
}

struct CaskRelease: Sendable {
    let release: String
    let appName: String
    let identifiers: [String]
    let reviewReason: String?

    static var platform: String? {
        let system = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        let releases = [14: "sonoma", 15: "sequoia", 26: "tahoe", 27: "golden_gate"]
        guard let name = releases[system] else { return nil }
        #if arch(arm64)
        return "arm64_\(name)"
        #else
        return name
        #endif
    }

    init?(_ row: [String: Any], token: String, platform: String? = Self.platform) {
        guard let platform, let supported = row["supported_platforms"] as? [String], supported.contains(platform),
              let variations = row["variations"] as? [String: [String: Any]] else { return nil }
        let platformFields = variations[platform] ?? [:]
        let entry = row.merging(platformFields, uniquingKeysWith: { _, new in new })
        guard entry["tap"] as? String == "homebrew/cask", entry["full_token"] as? String == token,
              entry["token"] as? String == token,
              entry["disabled"] as? Bool == false, entry["deprecated"] as? Bool == false,
              let version = entry["version"] as? String,
              let artifacts = entry["artifacts"] as? [[String: Any]] else { return nil }
        let apps = artifacts.compactMap { ($0["app"] as? [Any])?.first as? String }
        guard apps.count == 1, let name = apps.first else { return nil }
        release = version
        appName = name
        identifiers = artifacts.flatMap { $0["uninstall"] as? [[String: Any]] ?? [] }.flatMap { item -> [String] in
            if let id = item["quit"] as? String { return [id] }
            return item["quit"] as? [String] ?? []
        }
        let hash = entry["sha256"] as? String
        let deps = entry["depends_on"] as? [String: Any]
        let target = URL(fileURLWithPath: "/Applications").appendingPathComponent(name)
        if entry["pinned"] as? Bool != false {
            reviewReason = "Check whether Homebrew has pinned this version."
        } else if !(entry["caveats"] is NSNull) {
            reviewReason = "Review Homebrew’s instructions before updating."
        } else if hash?.wholeMatch(of: /[0-9a-fA-F]{64}/) == nil {
            reviewReason = "Homebrew didn’t provide a download checksum."
        } else if deps?.keys.allSatisfy({ ["macos", "arch"].contains($0) }) != true {
            reviewReason = "This update may also change other packages."
        } else if !CaskTarget.supports(artifacts: artifacts, app: target) {
            reviewReason = "This update includes extra installation or removal steps."
        } else {
            reviewReason = nil
        }
    }
}
