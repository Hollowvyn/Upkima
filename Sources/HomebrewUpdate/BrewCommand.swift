import Darwin
import Foundation

enum BrewCommand: Sendable, Equatable {
    case refresh
    case info
    case upgrade
    case caskInfo(String)
    case caskCheck(String)
    case caskUpgrade(String, directory: String)
    case caskUninstall(String)

    enum Failure: Error, Equatable {
        case launch, timedOut, unsuccessful, invalidOutput
    }

    private var arguments: [String] {
        switch self {
        case .refresh: ["update"]
        case .info: ["info", "--json=v2", "--cask", HomebrewInstall.cask]
        case .upgrade: ["upgrade", "--cask", HomebrewInstall.cask]
        case let .caskInfo(token): ["info", "--json=v2", "--cask", "homebrew/cask/\(token)"]
        case let .caskCheck(token):
            ["outdated", "--cask", "--json=v2", "--greedy-auto-updates", "homebrew/cask/\(token)"]
        case let .caskUpgrade(token, directory):
            ["upgrade", "--cask", "--no-quit", "--require-sha", "--appdir=\(directory)", "homebrew/cask/\(token)"]
        case let .caskUninstall(token):
            ["uninstall", "--cask", "homebrew/cask/\(token)"]
        }
    }

    private var readsOutput: Bool {
        switch self {
        case .info, .caskInfo, .caskCheck: true
        default: false
        }
    }

    func run(brew: URL) async throws -> Data {
        try await run(brew: brew, timeout: self == .refresh ? .seconds(300) : .seconds(60))
    }

    func run(brew: URL, timeout: Duration) async throws -> Data {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = brew
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        switch self {
        case .caskInfo, .caskCheck, .caskUpgrade, .caskUninstall:
            // Keep package restrictions but never inherit unsafe flags, source
            // overrides or an instruction to refresh while changing the app.
            environment = environment.filter {
                !$0.key.hasPrefix("HOMEBREW_") || $0.key.hasPrefix("HOMEBREW_FORBID")
            }
            if case .caskUninstall = self {
                // Keep Homebrew's normal dependent check for removals.
                environment.removeValue(forKey: "HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK")
            } else {
                environment["HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK"] = "1"
            }
            if case .caskCheck = self {
                environment["HOMEBREW_FORCE_API_AUTO_UPDATE"] = "1"
                environment["HOMEBREW_API_AUTO_UPDATE_SECS"] = "0"
            }
        default: break
        }
        process.environment = environment.merging([
            "PATH": brew.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin",
            "HOMEBREW_NO_ASK": "1",
            "HOMEBREW_NO_SUDO": "1",
            "HOMEBREW_NO_AUTO_UPDATE": "1",
            "HOMEBREW_NO_UPGRADE_QUIT_CASKS": "1",
            "HOMEBREW_NO_INSTALL_CLEANUP": "1",
            "HOMEBREW_NO_AUTOREMOVE": "1",
            "HOMEBREW_NO_ANALYTICS": "1",
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_ASKPASS": "/usr/bin/false",
            "SUDO_ASKPASS": "/usr/bin/false"
        ]) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        // An anonymous file can't fill a pipe while we wait for the child to exit.
        let file = readsOutput ? tmpfile() : nil
        defer { if let file { fclose(file) } }
        if readsOutput && file == nil { throw Failure.invalidOutput }
        let output = file.map { FileHandle(fileDescriptor: fileno($0), closeOnDealloc: false) }
        process.standardOutput = output ?? FileHandle.nullDevice

        let (exits, completion) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { child in
            completion.yield(child.terminationStatus)
            completion.finish()
        }
        do { try process.run() } catch { throw Failure.launch }

        let status: Int32?
        if !readsOutput && self != .refresh {
            // Once Homebrew can replace or remove the bundle, wait even if the caller cancels.
            status = await Task { await exits.first { _ in true } }.value
        } else {
            let timer = Task {
                try await Task.sleep(for: timeout)
                completion.finish()
            }
            defer { timer.cancel() }
            status = await exits.first { _ in true }
            if status == nil {
                if process.isRunning { process.terminate() }
                try Task.checkCancellation()
                throw Failure.timedOut
            }
        }
        // Named 'outdated' exits 1 when it finds an update. The caller must
        // still verify the exact candidate in the JSON before proceeding.
        if status != 0 {
            guard case .caskCheck = self, status == 1 else { throw Failure.unsuccessful }
        }
        guard let output else { return Data() }
        try output.seek(toOffset: 0)
        let limit = 1_048_576
        guard let data = try output.read(upToCount: limit + 1), data.count <= limit else {
            throw Failure.invalidOutput
        }
        return data
    }
}
