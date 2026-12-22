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
        .executableTarget(name: "FolderRules", dependencies: ["RuleCore", "RuleStorage", "HomebrewUpdate"]),
        .executableTarget(name: "FolderRulesUpdater", dependencies: ["HomebrewUpdate"]),
        .testTarget(name: "HomebrewUpdateTests", dependencies: ["HomebrewUpdate"]),
        .testTarget(name: "RuleCoreTests", dependencies: ["RuleCore", "RuleStorage"]),
        .testTarget(name: "FolderRulesTests", dependencies: ["FolderRules", "RuleCore"])
    ],
    swiftLanguageModes: [.v6]
)
