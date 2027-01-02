import Foundation

/// An export is plain JSON. Its paths are labels, never authority to access a folder.
public struct Backup: Codable, Sendable {
    public let version: Int
    public let configuration: Configuration
    public static let maximumBytes = 8 * 1024 * 1024

    public init(_ configuration: Configuration, wholeConfiguration: Bool = false) {
        var portable = configuration.rulesExportConfiguration()
        if wholeConfiguration { portable.sidebarGroups = configuration.sidebarGroups }
        for i in portable.folders.indices {
            portable.folders[i].selection = nil
            for j in portable.folders[i].rules.indices {
                if let target = portable.folders[i].rules[j].externalDestination {
                    portable.folders[i].rules[j].externalDestination = Destination(path: target.path,
                        stamp: FolderStamp(inode: 0, seconds: 0, nanos: 0))
                }
            }
        }
        self.configuration = portable
        if configuration.folders.contains(where: { $0.rules.contains { $0.documentMatch?.fields != nil } }) { version = 16; return }
        if configuration.folders.contains(where: { $0.rules.contains { $0.documentMatch != nil } }) { version = 15; return }
        if configuration.folders.contains(where: { $0.rules.contains { $0.orderedActions != nil } }) { version = 14; return }
        if configuration.folders.contains(where: { $0.recursionDepth != nil }) { version = 13; return }
        if wholeConfiguration { version = 12; return }
        // An old client must not silently drop a retention limit or protection.
        if Self.hasConflictPolicy(self.configuration) {
            version = 11
        } else if Self.hasDateFolders(self.configuration) {
            version = 10
        } else if Self.hasOrdinaryRename(self.configuration) {
            version = 9
        } else if Self.hasPatterns(self.configuration) {
            version = 8
        } else if Self.hasDateConditions(self.configuration) {
            version = 7
        } else if Self.hasGroupsOrNegation(self.configuration) {
            version = 6
        } else if Self.hasAdditionalConditions(self.configuration) {
            version = 5
        } else if Self.hasLifecycleRules(self.configuration) {
            version = 4
        } else if !self.configuration.protectedDirectoryPaths.isEmpty {
            version = 3
        } else {
            version = configuration.folders.contains { folder in
                folder.rules.contains { $0.ignore == true || $0.keepNewest != nil || $0.trash == true }
            } ? 2 : 1
        }
    }

    private static func hasConflictPolicy(_ configuration: Configuration) -> Bool {
        configuration.folders.contains { $0.rules.contains { $0.conflictPolicy != nil } }
    }

    private static func hasDateFolders(_ configuration: Configuration) -> Bool {
        configuration.folders.contains { $0.rules.contains { $0.dateFolders != nil } }
    }

    private static func hasOrdinaryRename(_ configuration: Configuration) -> Bool {
        configuration.folders.contains { $0.rules.contains { $0.renameInPlace == true && $0.captureKind == nil } }
    }

    private static func hasPatterns(_ configuration: Configuration) -> Bool {
        configuration.folders.contains { $0.rules.contains { $0.filenamePattern != nil } }
    }

    private static func hasDateConditions(_ configuration: Configuration) -> Bool {
        configuration.folders.contains { folder in
            folder.rules.contains { $0.additionalConditions?.contains(where: \.usesDate) == true }
        }
    }

    private static func hasGroupsOrNegation(_ configuration: Configuration) -> Bool {
        configuration.folders.contains { folder in
            folder.rules.contains { rule in
                rule.additionalConditions?.contains { $0.field == .group || $0.negated == true } == true
            }
        }
    }

    private static func hasAdditionalConditions(_ configuration: Configuration) -> Bool {
        configuration.folders.contains { $0.rules.contains { $0.additionalConditions != nil } }
    }

    private static func hasLifecycleRules(_ configuration: Configuration) -> Bool {
        configuration.folders.contains { folder in
            folder.archiveRetentionDays != nil || folder.rules.contains { rule in
                rule.conditions?.ageBasis != nil || rule.captureKind != nil || rule.renameInPlace != nil
                    || rule.datedArchive != nil
            }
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
        guard (1...16).contains(archive.version),
              archive.version >= 16 || !archive.configuration.folders.contains(where: { $0.rules.contains { $0.documentMatch?.fields != nil } }),
              archive.version >= 15 || !archive.configuration.folders.contains(where: { $0.rules.contains { $0.documentMatch != nil } }),
              !archive.configuration.folders.contains(where: { $0.rules.contains { $0.documentMatch?.approval != nil || $0.documentMatch?.allowNames != nil } }),
              archive.version >= 14 || !archive.configuration.folders.contains(where: { $0.rules.contains { $0.orderedActions != nil } }),
              archive.configuration.folders.allSatisfy({ folder in
                  guard let depth = folder.recursionDepth else { return true }
                  return archive.version >= 13 && (1...5).contains(depth)
              }),
              !hasConflictPolicy(archive.configuration) || archive.version >= 11,
              !hasDateFolders(archive.configuration) || archive.version >= 10,
              !hasOrdinaryRename(archive.configuration) || archive.version >= 9,
              !hasPatterns(archive.configuration) || archive.version >= 8,
              archive.configuration.applicationBackupLocations == nil,
              !hasDateConditions(archive.configuration) || archive.version >= 7,
              !hasGroupsOrNegation(archive.configuration) || archive.version >= 6,
              !hasAdditionalConditions(archive.configuration) || archive.version >= 5,
              !hasLifecycleRules(archive.configuration) || archive.version >= 4,
              archive.configuration.protectedDirectoryPaths.isEmpty || archive.version >= 3,
              archive.configuration.protectedDirectoryPaths.allSatisfy(Engine.validDirectoryPath) else { throw Invalid.format }
        let folders = archive.configuration.folders
        guard archive.version >= 12 || folders.contains(where: { !$0.rules.isEmpty }) else { throw Invalid.empty }
        if archive.version >= 12 {
            guard !folders.isEmpty, Set(folders.map(\.id)).count == folders.count else { throw Invalid.format }
            var checked = archive.configuration
            checked.sidebarGroups = []
            for group in archive.configuration.sidebarGroups { try checked.setGroup(group) }
            guard checked.sidebarGroups == archive.configuration.sidebarGroups else { throw Invalid.format }
        }
        for folder in folders {
            guard folder.path.hasPrefix("/"), folder.path.utf8.count < 4096,
                  folder.path.rangeOfCharacter(from: .controlCharacters) == nil
            else { throw Invalid.format }
            if let days = folder.archiveRetentionDays, !(1...36_500).contains(days) {
                throw Invalid.format
            }
            for rule in folder.rules { try Engine.validate(rule) }
        }
        return archive
    }

    public func rules(forIndex index: Int) -> [Rule] {
        guard configuration.folders.indices.contains(index) else { return [] }
        return configuration.folders[index].rules.map { $0.copyForReview() }
    }

    public enum Invalid: LocalizedError {
        case tooLarge, format, empty
        public var errorDescription: String? {
            switch self {
            case .tooLarge: "Configuration exceeds 8 MB. Choose a smaller file."
            case .format: "Choose a supported version 1–16 JSON export from Upkima or Folder Rules."
            case .empty: "This backup has no rules to import."
            }
        }
    }
}

extension Rule {
    /// Copies carry the rule definition only. Destination approval belongs to the original.
    package func copyForReview() -> Rule {
        var copy = self
        copy.id = UUID()
        copy.enabled = false
        copy.documentMatch?.approval = nil
        copy.documentMatch?.allowNames = nil
        if externalDestination != nil {
            copy.externalDestination = nil
            copy.needsDestination = true
        }
        return copy
    }
}
