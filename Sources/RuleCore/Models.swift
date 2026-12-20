import Foundation

public struct Configuration: Codable, Equatable, Sendable {
    public var folders: [WatchedFolder] = []
    public var checkUpdates = false
    public init() {}
}

public struct WatchedFolder: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var path: String
    public var watching: Bool
    public var rules: [Rule]
    // Missing in v1. Never expand a previously authorized watch on upgrade.
    public var includeExisting: Bool?
    public init(id: UUID = UUID(), path: String, watching: Bool = false, rules: [Rule] = []) {
        self.id = id
        self.path = path
        self.watching = watching
        self.rules = rules
    }

    public var title: String { (path as NSString).lastPathComponent }

    // Persist only the identity of the directory the user chose. Device numbers
    // can change when a drive is remounted, so pair inode with birth time.
    var selection: FolderStamp?

    public static func selected(path: String) throws -> WatchedFolder {
        var folder = WatchedFolder(path: path)
        folder.selection = try Directory(path).stamp
        return folder
    }

    public func hasSameSelection(as other: WatchedFolder) -> Bool {
        path == other.path && selection == other.selection
    }
}

struct FolderStamp: Codable, Sendable, Equatable {
    let inode: UInt64
    let seconds: Int
    let nanos: Int
}

public struct Destination: Codable, Equatable, Sendable {
    public let path: String
    let stamp: FolderStamp

    public static func selected(path: String) throws -> Destination {
        try Destination(path: path, stamp: Directory(path).stamp)
    }
}

public struct Rule: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var extensions: [String]
    public var contains: String
    public var destination: String
    public var prefix: String
    public var conditions: Conditions?
    public var renamePattern: String?
    public var externalDestination: Destination?
    public var needsDestination: Bool?
    public var destinationLabel: String { externalDestination?.path ?? destination }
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
        for folder in folders {
            guard !protected(folder.path) else {
                throw RuleError("Choose a folder outside the Folder Rules data directory.")
            }
            for rule in folder.rules where rule.enabled {
                try Engine.validate(rule)
                let target = rule.externalDestination?.path ?? folder.path + "/" + rule.destination
                guard !protected(target) else {
                    throw RuleError("Choose a destination outside the Folder Rules data directory.")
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
