import FileSafety
import Foundation

/// The configured archive directory has a stable location approval token.
/// Historical archive paths remain protected when the user chooses another root.
package struct ApplicationBackupLocation: Codable, Equatable, Sendable {
    package let path: String
    package let approvalToken: String

    package init(path: String, approvalToken: String) {
        self.path = path
        self.approvalToken = approvalToken
    }
}

package struct ApplicationBackupLocations: Codable, Equatable, Sendable {
    let current: ApplicationBackupLocation?
    let protectedRoots: [String]
}

public struct Configuration: Codable, Equatable, Sendable {
    public var folders: [WatchedFolder] = []
    package var sidebarGroups: [FolderGroup] = []
    public var checkUpdates = false
    public var protectedDirectories: [String]?
    package private(set) var applicationBackupLocations: ApplicationBackupLocations?

    public var protectedDirectoryPaths: [String] {
        get { protectedDirectories ?? [] }
        set { protectedDirectories = newValue.isEmpty ? nil : newValue }
    }

    package var currentApplicationBackupLocation: ApplicationBackupLocation? {
        applicationBackupLocations?.current
    }

    package var applicationBackupProtectedRoots: [String] {
        guard let locations = applicationBackupLocations else { return [] }
        let current = locations.current.map { [$0.path] } ?? []
        return Set(locations.protectedRoots + current).sorted()
    }

    package var effectiveProtectedDirectoryPaths: [String] {
        let archiveRoots = applicationBackupProtectedRoots
        guard !archiveRoots.isEmpty else { return protectedDirectoryPaths }
        return Set(protectedDirectoryPaths + archiveRoots).sorted()
    }

    public init() {}

    package mutating func setApplicationBackupLocation(_ location: ApplicationBackupLocation?) {
        let roots = Set(applicationBackupProtectedRoots + (location.map { [$0.path] } ?? [])).sorted()
        applicationBackupLocations = roots.isEmpty ? nil : ApplicationBackupLocations(current: location, protectedRoots: roots)
    }

    package func validateBackupLocations() throws {
        guard applicationBackupProtectedRoots.allSatisfy(Engine.validDirectoryPath),
              currentApplicationBackupLocation.map({ !$0.approvalToken.isEmpty && $0.approvalToken.utf8.count < 1024 }) ?? true else {
            throw RuleError("Choose a verified application backup directory.")
        }
    }

    private enum CodingKeys: String, CodingKey {
        case folders, sidebarGroups, checkUpdates, protectedDirectories, manualProtectedDirectories, applicationBackupLocations
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        folders = try values.decode([WatchedFolder].self, forKey: .folders)
        sidebarGroups = try values.decodeIfPresent([FolderGroup].self, forKey: .sidebarGroups) ?? []
        checkUpdates = try values.decode(Bool.self, forKey: .checkUpdates)
        let legacy = try values.decodeIfPresent([String].self, forKey: .protectedDirectories)
        applicationBackupLocations = try values.decodeIfPresent(ApplicationBackupLocations.self, forKey: .applicationBackupLocations)
        if applicationBackupLocations != nil, let manual = try values.decodeIfPresent([String].self, forKey: .manualProtectedDirectories) {
            let archived = Set(applicationBackupProtectedRoots)
            // Keep any extra legacy protections, including paths from a
            // client that did not distinguish manual and archive protections.
            protectedDirectoryPaths = manual + (legacy ?? []).filter { !archived.contains($0) && !manual.contains($0) }
        } else {
            protectedDirectories = legacy
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(folders, forKey: .folders)
        if !sidebarGroups.isEmpty { try values.encode(sidebarGroups, forKey: .sidebarGroups) }
        try values.encode(checkUpdates, forKey: .checkUpdates)
        if applicationBackupLocations != nil {
            // An older folder client still sees the effective protections.
            // Only the current client may interpret the archive setting itself.
            try values.encode(effectiveProtectedDirectoryPaths, forKey: .protectedDirectories)
            try values.encode(protectedDirectoryPaths, forKey: .manualProtectedDirectories)
            try values.encodeIfPresent(applicationBackupLocations, forKey: .applicationBackupLocations)
        } else {
            try values.encodeIfPresent(protectedDirectories, forKey: .protectedDirectories)
        }
    }

    package func rulesExportConfiguration() -> Configuration {
        var export = self
        export.protectedDirectoryPaths = effectiveProtectedDirectoryPaths
        export.applicationBackupLocations = nil
        export.sidebarGroups = []
        for i in export.folders.indices {
            for j in export.folders[i].rules.indices {
                export.folders[i].rules[j].documentMatch?.approval = nil
                export.folders[i].rules[j].documentMatch?.allowNames = nil
            }
        }
        return export
    }
}

public struct WatchedFolder: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var path: String
    public var watching: Bool
    public var rules: [Rule]
    // Missing in v1. Never expand a previously authorized watch on upgrade.
    public var includeExisting: Bool?
    public var recursionDepth: Int?
    /// Expire only tracked successful dated archive transfers for this source.
    public var archiveRetentionDays: Int?
    public init(id: UUID = UUID(), path: String, watching: Bool = false, rules: [Rule] = []) {
        self.id = id
        self.path = path
        self.watching = watching
        self.rules = rules
    }

    public var hasCleanup: Bool {
        archiveRetentionDays != nil || rules.contains { rule in
            rule.enabled && (rule.keepNewest != nil || rule.isTimed || rule.trash == true)
        }
    }

    public var title: String { (path as NSString).lastPathComponent }

    // Persist only the identity of the directory the user chose. Device numbers
    // can change when a drive is remounted, so pair inode with birth time.
    package var selection: FolderStamp?

    public func hasSameSelection(as other: WatchedFolder) -> Bool {
        path == other.path && selection == other.selection
    }
}

package struct FolderStamp: Codable, Sendable, Equatable {
    package var volumeID: String?
    package let inode: UInt64
    package let seconds: Int
    package let nanos: Int

    package init(inode: UInt64, seconds: Int, nanos: Int) {
        self.inode = inode
        self.seconds = seconds
        self.nanos = nanos
    }
}

public struct Destination: Codable, Equatable, Sendable {
    public let path: String
    package let stamp: FolderStamp

    private enum CodingKeys: CodingKey { case path, stamp }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(String.self, forKey: .path)
        // A portable label has no local authority and can never match a directory.
        stamp = try container.decodeIfPresent(FolderStamp.self, forKey: .stamp)
            ?? FolderStamp(inode: 0, seconds: 0, nanos: 0)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(path, forKey: .path)
        if stamp.inode != 0 { try container.encode(stamp, forKey: .stamp) }
    }

    package init(path: String, stamp: FolderStamp) {
        self.path = path
        self.stamp = stamp
    }
}

public enum ConflictPolicy: String, CaseIterable, Codable, Sendable {
    case block = "Block", skip = "Skip", unique = "Use a unique name"
}

public struct Rule: Codable, Equatable, Identifiable, Sendable {
    public enum CaptureKind: String, CaseIterable, Codable, Sendable {
        case screenshot, screenRecording

        public var label: String {
            switch self {
            case .screenshot: "Screenshot"
            case .screenRecording: "Screen recording"
            }
        }
    }

    public var id: UUID
    public var name: String
    public var extensions: [String]
    public var contains: String
    public var destination: String
    public var prefix: String
    /// Older rules default to ordinary moves without count-based retention.
    public var keepNewest: Int?
    public var ignore: Bool?
    public var trash: Bool?
    public var conditions: Conditions?
    public var additionalConditions: [RuleCondition]?
    public var documentMatch: DocumentMatch?
    public var orderedActions: [RuleAction]?
    public var conflictPolicy: ConflictPolicy?
    public var filenamePattern: FilenamePattern?
    public var renamePattern: String?
    /// Restrict matching to captures with verifiable local capture timestamps.
    public var captureKind: CaptureKind?
    public var renameInPlace: Bool?
    public var dateFolders: DateFolders?
    /// Place files in a dated direct child of the named archive directory.
    public var datedArchive: Bool?
    public var externalDestination: Destination?
    public var needsDestination: Bool?
    public var destinationLabel: String {
        if let orderedActions { return orderedActions.map { $0.kind.label + " " + $0.value }.joined(separator: " → ") }
        if ignore == true { return "Keep in place" }
        if trash == true { return "macOS Trash" }
        if renameInPlace == true { return "Rename in place" }
        if datedArchive == true { return destination + "/YYYY-MM-DD" }
        return externalDestination?.path ?? destination
    }
    public var enabled: Bool
    public init(id: UUID = UUID(), name: String, extensions: [String], contains: String = "",
                destination: String, prefix: String = "", enabled: Bool = true) {
        self.id = id
        self.name = name
        self.extensions = extensions
        self.contains = contains
        self.destination = destination
        self.prefix = prefix
        self.enabled = enabled
    }
}

public struct Activity: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let date: Date
    public let folderID: UUID
    public let ruleName: String
    public let source: String
    public let destination: String
    public var error: String?
    public var receipt: MoveReceipt?
    public var batchID: UUID?
    public var automatic: Bool?
    public var trashed: Bool?
    package var sequenceID: UUID?
    package var ordinaryRename: Bool?
    package var archiveRuleID: UUID?
    package var archiveMemberID: UUID?
    public var undoneAt: Date?
    public var undoError: String?
    public var canUndo: Bool { error == nil && undoneAt == nil && receipt?.canUndo == true }
    public init(id: UUID = UUID(), date: Date = Date(), folderID: UUID,
                ruleName: String, source: String, destination: String, error: String? = nil) {
        self.id = id
        self.date = date
        self.folderID = folderID
        self.ruleName = ruleName
        self.source = source
        self.destination = destination
        self.error = error
    }
}

extension Configuration {
    /// Reject new unsafe routes and attempts to reactivate legacy rules. An
    /// existing protected route can still be reviewed, disabled or removed,
    /// and cannot prevent edits to an unrelated folder after an upgrade.
    package func validateProtectedLocations(replacing previous: Configuration) throws {
        try validateBackupLocations()
        guard effectiveProtectedDirectoryPaths.allSatisfy(Engine.validDirectoryPath) else {
            throw RuleError("Select valid absolute folders in Protected Directories.")
        }
        for folder in folders {
            let prior = previous.folders.first(where: { $0.id == folder.id })
            let selectedAgain = prior?.hasSameSelection(as: folder) != true
            let activating = folder.watching && prior?.watching != true
            for rule in folder.rules where rule.enabled && rule.ignore != true {
                guard selectedAgain || activating || prior?.rules.contains(rule) != true else { continue }
                if let reason = ApplicationPathProtection.reason(for: folder.path, userProtectedDirectories: effectiveProtectedDirectoryPaths) {
                    throw RuleError(reason)
                }
                if rule.trash == true { continue }
                let target = rule.externalDestination?.path ?? folder.path + "/" + rule.destination
                if let reason = ApplicationPathProtection.reason(for: target, userProtectedDirectories: effectiveProtectedDirectoryPaths) {
                    throw RuleError(reason)
                }
            }
        }
    }

    /// A rule may place files in a child of a watched directory (we never
    /// descend) but must never feed another watcher's top level.
    public func validateRoutes(protectedPath: String) throws {
        func canonical(_ path: String) -> String {
            let normalized = "/" + path.split(separator: "/").joined(separator: "/").lowercased()
            return normalized.hasPrefix("/var/") || normalized.hasPrefix("/tmp/") ? "/private" + normalized : normalized
        }
        let data = canonical(protectedPath)
        func protected(_ path: String) -> Bool {
            let target = canonical(path)
            return target == data || target.hasPrefix(data + "/")
        }
        func insideTrash(_ path: String) -> Bool {
            canonical(path).split(separator: "/").contains { $0 == ".trash" || $0 == ".trashes" }
        }
        for folder in folders {
            if let depth = folder.recursionDepth, !(1...5).contains(depth) {
                throw RuleError("Choose between one and five subfolder levels.")
            }
            if let days = folder.archiveRetentionDays {
                guard (1...36_500).contains(days), folder.rules.contains(where: { $0.datedArchive == true }) else {
                    throw RuleError("Set archive retention from 1 to 36,500 days and choose a dated archive rule.")
                }
            }
            let root = canonical(folder.path)
            if folders.contains(where: { other in
                guard other.id != folder.id else { return false }
                let otherRoot = canonical(other.path)
                return otherRoot == root || otherRoot.hasPrefix(root + "/") || root.hasPrefix(otherRoot + "/")
            }) {
                throw RuleError("Choose distinct watched folders without nested roots.")
            }
            guard !insideTrash(folder.path) else {
                throw RuleError("Choose a source outside macOS Trash.")
            }
            guard !protected(folder.path) else {
                throw RuleError("Choose a folder outside the Upkima data directory.")
            }
            for rule in folder.rules where rule.enabled {
                try Engine.validate(rule)
                if let actions = rule.orderedActions {
                    var path = folder.path
                    for action in actions where action.kind != .rename {
                        path += "/" + action.value
                        guard !protected(path), !insideTrash(path) else {
                            throw RuleError("Choose a sequence outside Trash and Upkima data.")
                        }
                    }
                    continue
                }
                if rule.ignore == true || rule.trash == true || rule.renameInPlace == true { continue }
                let target = rule.externalDestination?.path ?? folder.path + "/" + rule.destination
                guard !insideTrash(target) else {
                    throw RuleError("For macOS Trash, select Move to Trash in the rule editor.")
                }
                if !rule.templateFields.isEmpty, rule.externalDestination == nil, rule.destination.contains("{"),
                   data.split(separator: "/").dropLast().elementsEqual(root.split(separator: "/")) {
                    throw RuleError("Choose a fixed destination beside the Upkima data directory.")
                }
                if rule.dateFolders != nil {
                    let dynamic = rule.externalDestination == nil && !rule.templateFields.isEmpty && rule.destination.contains("{")
                    let prefix = (dynamic ? root : canonical(target)) + "/"
                    guard !data.hasPrefix(prefix), !folders.contains(where: { canonical($0.path).hasPrefix(prefix) }) else {
                        throw RuleError("Choose a date folder outside the parents of watched folders and Upkima data.")
                    }
                }
                guard !protected(target) else {
                    throw RuleError("Choose a destination outside the Upkima data directory.")
                }
                if folders.contains(where: { other in
                    canonical(other.path) == canonical(target) ||
                    (other.selection != nil && other.selection == rule.externalDestination?.stamp)
                }) {
                    throw RuleError("A destination can’t be a watched folder. Choose another folder to prevent repeated moves.")
                }
            }
        }
    }
}
