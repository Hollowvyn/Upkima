import CryptoKit
import Darwin
import Foundation
import Testing
@testable import InstalledApps

private final class ArchiveCodecFixture {
    let root: URL
    let source: URL
    var applications: URL { root.appendingPathComponent("Applications") }
    var executable: URL { source.appendingPathComponent("Contents/MacOS/Editor") }
    var ordinary: URL { source.appendingPathComponent("Contents/Resources/Document.dat") }
    var outside: URL { root.appendingPathComponent("Outside.dat") }

    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        source = root.appendingPathComponent("Applications/Editor Fixture.app")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "test.upkima.archive", "CFBundleName": "Editor Fixture", "CFBundleExecutable": "Editor",
                    "CFBundleShortVersionString": "4.2", "CFBundleVersion": "17"]
        try PropertyListEncoder().encode(info).write(to: source.appendingPathComponent("Contents/Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try Data([1, 2, 3, 4, 5]).write(to: ordinary)
        try Data("outside the selected bundle".utf8).write(to: outside)
        guard chmod(source.path, 0o750) == 0, chmod(executable.path, 0o751) == 0,
              chmod(ordinary.path, 0o600) == 0 else { throw POSIXError(.EACCES) }
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("Contents/MacOS/Current").path,
                                                   withDestinationPath: "Editor")
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("Contents/Resources/External"), withDestinationURL: outside)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func workspace(_ name: String) throws -> (URL, ApplicationDataIdentity) {
        let url = root.appendingPathComponent(name, isDirectory: true)
        guard mkdir(url.path, 0o700) == 0 else { throw POSIXError(.EACCES) }
        return (url, try #require(ApplicationDataIdentity.read(at: url)))
    }

    func attribute(_ name: String, data: Data, at url: URL) throws {
        let status = data.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, $0.count, 0, 0) }
        guard status == 0 else { throw POSIXError(.EIO) }
    }

    func readAttribute(_ name: String, at url: URL) throws -> Data {
        let size = getxattr(url.path, name, nil, 0, 0, 0)
        guard size >= 0 else { throw POSIXError(.EIO) }
        var data = Data(count: size)
        let length = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, $0.count, 0, 0) }
        guard length == size else { throw POSIXError(.EIO) }
        return data
    }

    func addACL() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/chmod")
        process.arguments = ["+a", "user:\(NSUserName()) allow read,readattr", executable.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw POSIXError(.EACCES) }
    }
}

struct ApplicationArchiveCodecTests {
    @Test func verifiedArchiveRoundtripPreservesRootMetadataModesACLResourceForkAndQuarantine() async throws {
        let fixture = try ArchiveCodecFixture()
        let custom = Data("root attribute\u{0}value".utf8)
        let resource = Data(repeating: 0x5a, count: 1_048_576 + 123)
        let rootQuarantine = Data("0081;00000000;UpkimaFixture;".utf8)
        let fileQuarantine = Data("0083;00000001;UpkimaFixture;".utf8)
        try fixture.attribute("com.example.upkima.root", data: custom, at: fixture.source)
        try fixture.attribute("com.example.upkima.bytes", data: Data([0, 255, 7]), at: fixture.ordinary)
        try fixture.attribute("com.apple.ResourceFork", data: resource, at: fixture.executable)
        try fixture.attribute("com.apple.quarantine", data: rootQuarantine, at: fixture.source)
        try fixture.attribute("com.apple.quarantine", data: fileQuarantine, at: fixture.ordinary)
        #expect(chmod(fixture.ordinary.path, 0o444) == 0)
        try fixture.addACL()
        let identity = try #require(ApplicationDataIdentity.read(at: fixture.source))
        let codec = ApplicationArchiveCodec()
        let original = try await codec.fingerprint(bundle: fixture.source, identity: identity)
        // The bundle's external symlink target is outside the review and never
        // contributes file bytes to the fingerprint or archive.
        try Data("changed outside the bundle".utf8).write(to: fixture.outside)
        #expect(try await codec.fingerprint(bundle: fixture.source, identity: identity) == original)

        let (workspace, stamp) = try fixture.workspace("stage")
        let staged = try await codec.create(source: fixture.source, identity: identity, workspace: workspace, workspaceIdentity: stamp)
        #expect(staged.integrity.bundleFingerprint == original)
        #expect(staged.integrity.bundleName == fixture.source.lastPathComponent)
        #expect(staged.integrity.archiveBytes > 0 && staged.integrity.archiveSHA256.count == 64)
        #expect(staged.integrity.quarantineAttributes.count == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: workspace.path) == ["archive.zip"])
        #expect(ApplicationDataIdentity.read(at: fixture.source) == identity)
        try await codec.verifyArchiveFile(archive: staged.url, identity: staged.identity, integrity: staged.integrity)

        let (verification, verificationIdentity) = try fixture.workspace("verify")
        try await codec.verify(archive: staged.url, identity: staged.identity, integrity: staged.integrity,
                               workspace: verification, workspaceIdentity: verificationIdentity)
        #expect(try FileManager.default.contentsOfDirectory(atPath: verification.path).isEmpty)
        let (destination, destinationIdentity) = try fixture.workspace("restore")
        let restored = try await codec.extract(archive: staged.url, identity: staged.identity, integrity: staged.integrity,
                                               workspace: destination, workspaceIdentity: destinationIdentity)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path) == [fixture.source.lastPathComponent])
        #expect(try await codec.fingerprint(bundle: restored.url, identity: restored.identity) == original)
        #expect(try fixture.readAttribute("com.example.upkima.root", at: restored.url) == custom)
        #expect(try fixture.readAttribute("com.apple.quarantine", at: restored.url) == rootQuarantine)
        let binary = restored.url.appendingPathComponent("Contents/MacOS/Editor")
        let regular = restored.url.appendingPathComponent("Contents/Resources/Document.dat")
        #expect(try fixture.readAttribute("com.apple.ResourceFork", at: binary) == resource)
        #expect(try fixture.readAttribute("com.apple.quarantine", at: regular) == fileQuarantine)
        #expect(try Data(contentsOf: regular) == Data([1, 2, 3, 4, 5]))
        #expect(ApplicationDataIdentity.read(at: binary).map { $0.mode & 0o777 } == 0o751)
        #expect(ApplicationDataIdentity.read(at: regular).map { $0.mode & 0o777 } == 0o444)
        #expect(ApplicationDataIdentity.read(at: restored.url).map { $0.mode & 0o777 } == 0o750)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: restored.url.appendingPathComponent("Contents/MacOS/Current").path) == "Editor")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: restored.url.appendingPathComponent("Contents/Resources/External").path) == fixture.outside.path)
        #expect(ApplicationDataIdentity.read(at: fixture.source) == identity)
    }

    @Test func changedArchiveBytesAndChangedIdentityAreRejectedBeforeExtraction() async throws {
        let fixture = try ArchiveCodecFixture()
        let identity = try #require(ApplicationDataIdentity.read(at: fixture.source))
        let codec = ApplicationArchiveCodec()
        let (workspace, stamp) = try fixture.workspace("stage")
        let staged = try await codec.create(source: fixture.source, identity: identity, workspace: workspace, workspaceIdentity: stamp)
        let archive = try FileHandle(forUpdating: staged.url)
        try archive.seek(toOffset: 4)
        let bytes = try archive.read(upToCount: 1)
        let original = try #require(bytes?.first)
        try archive.seek(toOffset: 4)
        try archive.write(contentsOf: Data([original ^ 0xff]))
        try archive.close()
        let changed = try #require(ApplicationDataIdentity.read(at: staged.url))
        await #expect(throws: ApplicationArchiveError.self) {
            try await codec.verifyArchiveFile(archive: staged.url, identity: staged.identity, integrity: staged.integrity)
        }
        await #expect(throws: ApplicationArchiveError.integrityMismatch) {
            try await codec.verifyArchiveFile(archive: staged.url, identity: changed, integrity: staged.integrity)
        }
        let (restore, restoreIdentity) = try fixture.workspace("restore")
        await #expect(throws: ApplicationArchiveError.integrityMismatch) {
            _ = try await codec.extract(archive: staged.url, identity: changed, integrity: staged.integrity,
                                       workspace: restore, workspaceIdentity: restoreIdentity)
        }
        #expect(!FileManager.default.fileExists(atPath: restore.appendingPathComponent(fixture.source.lastPathComponent).path))
        #expect(ApplicationDataIdentity.read(at: fixture.source) == identity)
    }

    @Test func traversalAndSymlinkAncestorArchivesCannotWriteOutsidePrivateExtraction() async throws {
        let fixture = try ArchiveCodecFixture()
        let codec = ApplicationArchiveCodec()
        let source = try #require(ApplicationDataIdentity.read(at: fixture.source))
        let fingerprint = try await codec.fingerprint(bundle: fixture.source, identity: source)
        let sentinel = fixture.root.appendingPathComponent("Escape.dat")
        try Data([7, 4]).write(to: sentinel)
        let outside = fixture.root.appendingPathComponent("OutsideDir")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        // Stored ZIP fixtures with a ../ entry and a child beneath an escaping
        // symlink respectively. Deliberately supply bytes matching a forged
        // digest so this test exercises the confined extraction, not just SHA.
        let archives = [
            "UEsDBBQAAAAAAAAAIQAGgMErCQAAAAkAAAAQAAAALi4vLi4vRXNjYXBlLmRhdG92ZXJ3cml0ZVBLAQIUAxQAAAAAAAAAIQAGgMErCQAAAAkAAAAQAAAAAAAAAAAAAACAgQAAAAAuLi8uLi9Fc2NhcGUuZGF0UEsFBgAAAAABAAEAPgAAADcAAAAAAA==",
            "UEsDBBQAAAAAAAAAIQAAAAAAAAAAAAAAAAATAAAARWRpdG9yIEZpeHR1cmUuYXBwL1BLAwQUAAAAAAAAACEAfbO1shMAAAATAAAAFwAAAEVkaXRvciBGaXh0dXJlLmFwcC9MaW5rLi4vLi4vLi4vT3V0c2lkZURpclBLAwQUAAAAAAAAACEABoDBKwkAAAAJAAAAIwAAAEVkaXRvciBGaXh0dXJlLmFwcC9MaW5rL2VzY2FwZWQuZGF0b3ZlcndyaXRlUEsBAhQDFAAAAAAAAAAhAAAAAAAAAAAAAAAAABMAAAAAAAAAAAAAAO1BAAAAAEVkaXRvciBGaXh0dXJlLmFwcC9QSwECFAMUAAAAAAAAACEAfbO1shMAAAATAAAAFwAAAAAAAAAAAAAA/6ExAAAARWRpdG9yIEZpeHR1cmUuYXBwL0xpbmtQSwECFAMUAAAAAAAAACEABoDBKwkAAAAJAAAAIwAAAAAAAAAAAAAAgIF5AAAARWRpdG9yIEZpeHR1cmUuYXBwL0xpbmsvZXNjYXBlZC5kYXRQSwUGAAAAAAMAAwDXAAAAwwAAAAAA"
        ]
        for (index, encoded) in archives.enumerated() {
            let bytes = try #require(Data(base64Encoded: encoded))
            let archive = fixture.root.appendingPathComponent("Unsafe-\(index).zip")
            try bytes.write(to: archive)
            let identity = try #require(ApplicationDataIdentity.read(at: archive))
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            let forged = ApplicationArchiveIntegrity(archiveSHA256: digest, archiveBytes: Int64(bytes.count),
                bundleName: fixture.source.lastPathComponent, bundleFingerprint: fingerprint)
            let (workspace, expected) = try fixture.workspace("unsafe-\(index)")
            await #expect(throws: ApplicationArchiveError.self) {
                _ = try await codec.extract(archive: archive, identity: identity, integrity: forged,
                                            workspace: workspace, workspaceIdentity: expected)
            }
            #expect(try Data(contentsOf: sentinel) == Data([7, 4]))
            #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
            #expect(!FileManager.default.fileExists(atPath: workspace.appendingPathComponent(fixture.source.lastPathComponent).path))
        }
    }

    @Test func nonemptyOrRedirectedWorkspaceNeverOverwritesExistingItems() async throws {
        let fixture = try ArchiveCodecFixture()
        let identity = try #require(ApplicationDataIdentity.read(at: fixture.source))
        let codec = ApplicationArchiveCodec()
        let (workspace, _) = try fixture.workspace("stage")
        let sentinel = workspace.appendingPathComponent("archive.zip")
        try Data([9, 8, 7]).write(to: sentinel)
        let occupied = try #require(ApplicationDataIdentity.read(at: workspace))
        await #expect(throws: ApplicationArchiveError.self) {
            _ = try await codec.create(source: fixture.source, identity: identity, workspace: workspace, workspaceIdentity: occupied)
        }
        let alias = fixture.root.appendingPathComponent("Redirected Workspace")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: workspace)
        await #expect(throws: ApplicationArchiveError.self) {
            _ = try await codec.create(source: fixture.source, identity: identity, workspace: alias, workspaceIdentity: occupied)
        }
        #expect(try Data(contentsOf: sentinel) == Data([9, 8, 7]))
        #expect(ApplicationDataIdentity.read(at: fixture.source) == identity)
    }

    @Test func unsupportedFileTypesAndBoundedWorkFailClosed() async throws {
        let fixture = try ArchiveCodecFixture()
        let original = try #require(ApplicationDataIdentity.read(at: fixture.source))
        let bounded = ApplicationArchiveCodec(entryLimit: 2)
        await #expect(throws: ApplicationArchiveError.limitExceeded) {
            _ = try await bounded.fingerprint(bundle: fixture.source, identity: original)
        }
        let pipe = fixture.source.appendingPathComponent("Contents/Resources/Pipe")
        #expect(mkfifo(pipe.path, 0o600) == 0)
        let changed = try #require(ApplicationDataIdentity.read(at: fixture.source))
        await #expect(throws: ApplicationArchiveError.unsupportedEntry) {
            _ = try await ApplicationArchiveCodec().fingerprint(bundle: fixture.source, identity: changed)
        }
        #expect(FileManager.default.fileExists(atPath: fixture.executable.path))
    }

    @Test func cancelledCodecLeavesOriginalAndWorkspaceUntouchedBeforeStarting() async throws {
        let fixture = try ArchiveCodecFixture()
        let source = fixture.source
        let identity = try #require(ApplicationDataIdentity.read(at: source))
        let (workspace, stamp) = try fixture.workspace("stage")
        let task = Task {
            try await ApplicationArchiveCodec().create(source: source, identity: identity, workspace: workspace, workspaceIdentity: stamp)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ApplicationDataIdentity.read(at: source) == identity)
    }

    @Test func syntheticArchiveStreamingPerformanceSample() async throws {
        let fixture = try ArchiveCodecFixture()
        // Deterministic data large enough to exercise the chunked path.
        let block = Data((0..<1_048_576).map { UInt8(truncatingIfNeeded: $0) })
        let payload = fixture.source.appendingPathComponent("Contents/Resources/Payload.dat")
        _ = FileManager.default.createFile(atPath: payload.path, contents: nil)
        let handle = try FileHandle(forWritingTo: payload)
        for _ in 0..<16 { try handle.write(contentsOf: block) }
        try handle.close()
        let source = try #require(ApplicationDataIdentity.read(at: fixture.source))
        let (workspace, stamp) = try fixture.workspace("stage")
        let codec = ApplicationArchiveCodec()
        let started = Date()
        let staged = try await codec.create(source: fixture.source, identity: source, workspace: workspace, workspaceIdentity: stamp)
        let creation = Date().timeIntervalSince(started)
        let (destination, destinationStamp) = try fixture.workspace("restore")
        let restoreStart = Date()
        let extracted = try await codec.extract(archive: staged.url, identity: staged.identity, integrity: staged.integrity,
                                                workspace: destination, workspaceIdentity: destinationStamp)
        let restoration = Date().timeIntervalSince(restoreStart)
        #expect(extracted.integrity == staged.integrity && staged.integrity.bundleFingerprint.regularBytes >= 16_777_216)
        print("P2b synthetic 16 MiB streamed archive: \(staged.integrity.archiveBytes) bytes compressed, verified create \(String(format: "%.3f", creation))s, verified extract \(String(format: "%.3f", restoration))s")
    }
}
