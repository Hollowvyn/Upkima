// Keep storage paths and IDs from both installed builds.
enum AppBuild {
    #if DEBUG
    static let isDebug = true
    static let name = "Upkima Debug"
    static let storageDirectoryName = "Folder Rules Debug"
    static let bundleIdentifier = "local.FolderRules.debug.app"
    static let shortcut = "⌃⌥⌘D"
    #else
    static let isDebug = false
    static let name = "Upkima"
    static let storageDirectoryName = "Folder Rules"
    static let bundleIdentifier = "local.FolderRules.app"
    static let shortcut = "⌃⌥⌘R"
    #endif
}
