import Darwin
import Foundation
import LocalStore
import MacFileSystem
import RuleApplication
import RuleCore

@main struct CLI {
    static func main() {
        do { try run(Array(CommandLine.arguments.dropFirst())) }
        catch {
            FileHandle.standardError.write(Data("upkima-cli: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func run(_ arguments: [String]) throws {
        if arguments.isEmpty || arguments == ["--help"] || arguments == ["help"] {
            print(Options.usage)
            return
        }
        let options = try Options(arguments)
        let location: PolicyStore? = options.store != nil || options.live
            ? try PolicyStore(directory: options.store, live: options.live) : nil
        let protected = location?.directory.path ?? PolicyStore.liveDirectory.path
        switch options.command {
        case .validate:
            let policy = try document(options)
            let proposed = try policy.resolved(root: options.root, protectedPath: protected)
            print("Valid policy v1. \(proposed.folders.count) source folders, \(proposed.folders.reduce(0) { $0 + $1.rules.count }) rules.")
        case .dryRun:
            try dryRun(options, location: location, protectedPath: protected)
        case .export:
            let store = try requiredStore(location).open(create: false)
            let configuration = try FolderRepository(store).load()
            let yaml = try PolicyDocument(configuration).encode(relativeTo: options.root)
            FileHandle.standardOutput.write(yaml)
        case .apply:
            try apply(options, location: requiredStore(location), protectedPath: protected)
        case .rollback:
            try restore(options, location: requiredStore(location), protectedPath: protected)
        }
    }

    private static func dryRun(_ options: Options, location: PolicyStore?, protectedPath: String) throws {
        let policy = try document(options)
        let store = try location?.open(create: false)
        let repository = store.map(FolderRepository.init)
        let previous = try repository?.load() ?? Configuration()
        let next = try PolicyInstall.proposal(policy, root: options.root, previous: previous, protectedPath: protectedPath)
        let paths = Set(try policy.resolved(root: options.root, protectedPath: protectedPath).folders.map(\.path))
        for folder in next.folders where paths.contains(folder.path) {
            print("\n\(folder.path) (\(folder.watching ? "watching requested" : "watching paused"))")
            let now = Date()
            let protections = next.effectiveProtectedDirectoryPaths
            var report = try Engine.review(folder, now: now, userProtectedDirectories: protections)
            if folder.archiveRetentionDays != nil {
                if let repository {
                    let coordinator = FileCoordinator(repository: repository, files: LiveFileOperations(userProtectedDirectories: { protections }))
                    report = try report.mergingArchive(coordinator.archivePreview(in: folder, now: now))
                } else {
                    print("  Archive review requires the existing store to read recorded transfers.")
                }
            }
            printReport(report)
        }
        print("\nDry run completed. No configuration applied or files moved.")
    }

    private static func apply(_ options: Options, location: PolicyStore, protectedPath: String) throws {
        let policy = try document(options)
        let resolved = try policy.resolved(root: options.root, protectedPath: protectedPath)
        try requireAutomation(when: resolved.folders.contains(where: \.watching), options: options)
        try safeControlFile(location.directory.path, configurations: [resolved])
        let store = try location.open(create: true)
        let repository = FolderRepository(store)
        let state = try store.read()
        guard state.intent == nil else { throw PolicyError("A move needs recovery. Open Upkima and reconcile it before editing configuration.") }
        let next = try PolicyInstall.proposal(policy, root: options.root, previous: state.configuration, protectedPath: protectedPath)
        guard next != state.configuration else { print("Policy already applied. No configuration changes."); return }
        guard let rollbackPath = options.rollback else { throw PolicyError("Apply requires --rollback FILE.") }
        let rollback = try absolute(rollbackPath)
        try safeControlFile(rollback, configurations: [state.configuration, next])
        let save = Rollback(store: location.directory.path, live: location.live, before: state.configuration, after: next)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let bytes = try encoder.encode(save)
        guard bytes.count <= Backup.maximumBytes * 2 else { throw PolicyError("Rollback would exceed 16 MB; no configuration was changed.") }
        try PrivateFile.create(URL(filePath: rollback), bytes: bytes)
        try repository.commit(next, replacing: state.configuration)
        print("Applied \(resolved.folders.count) source folders. Rollback saved to \(rollback). No files moved.")
    }

    private static func restore(_ options: Options, location: PolicyStore, protectedPath: String) throws {
        guard let input = options.input else { throw PolicyError("Choose the rollback file.") }
        let bytes = try PrivateFile.read(absolute(input), limit: Backup.maximumBytes * 2)
        let rollback = try JSONDecoder().decode(Rollback.self, from: bytes)
        guard rollback.version == 1, rollback.live == location.live,
              PolicyDocument.normalized(rollback.store) == PolicyDocument.normalized(location.directory.path) else {
            throw PolicyError("This rollback belongs to another configuration store or version.")
        }
        let store = try location.open(create: false)
        let state = try store.read()
        guard state.intent == nil else { throw PolicyError("A file move needs recovery before restoring configuration.") }
        if state.configuration == rollback.before { print("Configuration already restored."); return }
        guard state.configuration == rollback.after else {
            throw PolicyError("Settings changed since this apply. Rollback would overwrite later work; review and reapply the intended YAML.")
        }
        let reactivates = rollback.before.folders.contains { folder in
            folder.watching && !rollback.after.folders.contains(folder)
        }
        try requireAutomation(when: reactivates, options: options)
        try PolicyDocument.validate(rollback.before, protectedPath: protectedPath)
        try rollback.before.validateProtectedLocations(replacing: rollback.after)
        try PolicyInstall.verifySelections(rollback.before)
        try FolderRepository(store).commit(rollback.before, replacing: rollback.after)
        print("Restored the previous configuration. No files moved.")
    }

    private static func requiredStore(_ location: PolicyStore?) throws -> PolicyStore {
        guard let location else { throw PolicyError("Supply an absolute --store directory or explicitly choose --live.") }
        return location
    }

    private static func document(_ options: Options) throws -> PolicyDocument {
        guard let input = options.input else { throw PolicyError("Choose a policy file.") }
        return try PolicyDocument.decode(PrivateFile.read(absolute(input)))
    }

    private static func absolute(_ path: String) throws -> String {
        let absolute = URL(fileURLWithPath: path).standardizedFileURL.path
        guard Engine.validDirectoryPath(absolute) else { throw PolicyError("Use a valid file path: \(path).") }
        return PolicyDocument.normalized(absolute)
    }

    private static func requireAutomation(when requested: Bool, options: Options) throws {
        guard !requested || options.allowAutomation else {
            throw PolicyError("The configuration requests automatic moves. Review its dry run, then use --allow-automation to authorize them explicitly.")
        }
    }

    private static func safeControlFile(_ filename: String, configurations: [Configuration]) throws {
        let path = PolicyDocument.normalized(filename).lowercased()
        for folder in configurations.flatMap(\.folders) {
            let roots = [folder.path] + folder.rules.compactMap { $0.externalDestination?.path }
            for root in roots {
                let candidate = PolicyDocument.normalized(root).lowercased()
                guard path != candidate && !path.hasPrefix(candidate + "/") else {
                    throw PolicyError("Keep configuration stores and rollback files outside managed source or destination folders.")
                }
            }
        }
    }

    private static func printReport(_ report: PreviewReport) {
        for plan in report.plans {
            if let reason = plan.blockedReason {
                print("  BLOCKED \(plan.source.path) → \(plan.displayDestination) [\(plan.ruleName)]: \(reason)")
            } else {
                for step in plan.actionPreview { print("    \(step)") }
                print("  MATCH   \(plan.source.path) → \(plan.displayDestination) [\(plan.ruleName)]")
            }
        }
        for file in report.unmatched { print("  LEAVE   \(file.name): \(file.reason)") }
        print("  \(report.plans.filter { $0.blockedReason == nil }.count) ready, \(report.plans.filter { $0.blockedReason != nil }.count) blocked, \(report.unmatched.count) left in place.")
    }
}

private struct Rollback: Codable {
    var version = 1
    let store: String
    let live: Bool
    let before: Configuration
    let after: Configuration
}
