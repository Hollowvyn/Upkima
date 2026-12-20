import Darwin
import Foundation

/// An immutable preview, including the metadata needed to reject stale moves.
/// Only the engine can construct one. No file contents or security grants.
public struct Plan: Identifiable, Sendable, Equatable {
    public var id: String { source.path }
    public let folderID: UUID
    public let ruleID: UUID
    public let ruleName: String
    public let source: URL
    public let destination: URL
    public fileprivate(set) var blockedReason: String?

    fileprivate let root: Identity
    fileprivate let original: Snapshot
    fileprivate var destinationFolder: Identity?
}

struct Identity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t

    init(_ item: stat) {
        device = item.st_dev
        inode = item.st_ino
    }
}

struct Snapshot: Equatable, Sendable {
    let identity: Identity
    let size: off_t
    let modified, changed: [Int]

    init(_ item: stat) {
        identity = Identity(item)
        size = item.st_size
        modified = [item.st_mtimespec.tv_sec, item.st_mtimespec.tv_nsec]
        changed = [item.st_ctimespec.tv_sec, item.st_ctimespec.tv_nsec]
    }
}

private struct RuleError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

public enum Engine {
    private static let forbidden = CharacterSet.controlCharacters
        .union(.newlines).union(CharacterSet(charactersIn: "/\\:"))

    fileprivate static func safeName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255
            && name == name.trimmingCharacters(in: .whitespaces)
            && name.rangeOfCharacter(from: forbidden) == nil
            && !SystemFileFilter.isExcluded(name)
    }

    public static func validate(_ rule: Rule) throws {
        guard (1...80).contains(rule.name.count),
              !rule.name.trimmingCharacters(in: .whitespaces).isEmpty,
              rule.name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            throw RuleError("Use a rule name of 1–80 characters on one line.")
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-+"))
        guard (1...32).contains(rule.extensions.count),
              rule.extensions.allSatisfy({ (1...32).contains($0.count) &&
                  $0.rangeOfCharacter(from: allowed.inverted) == nil }) else {
            throw RuleError("Enter 1–32 extensions without dots, such as pdf or jpg. Use letters, digits, _, - or +.")
        }
        guard Set(rule.extensions.map { $0.lowercased() }).count == rule.extensions.count else {
            throw RuleError("Remove duplicate extensions.")
        }
        guard rule.contains.utf8.count <= 255, rule.contains.rangeOfCharacter(from: forbidden) == nil else {
            throw RuleError("Enter part of a filename without path separators or control characters.")
        }
        guard safeName(rule.destination) else {
            throw RuleError("Choose a visible subfolder name without slashes, colons or surrounding spaces.")
        }
        guard rule.prefix.isEmpty || safeName(rule.prefix + "x") else {
            throw RuleError("Use a shorter prefix without a leading dot, leading space, slash or colon.")
        }
    }

    /// First enabled match wins. Preview is read-only, even for missing subfolders.
    public static func preview(_ folder: WatchedFolder, only names: Set<String>? = nil) throws -> [Plan] {
        let rules = folder.rules.filter(\.enabled)
        try rules.forEach(validate)
        let directory = try Directory(folder.path, expected: folder.selection)
        let root = URL(filePath: folder.path, directoryHint: .isDirectory)
        var plans: [Plan] = []
        var reserved = Set<String>()
        let candidates = try names.map(Array.init) ?? directory.list()
        for name in candidates.sorted() {
            let ext = (name as NSString).pathExtension.lowercased()
            guard let rule = rules.first(where: {
                $0.extensions.contains(where: { $0.lowercased() == ext }) &&
                    ($0.contains.isEmpty || name.range(of: $0.contains, options: .caseInsensitive) != nil)
            }), let original = try directory.readyFile(name) else { continue }

            let target = rule.prefix + name
            let destination = root.appending(component: rule.destination, directoryHint: .isDirectory)
                .appending(component: target, directoryHint: .notDirectory)
            var plan = Plan(folderID: folder.id, ruleID: rule.id, ruleName: rule.name,
                            source: root.appending(component: name, directoryHint: .notDirectory),
                            destination: destination, root: directory.identity, original: original)
            do {
                guard safeName(target) else {
                    throw RuleError("The resulting filename is unsafe or too long. Shorten the prefix.")
                }
                plan.destinationFolder = try directory.inspectTarget(rule.destination, target)
                guard reserved.insert(destination.path.lowercased()).inserted else {
                    throw RuleError("Another file in this preview has the same destination.")
                }
            } catch {
                plan.blockedReason = error.localizedDescription
            }
            plans.append(plan)
        }
        return plans
    }

    public static func apply(_ plan: Plan) throws {
        if let reason = plan.blockedReason { throw RuleError(reason) }
        let root = try Directory(plan.source.deletingLastPathComponent().path)
        let source = plan.source.lastPathComponent
        let folder = plan.destination.deletingLastPathComponent().lastPathComponent
        let target = plan.destination.lastPathComponent
        let stale = RuleError("The file or folder changed. Preview again before moving it.")
        guard root.identity == plan.root, try root.readyFile(source) == plan.original else { throw stale }

        let existing = try root.inspectTarget(folder, target)
        if let prior = plan.destinationFolder, existing != prior { throw stale }
        if existing == nil {
            guard mkdirat(root.fd, folder, 0o700) == 0 else {
                throw fileError("Couldn’t create the destination folder")
            }
        }

        // Resolve both names from the opened root in a single exclusive move.
        // Fail closed if the volume cannot guarantee no overwrite or no symlinks.
        guard try root.readyFile(source) == plan.original else { throw stale }
        let flags = UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)
        guard renameatx_np(root.fd, source, root.fd, folder + "/" + target, flags) == 0 else {
            throw fileError("Couldn’t move the file. Check access and preview again")
        }
    }
}

private func fileError(_ message: String) -> RuleError {
    let description = NSError(domain: NSPOSIXErrorDomain, code: Int(errno)).localizedDescription
    return RuleError("\(message). \(description)")
}

/// Pin the selected directory while listing, inspecting or applying a plan.
/// Single-component names are validated before any descriptor-relative calls.
final class Directory {
    let fd: Int32
    let identity: Identity
    let stamp: FolderStamp

    init(_ path: String, expected: FolderStamp? = nil) throws {
        let components = path.split(separator: "/")
        guard path.hasPrefix("/"), !components.isEmpty, !path.utf8.contains(0),
              !components.contains("."), !components.contains("..") else {
            throw RuleError("Select a valid folder again.")
        }
        // Foundation abbreviates /private/var and /private/tmp even after
        // resolvingSymlinksInPath(). Expand these OS aliases only.
        let physical = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
        fd = open(physical, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw fileError("Can’t open this folder. Check access or select it again") }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0 else {
            let error = fileError("Can’t inspect this folder")
            close(fd)
            throw error
        }
        identity = Identity(metadata)
        let current = FolderStamp(inode: metadata.st_ino, seconds: metadata.st_birthtimespec.tv_sec,
                            nanos: metadata.st_birthtimespec.tv_nsec)
        if let expected, current != expected {
            close(fd)
            throw RuleError("The original folder was replaced. Use Add Folder to select it again before continuing.")
        }
        stamp = current
    }

    deinit { close(fd) }

    func list() throws -> [String] {
        let copy = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard copy >= 0 else { throw fileError("Can’t read this folder") }
        guard let stream = fdopendir(copy) else {
            let error = fileError("Can’t read this folder")
            close(copy)
            throw error
        }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw fileError("Couldn’t finish reading this folder") }
                return names
            }
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(bytes: $0.prefix(length), encoding: .utf8)
            }
            if let name { names.append(name) }
        }
    }

    func readyFile(_ name: String) throws -> Snapshot? {
        guard Engine.safeName(name) else { return nil }
        var item = stat()
        guard fstatat(fd, name, &item, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return nil }
            throw fileError("Can’t inspect a matching file")
        }
        guard item.st_mode & S_IFMT == S_IFREG, item.st_flags & UInt32(UF_HIDDEN) == 0,
              !FileReadiness.isMarkedBusy(name, in: fd, metadata: item) else { return nil }
        return Snapshot(item)
    }

    /// Returns nil only when the subfolder must be created at apply time.
    func inspectTarget(_ folder: String, _ name: String) throws -> Identity? {
        var item = stat()
        guard fstatat(fd, folder, &item, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return nil }
            throw fileError("Can’t inspect the destination folder")
        }
        guard item.st_mode & S_IFMT == S_IFDIR, item.st_flags & UInt32(UF_HIDDEN) == 0,
              item.st_dev == identity.device else {
            throw RuleError("Choose a visible subfolder on this volume. Files and links can’t be destinations.")
        }
        let directory = Identity(item)
        guard fstatat(fd, folder + "/" + name, &item, AT_SYMLINK_NOFOLLOW_ANY) != 0 else {
            throw RuleError("A file with that name already exists. Change the prefix or destination.")
        }
        guard errno == ENOENT else { throw fileError("Can’t inspect the destination file") }
        return directory
    }
}
