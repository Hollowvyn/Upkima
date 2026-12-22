// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Upkima",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Upkima", targets: ["UpkimaExecutable"]),
        .library(name: "UpkimaApp", targets: ["Upkima"]),
        .executable(name: "UpkimaUpdater", targets: ["UpkimaUpdater"])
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
        .target(name: "Upkima", dependencies: [
            "RuleCore", "RuleApplication", "MacFileSystem", "LocalStore", "SharedUI",
            "FolderFeatures", "HomebrewUpdate", "AppUpdates", "MacAppUpdates", "AppUpdatesFeature"
        ]),
        .executableTarget(name: "UpkimaExecutable", dependencies: ["Upkima"]),
        .executableTarget(name: "UpkimaUpdater", dependencies: ["HomebrewUpdate"]),
        .testTarget(name: "HomebrewUpdateTests", dependencies: ["HomebrewUpdate"]),
        .testTarget(name: "RuleCoreTests", dependencies: ["RuleCore"]),
        .testTarget(name: "MacFileSystemTests", dependencies: ["MacFileSystem", "RuleCore"]),
        .testTarget(name: "RuleApplicationTests", dependencies: ["RuleApplication", "RuleCore", "MacFileSystem", "LocalStore"]),
        .testTarget(name: "AppUpdatesTests", dependencies: ["AppUpdates", "MacAppUpdates", "AppUpdatesFeature"]),
        .testTarget(name: "LocalStoreTests", dependencies: ["LocalStore", "RuleCore", "RuleApplication", "AppUpdates"]),
        .testTarget(name: "UpkimaTests", dependencies: [
            "Upkima", "RuleCore", "AppUpdatesFeature", "RuleApplication",
            "FolderFeatures", "MacFileSystem", "LocalStore"
        ])
    ],
    swiftLanguageModes: [.v6]
)
