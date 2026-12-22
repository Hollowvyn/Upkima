package enum SystemFileFilter {
    private static let reserved: Set<String> = [
        "thumbs.db", "desktop.ini", "temporary items", "network trash folder", "icon\r"
    ]
    package static let transferMarkers = [".part", ".aria2", ".crdownload", ".download", ".opdownload"]

    static func isExcluded(_ filename: String) -> Bool {
        if filename.hasPrefix(".") || filename.hasPrefix("~$") { return true }
        let key = filename.lowercased()
        return reserved.contains(key) || transferMarkers.contains(where: key.hasSuffix)
    }
}
