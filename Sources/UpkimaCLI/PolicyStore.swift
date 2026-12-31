import CryptoKit
import Darwin
import Foundation
import LocalStore
import RuleApplication
import RuleCore

struct PolicyStore {
    static var liveDirectory: URL { URL.applicationSupportDirectory.appending(component: "Folder Rules", directoryHint: .isDirectory) }
    static let fixtureFilename = "PolicyFixture.sqlite"
    let directory: URL
    let live: Bool

    init(directory: String?, live: Bool) throws {
        self.live = live
        if live {
            guard directory == nil else { throw PolicyError("Choose either --live or --store.") }
            self.directory = Self.liveDirectory
        } else {
            guard let directory, Engine.validDirectoryPath(directory), directory != "/" else {
                throw PolicyError("Supply an absolute --store directory or explicitly choose --live.")
            }
            self.directory = URL(filePath: PolicyDocument.normalized(directory), directoryHint: .isDirectory)
            guard PolicyDocument.normalized(directory).lowercased() != PolicyDocument.normalized(Self.liveDirectory.path).lowercased() else {
                throw PolicyError("Use --live for the app's production store.")
            }
        }
    }

    func open(create: Bool) throws -> Store {
        let marker = directory.appending(component: live ? "FolderRules.sqlite" : Self.fixtureFilename)
        let exists = FileManager.default.fileExists(atPath: marker.path)
        if live {
            guard exists else { throw PolicyError("The live Upkima database does not exist. Open the app to set it up first.") }
            return try Store(directory: directory)
        }
        guard create || exists else { throw PolicyError("No fixture configuration exists at \(directory.path). Apply a policy first.") }
        if create {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        let keyURL = directory.appending(component: "PolicyFixture.key")
        let key = try Self.fixtureKey(at: keyURL, create: create && !exists)
        return try Store(directory: directory, filename: Self.fixtureFilename, resolveKey: { _ in key })
    }

    private static func fixtureKey(at url: URL, create: Bool) throws -> SymmetricKey {
        if create && !FileManager.default.fileExists(atPath: url.path) {
            let key = SymmetricKey(size: .bits256)
            try PrivateFile.create(url, bytes: key.withUnsafeBytes { Data($0) })
        }
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw PolicyError("The fixture store key is missing or inaccessible.") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_mode & 0o077 == 0, metadata.st_size == 32,
              let bytes = try handle.read(upToCount: 33), bytes.count == 32 else {
            throw PolicyError("The fixture key is invalid. Preserve the original private key and store.")
        }
        return SymmetricKey(data: bytes)
    }
}

/// Configuration rollbacks are local, private files. Never overwrite an
/// existing path or follow symlinks, even if a parent directory is a link.
enum PrivateFile {
    static func create(_ url: URL, bytes: Data) throws {
        let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw PolicyError("Could not create private file \(url.path): \(String(cString: strerror(errno))).") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: bytes)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            // Leave the failed file in place. Configuration is not committed
            // on this path, and another process could replace the directory entry.
            throw PolicyError("Could not finish writing the private file \(url.path): \(error.localizedDescription)")
        }
    }

    static func read(_ path: String, limit: Int = Backup.maximumBytes) throws -> Data {
        let descriptor = Darwin.open(path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw PolicyError("Could not open \(path): \(String(cString: strerror(errno))).") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_size <= Int64(limit), let bytes = try handle.read(upToCount: limit + 1), bytes.count <= limit else {
            throw PolicyError("Use a regular file no larger than \(limit) bytes: \(path).")
        }
        return bytes
    }
}
