import Foundation

/// An export is plain JSON. Its paths are labels, never authority to access a folder.
public struct Backup: Codable, Sendable {
    public let version: Int
    public let configuration: Configuration
    public static let maximumBytes = 8 * 1024 * 1024

    public init(_ configuration: Configuration) {
        self.configuration = configuration.rulesExportConfiguration()
        // An old client must not silently drop a retention limit or protection.
        if !self.configuration.protectedDirectoryPaths.isEmpty {
            version = 3
        } else {
            version = configuration.folders.contains { folder in
                folder.rules.contains { $0.ignore == true || $0.keepNewest != nil || $0.trash == true }
            } ? 2 : 1
        }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumBytes else { throw Invalid.tooLarge }
        return data
    }

    public static func decode(_ data: Data) throws -> Backup {
        guard data.count <= maximumBytes else { throw Invalid.tooLarge }
        let archive: Backup
        do { archive = try JSONDecoder().decode(Self.self, from: data) }
        catch { throw Invalid.format }
        guard [1, 2, 3].contains(archive.version),
              archive.configuration.applicationBackupLocations == nil,
              archive.configuration.protectedDirectoryPaths.isEmpty || archive.version == 3,
              archive.configuration.protectedDirectoryPaths.allSatisfy(Engine.validDirectoryPath) else { throw Invalid.format }
        let folders = archive.configuration.folders
        guard folders.contains(where: { !$0.rules.isEmpty }) else { throw Invalid.empty }
        for folder in folders {
            guard folder.path.hasPrefix("/"), folder.path.utf8.count < 4096,
                  folder.path.rangeOfCharacter(from: .controlCharacters) == nil
            else { throw Invalid.format }
            for rule in folder.rules { try Engine.validate(rule) }
        }
        return archive
    }

    public func rules(forIndex index: Int) -> [Rule] {
        guard configuration.folders.indices.contains(index) else { return [] }
        return configuration.folders[index].rules.map {
            var rule = $0
            rule.id = UUID()
            rule.enabled = false
            // A JSON file never grants permission to read or move to a path.
            if rule.externalDestination != nil {
                rule.externalDestination = nil
                rule.needsDestination = true
            }
            return rule
        }
    }

    public enum Invalid: LocalizedError {
        case tooLarge, format, empty
        public var errorDescription: String? {
            switch self {
            case .tooLarge: "Configuration exceeds 8 MB. Choose a smaller file."
            case .format: "Choose a version 1, 2 or 3 JSON export from Upkima or Folder Rules."
            case .empty: "This backup has no rules to import."
            }
        }
    }
}
