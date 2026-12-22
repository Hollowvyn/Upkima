import Darwin
import Foundation

enum BrewCommand: Sendable {
    case refresh, info, upgrade

    enum Failure: Error, Equatable {
        case launch, timedOut, unsuccessful, invalidOutput
    }

    private var arguments: [String] {
        switch self {
        case .refresh: ["update"]
        case .info: ["info", "--json=v2", "--cask", HomebrewInstall.cask]
        case .upgrade: ["upgrade", "--cask", HomebrewInstall.cask]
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
        process.environment = ProcessInfo.processInfo.environment.merging([
            "PATH": brew.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin",
            "HOMEBREW_NO_ASK": "1",
            "HOMEBREW_NO_SUDO": "1",
            "HOMEBREW_NO_AUTO_UPDATE": "1",
            "HOMEBREW_NO_UPGRADE_QUIT_CASKS": "1",
            "HOMEBREW_NO_INSTALL_CLEANUP": "1",
            "HOMEBREW_NO_ANALYTICS": "1",
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_ASKPASS": "/usr/bin/false",
            "SUDO_ASKPASS": "/usr/bin/false"
        ]) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        // An anonymous file can't fill a pipe while we wait for the child to exit.
        let file = self == .info ? tmpfile() : nil
        defer { if let file { fclose(file) } }
        if self == .info && file == nil { throw Failure.invalidOutput }
        let output = file.map { FileHandle(fileDescriptor: fileno($0), closeOnDealloc: false) }
        process.standardOutput = output ?? FileHandle.nullDevice

        let (exits, completion) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { child in
            completion.yield(child.terminationStatus)
            completion.finish()
        }
        do { try process.run() } catch { throw Failure.launch }

        let status: Int32?
        if self == .upgrade {
            // Once Homebrew can replace the bundle, wait for it even if the caller cancels.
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
        guard status == 0 else { throw Failure.unsuccessful }
        guard let output else { return Data() }
        try output.seek(toOffset: 0)
        let limit = 1_048_576
        guard let data = try output.read(upToCount: limit + 1), data.count <= limit else {
            throw Failure.invalidOutput
        }
        return data
    }
}
