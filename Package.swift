// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FolderRules",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "FolderRules", targets: ["FolderRules"])],
    targets: [
        .target(name: "RuleCore"),
        .executableTarget(name: "FolderRules", dependencies: ["RuleCore"]),
        .testTarget(name: "RuleCoreTests", dependencies: ["RuleCore"]),
        .testTarget(name: "FolderRulesTests", dependencies: ["FolderRules", "RuleCore"])
    ],
    swiftLanguageModes: [.v6]
)
