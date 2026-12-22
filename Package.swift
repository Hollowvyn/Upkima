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
        .target(name: "RuleStorage", dependencies: ["RuleCore"]),
        .target(name: "HomebrewUpdate"),
        .target(name: "AppUpdates", dependencies: ["HomebrewUpdate"]),
        .executableTarget(name: "FolderRules", dependencies: ["RuleCore", "RuleStorage", "HomebrewUpdate", "AppUpdates"]),
        .executableTarget(name: "FolderRulesUpdater", dependencies: ["HomebrewUpdate"]),
        .testTarget(name: "HomebrewUpdateTests", dependencies: ["HomebrewUpdate"]),
        .testTarget(name: "RuleCoreTests", dependencies: ["RuleCore", "RuleStorage"]),
        .testTarget(name: "AppUpdatesTests", dependencies: ["AppUpdates", "HomebrewUpdate"]),
        .testTarget(name: "FolderRulesTests", dependencies: ["FolderRules", "RuleCore", "AppUpdates"])
    ],
    swiftLanguageModes: [.v6]
)
