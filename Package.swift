// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Upkima",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Upkima", targets: ["UpkimaExecutable"]),
        .library(name: "UpkimaApp", targets: ["Upkima"]),
        .executable(name: "UpkimaUpdater", targets: ["UpkimaUpdater"]),
        .executable(name: "upkima-cli", targets: ["UpkimaCLI"])
    ],
    targets: [
        .target(name: "FileSafety"),
        .target(name: "RuleCore", dependencies: ["FileSafety"]),
        .target(name: "RuleApplication", dependencies: ["RuleCore"]),
        .target(name: "MacFileSystem", dependencies: ["RuleCore", "RuleApplication", "FileSafety"]),
        .target(name: "LocalStore", dependencies: ["RuleCore", "RuleApplication", "AppUpdates"]),
        .target(name: "SharedUI"),
        .target(name: "FolderFeatures", dependencies: ["SharedUI", "RuleCore"]),
        .target(name: "HomebrewUpdate"),
        .target(name: "AppUpdates"),
        .target(name: "InstalledApps", dependencies: ["HomebrewUpdate", "FileSafety"]),
        .target(name: "MacAppUpdates", dependencies: ["AppUpdates", "HomebrewUpdate", "InstalledApps"]),
        .target(name: "AppUpdatesFeature", dependencies: ["AppUpdates", "SharedUI"]),
        .target(name: "AppCleanerFeature", dependencies: ["InstalledApps", "SharedUI"]),
        .target(name: "Upkima", dependencies: [
            "RuleCore", "RuleApplication", "MacFileSystem", "LocalStore", "SharedUI",
            "FolderFeatures", "HomebrewUpdate", "AppUpdates", "InstalledApps", "MacAppUpdates", "AppUpdatesFeature", "FileSafety", "AppCleanerFeature"
        ]),
        .executableTarget(name: "UpkimaExecutable", dependencies: ["Upkima"]),
        .executableTarget(name: "UpkimaUpdater", dependencies: ["HomebrewUpdate"]),
        .executableTarget(name: "UpkimaCLI", dependencies: ["RuleCore", "RuleApplication", "MacFileSystem", "LocalStore"]),
        .testTarget(name: "PolicyTests", dependencies: ["RuleCore", "MacFileSystem"]),
        .testTarget(name: "HomebrewUpdateTests", dependencies: ["HomebrewUpdate"]),
        .testTarget(name: "RuleCoreTests", dependencies: ["RuleCore"]),
        .testTarget(name: "MacFileSystemTests", dependencies: ["MacFileSystem", "RuleCore"]),
        .testTarget(name: "RuleApplicationTests", dependencies: ["RuleApplication", "RuleCore", "MacFileSystem", "LocalStore"]),
        .testTarget(name: "InstalledAppsTests", dependencies: ["InstalledApps"]),
        .testTarget(name: "AppCleanerFeatureTests", dependencies: ["AppCleanerFeature", "InstalledApps"]),
        .testTarget(name: "AppUpdatesTests", dependencies: ["AppUpdates", "MacAppUpdates", "AppUpdatesFeature", "InstalledApps"]),
        .testTarget(name: "LocalStoreTests", dependencies: ["LocalStore", "RuleCore", "RuleApplication", "AppUpdates"]),
        .testTarget(name: "UpkimaTests", dependencies: [
            "Upkima", "RuleCore", "AppUpdatesFeature", "RuleApplication",
            "FolderFeatures", "MacFileSystem", "LocalStore"
        ])
    ],
    swiftLanguageModes: [.v6]
)
