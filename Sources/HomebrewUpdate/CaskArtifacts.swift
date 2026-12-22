import Foundation

extension CaskTarget {
    /// Treat unknown installation and removal steps as manual work. The public
    /// catalog uses default paths, while preflight checks the actual app target.
    package static func supports(artifacts: [[String: Any]], app: URL) -> Bool {
        let name = app.lastPathComponent
        var foundApp = false
        for artifact in artifacts {
            if let names = artifact["app"] as? [String] {
                guard !foundApp, names == [name], Set(artifact.keys).isSubset(of: ["app", "target"])
                else { return false }
                if let target = artifact["target"] {
                    guard let path = target as? String, path == app.path || path == "/Applications/\(name)"
                    else { return false }
                }
                foundApp = true
            } else if let arguments = artifact["binary"] as? [Any] {
                guard Set(artifact.keys).isSubset(of: ["binary", "target"]),
                      isBundledCommand(arguments, target: artifact["target"], app: app) else { return false }
            } else if let actions = artifact["uninstall"] as? [[String: Any]] {
                // --no-quit suppresses quit directives. Reject service changes,
                // signals, deletions, and installers even on the old receipt.
                guard artifact.count == 1, actions.allSatisfy({ $0.count == 1 && $0["quit"] != nil })
                else { return false }
            } else if artifact.count != 1 || artifact["zap"] == nil {
                return false
            }
        }
        return foundApp
    }

    private static func isBundledCommand(_ arguments: [Any], target: Any?, app: URL) -> Bool {
        guard (1...2).contains(arguments.count), let source = arguments.first as? String,
              source.hasPrefix(app.path + "/Contents/")
                || source.hasPrefix("$APPDIR/\(app.lastPathComponent)/Contents/"),
              !source.split(separator: "/").contains("..")
        else { return false }
        let name: String
        if arguments.count == 2 {
            guard let options = arguments[1] as? [String: String], options.count == 1,
                  let command = options["target"] else { return false }
            name = command
        } else {
            name = URL(fileURLWithPath: source).lastPathComponent
        }
        guard name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9+._-]*/) != nil else { return false }
        guard let target else { return true }
        guard let path = target as? String else { return false }
        return ["$HOMEBREW_PREFIX", "/opt/homebrew", "/usr/local"].contains { path == "\($0)/bin/\(name)" }
    }
}
