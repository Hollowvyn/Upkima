// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FolderRules",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FolderRules", targets: ["FolderRules"]),
        .executable(name: "FolderRulesUpdater", targets: ["FolderRulesUpdater"])
    ],
    targets: [
        .target(name: "RuleCore"),
        .target(name: "RuleApplication", dependencies: ["RuleCore"]),
        .target(name: "MacFileSystem", dependencies: ["RuleCore", "RuleApplication"]),
        .target(name: "LocalStore", dependencies: ["RuleCore", "RuleApplication", "AppUpdates"]),
        .target(name: "SharedUI"),
        .target(name: "FolderFeatures", dependencies: ["SharedUI", "RuleCore"]),
        .target(name: "HomebrewUpdate"),
        .target(name: "AppUpdates"),
        .target(name: "MacAppUpdates", dependencies: ["AppUpdates", "HomebrewUpdate"]),
        .target(name: "AppUpdatesFeature", dependencies: ["AppUpdates", "SharedUI"]),
        .executableTarget(name: "FolderRules", dependencies: [
            "RuleCore", "RuleApplication", "MacFileSystem", "LocalStore", "SharedUI",
            "FolderFeatures", "HomebrewUpdate", "AppUpdates", "MacAppUpdates", "AppUpdatesFeature"
        ]),
        .executableTarget(name: "FolderRulesUpdater", dependencies: ["HomebrewUpdate"]),
        .testTarget(name: "HomebrewUpdateTests", dependencies: ["HomebrewUpdate"]),
        .testTarget(name: "RuleCoreTests", dependencies: ["RuleCore"]),
        .testTarget(name: "MacFileSystemTests", dependencies: ["MacFileSystem", "RuleCore"]),
        .testTarget(name: "RuleApplicationTests", dependencies: ["RuleApplication", "RuleCore", "MacFileSystem", "LocalStore"]),
        .testTarget(name: "AppUpdatesTests", dependencies: ["AppUpdates", "HomebrewUpdate", "MacAppUpdates", "AppUpdatesFeature"]),
        .testTarget(name: "LocalStoreTests", dependencies: ["LocalStore", "RuleCore", "RuleApplication", "AppUpdates"]),
        .testTarget(name: "FolderRulesTests", dependencies: [
            "FolderRules", "RuleCore", "AppUpdatesFeature", "RuleApplication",
            "FolderFeatures", "MacFileSystem", "LocalStore"
        ])
    ],
    swiftLanguageModes: [.v6]
)
