import RuleCore

extension WatchedFolder {
    public static func selected(path: String) throws -> WatchedFolder {
        var folder = WatchedFolder(path: path)
        folder.selection = try Directory(path).stamp
        return folder
    }
}

extension Destination {
    public static func selected(path: String) throws -> Destination {
        try Destination(path: path, stamp: Directory(path).stamp)
    }
}
