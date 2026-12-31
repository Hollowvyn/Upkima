import RuleCore

struct Options {
    enum Command: String {
        case export, validate, dryRun = "dry-run", apply, rollback
    }
    let command: Command
    var input: String?
    var store: String?
    var root: String?
    var rollback: String?
    var live = false
    var allowAutomation = false

    static let usage = """
    Usage:
      upkima-cli validate POLICY [--root ABSOLUTE]
      upkima-cli dry-run POLICY [--root ABSOLUTE] [--store DIRECTORY | --live]
      upkima-cli export (--store DIRECTORY | --live) [--root ABSOLUTE]
      upkima-cli apply POLICY (--store DIRECTORY | --live) --rollback FILE [--root ABSOLUTE] [--allow-automation]
      upkima-cli rollback FILE (--store DIRECTORY | --live) [--allow-automation]

    --store uses an isolated CLI fixture store. --live selects the installed app's
    configuration; quit Upkima first. Relative policy paths require --root.
    Export writes YAML to stdout. Dry-run lists plans without moving files.
    Apply changes configuration only and writes a private rollback file first.
    """

    init(_ arguments: [String]) throws {
        guard let first = arguments.first, let command = Command(rawValue: first) else {
            throw PolicyError("Unknown command. Run upkima-cli --help.")
        }
        self.command = command
        var iterator = arguments.dropFirst().makeIterator()
        var seen = Set<String>()
        while let arg = iterator.next() {
            if !arg.hasPrefix("--") {
                guard input == nil else { throw PolicyError("Unexpected argument '\(arg)'.") }
                input = arg
                continue
            }
            guard seen.insert(arg).inserted else { throw PolicyError("Duplicate option '\(arg)'.") }
            switch arg {
            case "--live": live = true
            case "--allow-automation": allowAutomation = true
            case "--store", "--root", "--rollback":
                guard let value = iterator.next(), !value.hasPrefix("--") else { throw PolicyError("\(arg) requires a value.") }
                switch arg {
                case "--store": store = value
                case "--root": root = value
                default: rollback = value
                }
            default: throw PolicyError("Unknown option '\(arg)'.")
            }
        }
        guard (command == .export) == (input == nil) else { throw PolicyError("Run upkima-cli --help for the required arguments.") }
        guard (command == .apply) == (rollback != nil) else { throw PolicyError("Apply requires --rollback FILE; other commands do not use that option.") }
        if allowAutomation && command != .apply && command != .rollback {
            throw PolicyError("--allow-automation is only valid with apply or rollback.")
        }
        if root != nil && command == .rollback { throw PolicyError("A rollback restores its original paths; do not pass --root.") }
        if command == .validate && (store != nil || live) { throw PolicyError("Validate requires only the policy and optional --root.") }
        if let root, !Engine.validDirectoryPath(root) { throw PolicyError("--root must be a valid absolute directory path.") }
    }
}
