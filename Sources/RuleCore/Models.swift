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

public struct Rule: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var extensions: [String]
    public var contains: String
    public var destination: String
    public var prefix: String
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
    public let error: String?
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
