import Darwin
import Foundation
import RuleApplication

struct StoreFiles {
    struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    enum Marker: Equatable {
        case installing(UUID)
        case active(UUID, migratedBy: UUID? = nil)

        var generation: UUID {
            switch self {
            case .installing(let id), .active(let id, _): id
            }
        }
    }

    static let markerVersion = 4
    let legacy: URL
    let generations: URL
    let lock: URL
    private let migration: URL

    init(directory: URL, filename: String) throws {
        guard !filename.isEmpty, filename != ".", filename != "..", !filename.contains("/"),
              !filename.contains("\0") else { throw StorageError("The local store filename is invalid.") }
        try Self.ensureDirectory(directory)
        guard let path = realpath(directory.path, nil) else {
            throw StorageError("Cannot locate the storage directory. Check permissions and retry.")
        }
        defer { free(path) }
        let root = URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)
        legacy = root.appendingPathComponent(filename)
        generations = root.appendingPathComponent("\(filename).stores", isDirectory: true)
        lock = root.appendingPathComponent("\(filename).owner")
        migration = root.appendingPathComponent("\(filename).migration")
    }

    func generation(_ id: UUID) -> URL { generations.appendingPathComponent(id.uuidString, isDirectory: true) }

    func prepare(_ id: UUID) throws -> URL {
        try Self.ensureDirectory(generations)
        let directory = generation(id)
        try Self.ensureDirectory(directory)
        return directory
    }

    func validate(_ id: UUID) throws -> URL {
        try Self.requireDirectory(generations)
        let directory = generation(id)
        try Self.requireDirectory(directory)
        return directory
    }

    func registerMigration(_ id: UUID) throws {
        try Data(id.uuidString.utf8).write(to: migration, options: .atomic)
    }

    func discardInterruptedMigration(keeping active: UUID? = nil) throws {
        guard try Self.fileExists(migration) else { return }
        let handle = try FileHandle(forReadingFrom: migration)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: 37), data.count == 36,
              let id = UUID(uuidString: String(decoding: data, as: UTF8.self)) else {
            throw StorageError("The Folder Rules migration record is invalid.")
        }
        if id != active {
            let staged = generation(id)
            var info = stat()
            if lstat(staged.path, &info) == 0 {
                try FileManager.default.removeItem(at: validate(id))
            } else if errno != ENOENT {
                throw StorageError("Couldn’t access the incomplete Folder Rules migration.")
            }
        }
        try FileManager.default.removeItem(at: migration)
    }

    func marker(in database: StoreDatabase) throws -> Marker? {
        guard try database.scalar("PRAGMA user_version") == Self.markerVersion else { return nil }
        let query = try SQLiteStatement(database.handle, "SELECT generation, phase, migration_session FROM folder_rules_cutover")
        guard try query.step(), let generation = try query.string(), let id = UUID(uuidString: generation) else {
            throw StorageError("The Folder Rules migration marker is invalid.")
        }
        let phase = try query.number(column: 1)
        let session = try query.string(column: 2)
        guard try !query.step() else { throw StorageError("The Folder Rules migration marker is ambiguous.") }
        switch phase {
        case 0 where session == nil: return .installing(id)
        case 1:
            let migratedBy = session.flatMap(UUID.init(uuidString:))
            guard session == nil || migratedBy != nil else {
                throw StorageError("The Folder Rules migration marker is invalid.")
            }
            return .active(id, migratedBy: migratedBy)
        default: throw StorageError("The Folder Rules migration marker is invalid.")
        }
    }

    func write(_ marker: Marker) throws {
        let temporary = legacy.deletingLastPathComponent().appendingPathComponent(".cutover-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try makeMarker(marker, at: temporary)
        guard rename(temporary.path, legacy.path) == 0 else {
            throw StorageError("Couldn’t activate the Folder Rules store. Check local storage and retry.")
        }
    }

    private func makeMarker(_ marker: Marker, at url: URL) throws {
        let db = try StoreDatabase(url: url)
        let phase: Int
        let session: String
        switch marker {
        case .installing:
            phase = 0
            session = "NULL"
        case let .active(_, migratedBy):
            phase = 1
            session = migratedBy.map { "'\($0.uuidString)'" } ?? "NULL"
        }
        try db.transaction {
            try db.execute("CREATE TABLE folder_rules_cutover(generation TEXT NOT NULL, phase INTEGER NOT NULL, migration_session TEXT)")
            try db.execute("INSERT INTO folder_rules_cutover VALUES ('\(marker.generation.uuidString)', \(phase), \(session))")
            try db.execute("PRAGMA user_version = \(Self.markerVersion)")
        }
    }

    static func fileExists(_ url: URL) throws -> Bool {
        try fileIdentity(url) != nil
    }

    static func fileIdentity(_ url: URL) throws -> FileIdentity? {
        var info = stat()
        if lstat(url.path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFREG else {
                throw StorageError("The local database is not a regular file.")
            }
            return FileIdentity(device: info.st_dev, inode: info.st_ino)
        }
        guard errno == ENOENT else { throw StorageError("Couldn’t access the Folder Rules store.") }
        return nil
    }

    private static func ensureDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try requireDirectory(directory)
    }

    private static func requireDirectory(_ directory: URL) throws {
        var info = stat()
        guard lstat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw StorageError("The storage folder is missing or is a link. Restore the original folder and try again.")
        }
    }
}

final class StoreOwnership {
    private let descriptor: Int32

    init(_ url: URL) throws {
        let fd = open(url.path, O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_RDWR | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw StorageError("Couldn’t reserve the Folder Rules store.") }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw StorageError("Folder Rules data is open in another process. Quit the other copy and try again.")
        }
        descriptor = fd
    }

    deinit { close(descriptor) }
}
