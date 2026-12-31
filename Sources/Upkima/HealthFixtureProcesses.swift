#if DEBUG
import Foundation
import InstalledApps

/// An isolated UI-test application with a real SQLite database and a normal
/// quit path. No production process is launched or represented by this source.
@MainActor
final class HealthFixtureProcesses {
    private var process: Process?
    private var input: Pipe?
    private var fact: RunningApplicationFact?

    func start(app: URL, executable: URL, database: URL, bundleID: String) throws -> RunningApplicationFact {
        guard process == nil else { throw ApplicationHealthRecoveryError.busy }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = [database.path]
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        self.process = process
        input = pipe
        let fact = RunningApplicationFact(processID: process.processIdentifier, bundleID: bundleID,
                                          url: app, executableURL: executable)
        self.fact = fact
        try pipe.fileHandleForWriting.write(contentsOf: Data("""
        PRAGMA journal_mode=WAL;
        CREATE TABLE records (value TEXT);
        INSERT INTO records VALUES ('health fixture');
        BEGIN;
        SELECT value FROM records;

        """.utf8))
        return fact
    }

    func current() -> [RunningApplicationFact] {
        guard process?.isRunning == true, let fact else { return [] }
        return [fact]
    }

    func quit(_ app: InstalledApplication) async -> Bool {
        guard let fact, fact.url.map({ SmartDeleteTrashRoot.sameLocation($0, app.url) }) == true,
              fact.bundleID == app.bundleID, let process, let input else { return false }
        if process.isRunning {
            do {
                try input.fileHandleForWriting.write(contentsOf: Data("ROLLBACK;\n.quit\n".utf8))
                try input.fileHandleForWriting.close()
            } catch { return false }
            let deadline = ContinuousClock.now + .seconds(5)
            while process.isRunning && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        guard !process.isRunning else { return false }
        self.process = nil
        self.input = nil
        self.fact = nil
        return true
    }

    func stop() {
        try? input?.fileHandleForWriting.close()
        if let process, process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
        process = nil
        input = nil
        fact = nil
    }
}
#endif
