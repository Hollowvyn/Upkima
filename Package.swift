// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FolderRules",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "FolderRules", targets: ["FolderRules"])],
    targets: [
        .target(name: "RuleCore"),
        .target(name: "RuleStorage", dependencies: ["RuleCore"]),
        .executableTarget(name: "FolderRules", dependencies: ["RuleCore", "RuleStorage"]),
        .testTarget(name: "RuleCoreTests", dependencies: ["RuleCore", "RuleStorage"]),
        .testTarget(name: "FolderRulesTests", dependencies: ["FolderRules", "RuleCore"])
    ],
    swiftLanguageModes: [.v6]
)
