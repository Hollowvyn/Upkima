import Foundation
import InstalledApps
import Testing

@Suite struct ApplicationOpenFileInspectorTests {
    @Test func openDatabaseMovedToIsolatedTrashIsVisibleInTargetedInspection() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let support = root.appendingPathComponent("Support")
        let trash = root.appendingPathComponent("Trash")
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let database = support.appendingPathComponent("Active database.sqlite")
        try Data([2, 7]).write(to: database)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "exec 3< \"$1\"; printf ready; read line", "fixture", database.path]
        let input = Pipe()
        let ready = Pipe()
        process.standardInput = input
        process.standardOutput = ready
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        #expect(try ready.fileHandleForReading.read(upToCount: 5) == Data("ready".utf8))
        let moved = trash.appendingPathComponent("Support")
        try fm.moveItem(at: support, to: moved)
        let trashedDatabase = moved.appendingPathComponent(database.lastPathComponent)
        let evidence = try await ApplicationOpenFileInspector.inspect(processIDs: [process.processIdentifier], authorizedRoots: [trash])
        let databaseIdentity = try #require(ApplicationFileIdentity.read(at: trashedDatabase))
        #expect(evidence.paths.contains { ApplicationFileIdentity.read(at: $0) == databaseIdentity })
        let canonicalTrash = trash.resolvingSymlinksInPath().path + "/"
        #expect(evidence.paths.allSatisfy { $0.resolvingSymlinksInPath().path.hasPrefix(canonicalTrash) })
        #expect(try Data(contentsOf: trashedDatabase) == Data([2, 7]))
    }

    @Test func noAuthorizedRootsOrProcessesDoesNotGrantNegativeEvidence() async throws {
        let empty = try await ApplicationOpenFileInspector.inspect(processIDs: [], authorizedRoots: [])
        #expect(empty.status == .unavailable)
        #expect(empty.paths.isEmpty)
    }
}
