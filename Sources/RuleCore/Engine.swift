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
    public let trash: Bool
    public fileprivate(set) var blockedReason: String?
    public var displayDestination: String {
        if trash { return "Trash/" + source.lastPathComponent }
        if externalDestination != nil { return destination.path }
        return destination.deletingLastPathComponent().lastPathComponent + "/" + destination.lastPathComponent
    }

    let externalDestination: Destination?

    let root: Identity
    let original: Snapshot
    var destinationFolder: Identity?
    // The kept peers must still exist when a ranked plan runs. Copies of
    // the same Swift dictionary share storage until mutated.
    var retained: [String: Snapshot] = [:]
    var timeSensitive = false
}

struct Identity: Codable, Equatable, Sendable {
    let device: dev_t
    let inode: ino_t

    init(_ item: stat) {
        device = item.st_dev
        inode = item.st_ino
    }
}

struct Snapshot: Codable, Equatable, Sendable {
    let identity: Identity
    let size: off_t
    let birth, modified, changed: [Int]

    init(_ item: stat) {
        identity = Identity(item)
        size = item.st_size
        birth = [item.st_birthtimespec.tv_sec, item.st_birthtimespec.tv_nsec]
        modified = [item.st_mtimespec.tv_sec, item.st_mtimespec.tv_nsec]
        changed = [item.st_ctimespec.tv_sec, item.st_ctimespec.tv_nsec]
    }
}

struct RuleError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private extension Rule {
    func acceptsName(_ name: String, ext: String) -> Bool {
        acceptsExtension(ext) && (conditions ?? Conditions()).matchesName(name, text: contains)
    }
}

public enum Engine {
    private static let forbidden = CharacterSet.controlCharacters
        .union(.newlines).union(CharacterSet(charactersIn: "/\\:"))

    static func safeName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255
            && name == name.trimmingCharacters(in: .whitespaces)
            && name.rangeOfCharacter(from: forbidden) == nil
            && !SystemFileFilter.isExcluded(name)
    }

    /// Syntactic checks only. Imported paths never trigger filesystem calls.
    static func validDirectoryPath(_ path: String) -> Bool {
        let components = path.split(separator: "/")
        return path.hasPrefix("/") && !components.isEmpty &&
            !components.contains(".") && !components.contains("..") &&
            path.utf8.count < 4096 && path.rangeOfCharacter(from: .controlCharacters) == nil
    }

    public static func validate(_ rule: Rule) throws {
        guard (1...80).contains(rule.name.count),
              !rule.name.trimmingCharacters(in: .whitespaces).isEmpty,
              rule.name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            throw RuleError("Use a rule name of 1–80 characters on one line.")
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-+"))
        try rule.conditions?.validate(text: rule.contains)
        if let keep = rule.keepNewest, !(1...10_000).contains(keep) {
            throw RuleError("Keep between 1 and 10,000 newest files.")
        }
        guard !rule.extensions.isEmpty || !rule.contains.trimmingCharacters(in: .whitespaces).isEmpty ||
                rule.conditions?.hasFileFilter == true || (rule.keepNewest != nil && rule.ignore != true) else {
            throw RuleError("Add an extension, filename filter, kind, size or modification date.")
        }
        guard rule.extensions.count <= 32,
              rule.extensions.allSatisfy({ (1...32).contains($0.count) &&
                  $0.rangeOfCharacter(from: allowed.inverted) == nil }) else {
            throw RuleError("Enter up to 32 extensions without dots, such as pdf or jpg. Use letters, digits, _, - or +.")
        }
        guard Set(rule.extensions.map { $0.lowercased() }).count == rule.extensions.count else {
            throw RuleError("Remove duplicate extensions.")
        }
        guard rule.contains.utf8.count <= 255, rule.contains.rangeOfCharacter(from: forbidden) == nil else {
            throw RuleError("Enter part of a filename without path separators or control characters.")
        }
        if rule.trash == true {
            guard rule.ignore != true, rule.prefix.isEmpty, rule.renamePattern == nil,
                  rule.externalDestination == nil, rule.needsDestination != true, rule.destination.isEmpty else {
                throw RuleError("A Trash rule can’t also ignore, rename or choose a destination.")
            }
            return
        }
        if rule.ignore == true {
            guard rule.keepNewest == nil, rule.prefix.isEmpty, rule.renamePattern == nil,
                  rule.externalDestination == nil, rule.needsDestination != true,
                  rule.destination.isEmpty || safeName(rule.destination) else {
                throw RuleError("An ignore rule can’t also move, rename or keep a set number of files.")
            }
            return
        }
        if rule.needsDestination == true {
            guard !rule.enabled else { throw RuleError("Choose a destination before enabling this rule.") }
        } else if let selected = rule.externalDestination {
            guard validDirectoryPath(selected.path) else { throw RuleError("Choose a valid destination folder.") }
        } else if !safeName(rule.destination) {
            throw RuleError("Choose a visible subfolder name without slashes, colons or surrounding spaces.")
        }
        if let pattern = rule.renamePattern {
            guard rule.prefix.isEmpty else { throw RuleError("Choose a prefix or a template.") }
            try RenameTemplate.validate(pattern)
        }
        guard rule.prefix.isEmpty || safeName(rule.prefix + "x") else {
            throw RuleError("Use a shorter prefix without a leading dot, leading space, slash or colon.")
        }
    }

    /// First enabled match wins. Preview is read-only, even for missing subfolders.
    public static func preview(_ folder: WatchedFolder, only names: Set<String>? = nil,
                               now: Date = Date()) throws -> [Plan] {
        try scan(folder, only: names, now: now, report: nil)
    }

    /// Only the interactive review needs names and reasons for skipped files.
    public static func review(_ folder: WatchedFolder, only names: Set<String>? = nil,
                              now: Date = Date()) throws -> PreviewReport {
        var unmatched: [UnmatchedFile] = []
        let plans = try scan(folder, only: names, now: now, report: { unmatched.append($0) })
        return PreviewReport(plans: plans, unmatched: unmatched.sorted { $0.name < $1.name })
    }

    private struct Candidate {
        let name: String
        let ext: String
        let original: Snapshot
        let first: Int
        var modified: Date { original.modificationDate }

        static func newestFirst(_ a: Self, _ b: Self) -> Bool {
            let left = a.original.modified, right = b.original.modified
            if left != right { return right.lexicographicallyPrecedes(left) }
            return a.name < b.name
        }
    }

    static func scan(_ folder: WatchedFolder, only names: Set<String>? = nil, now: Date = Date(),
                     resolveTrash: (URL) throws -> Destination = TrashLocation.resolve(for:),
                     list: (Directory, Bool) throws -> [String] = { directory, _ in try directory.list() },
                     onProtected: ((String, UUID) -> Void)? = nil,
                     report: ((UnmatchedFile) -> Void)? = nil) throws -> [Plan] {
        let rules = folder.rules.filter(\.enabled)
        try rules.forEach(validate)
        let directory = try Directory(folder.path, expected: folder.selection)
        let root = URL(filePath: folder.path, directoryHint: .isDirectory)
        let ranked = rules.contains { $0.keepNewest != nil }
        let firstTimed = rules.firstIndex { ($0.conditions?.age ?? .any) != .any }
        let boundaries = firstTimed == nil ? nil : rules.map { $0.conditions?.ageBoundary(at: now) }
        // A watcher event or editor sample cannot change the size of a
        // retention pool. Rank against the folder, then narrow the output.
        let candidates: [String]
        if let names, !ranked {
            candidates = Array(names)
        } else {
            candidates = try list(directory, ranked)
        }
        var files: [Candidate] = []
        for name in candidates {
            try Task.checkCancellation()
            let ext = (name as NSString).pathExtension.lowercased()
            // Store just the first eligible rule per file. Test lower ones
            // only if this candidate falls through the earlier rules.
            let first = rules.firstIndex { $0.acceptsName(name, ext: ext) }
            let requested = names?.contains(name) ?? true
            if first == nil && (report == nil || !requested) { continue }
            let inspection = try directory.inspectFile(name)
            guard case .ready(let original) = inspection else {
                if case .busy = inspection, requested {
                    report?(UnmatchedFile(name: name, reason: "This file is busy. Preview again when the transfer finishes."))
                }
                continue
            }
            guard let first else {
                report?(UnmatchedFile.explain(name: name, ext: ext, size: original.size,
                                              modified: original.modificationDate, rules: rules, eligible: nil))
                continue
            }
            files.append(Candidate(name: name, ext: ext, original: original, first: first))
        }

        // Visiting newest first lets every rule count only the files that
        // reached it. Earlier matches, including protected files, never enter
        // a later rule's pool. Age applies only after the top N are kept.
        if ranked { files.sort(by: Candidate.newestFirst) }
        var retained: [Int: [String: Snapshot]] = [:]
        var winners: [(file: Candidate, rule: Int)] = []
        nextFile: for file in files {
            try Task.checkCancellation()
            let name = file.name
            let requested = names?.contains(name) ?? true
            for index in file.first..<rules.count {
                let rule = rules[index]
                guard index == file.first || rule.acceptsName(name, ext: file.ext) else { continue }
                if let keep = rule.keepNewest, (retained[index]?.count ?? 0) < keep {
                    var pool = rule.conditions ?? Conditions()
                    pool.age = .any
                    guard pool.matchesFile(name: name, size: file.original.size, modified: file.modified, now: now) else {
                        continue
                    }
                    retained[index, default: [:]][name] = file.original
                    if requested { onProtected?(name, rule.id) }
                    if requested, let report {
                        let group = keep == 1 ? "the newest matching file" : "the newest \(keep) matching files"
                        report(UnmatchedFile(name: name, reason: "“\(rule.name)” keeps \(group) in place.",
                                             protectedBy: rule.id))
                    }
                    continue nextFile
                }
                guard rule.conditions?.matchesFile(name: name, size: file.original.size, modified: file.modified,
                                                   now: now, boundary: boundaries?[index]) ?? true else { continue }
                if requested {
                    if rule.ignore == true {
                        onProtected?(name, rule.id)
                        report?(UnmatchedFile(name: name, reason: "Ignored by “\(rule.name)”. No later rules run.",
                                              protectedBy: rule.id))
                    } else {
                        winners.append((file, index))
                    }
                }
                continue nextFile
            }
            if requested {
                report?(UnmatchedFile.explain(name: name, ext: file.ext,
                                              size: file.original.size, modified: file.modified,
                                              rules: rules, eligible: rules[file.first]))
            }
        }

        // Reservation order is always alphabetical, independent of ranking.
        var plans: [Plan] = []
        var reserved = Set<String>()
        var trashFolder: Destination?
        var checkedTrash = false
        for (file, index) in winners.sorted(by: { $0.file.name < $1.file.name }) {
            try Task.checkCancellation()
            let name = file.name, original = file.original, modified = file.modified
            let rule = rules[index]
            let trash = rule.trash == true
            var external = rule.externalDestination
            var target = name
            var renderError: String?
            if trash {
                // Resolve once, only for a winning Trash action. Never
                // enumerate Trash, leak its path, or fall back to a child.
                if !checkedTrash {
                    trashFolder = try? resolveTrash(root)
                    checkedTrash = true
                }
                external = trashFolder
                if external == nil {
                    renderError = "Can’t access Trash for this folder. Check access and try again."
                }
            } else {
                do {
                    let rendered = try rule.renamePattern.map {
                        try RenameTemplate.render($0, filename: name, modified: modified)
                    } ?? rule.prefix + name
                    guard safeName(rendered), RenameTemplate.keepsExtension(of: name, in: rendered) else {
                        throw RuleError("The result is unsafe, too long or changes the extension. Edit the filename rule.")
                    }
                    target = rendered
                } catch { renderError = error.localizedDescription }
            }
            let parent = external.map { URL(filePath: $0.path, directoryHint: .isDirectory) }
                ?? root.appending(component: trash ? "Trash" : rule.destination, directoryHint: .isDirectory)
            let destination = parent.appending(component: target, directoryHint: .notDirectory)
            var plan = Plan(folderID: folder.id, ruleID: rule.id, ruleName: rule.name,
                            source: root.appending(component: name, directoryHint: .notDirectory),
                            destination: destination, trash: trash, externalDestination: external,
                            root: directory.identity, original: original)
            do {
                if let renderError { throw RuleError(renderError) }
                plan.destinationFolder = try directory.inspectTarget(rule.destination, target, external: external)
                guard reserved.insert(destination.path.lowercased()).inserted else {
                    throw RuleError("Another file in this preview has the same destination.")
                }
            } catch {
                plan.blockedReason = trash
                    ? renderError ?? "Can’t move this file to Trash. Check for a name conflict or an access restriction."
                    : error.localizedDescription
            }
            plan.retained = retained[index] ?? [:]
            plan.timeSensitive = firstTimed.map { $0 <= index } ?? false
            plans.append(plan)
        }
        return plans
    }

    public static func apply(_ plan: Plan) throws {
        _ = try perform(prepare(plan))
    }
}

func fileError(_ message: String) -> RuleError {
    let description = NSError(domain: NSPOSIXErrorDomain, code: Int(errno)).localizedDescription
    return RuleError("\(message). \(description)")
}

/// Pin the selected directory while listing, inspecting or applying a plan.
/// Single-component names are validated before any descriptor-relative calls.
final class Directory {
    let fd: Int32
    let identity: Identity
    let stamp: FolderStamp

    convenience init(_ path: String, expected: FolderStamp? = nil) throws {
        guard Engine.validDirectoryPath(path) else {
            throw RuleError("Select a valid folder again.")
        }
        // Foundation abbreviates /private/var and /private/tmp even after
        // resolvingSymlinksInPath(). Expand these OS aliases only.
        let physical = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
        try self.init(fd: open(physical, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC), expected: expected)
    }

    /// Pin the exact child directory for both forward moves and reversals.
    convenience init(parent: Directory, child: String) throws {
        guard Engine.safeName(child) else { throw RuleError("Invalid destination folder name.") }
        try self.init(fd: openat(parent.fd, child, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC),
                      within: parent.identity)
    }

    private init(fd: Int32, expected: FolderStamp? = nil, within parent: Identity? = nil) throws {
        self.fd = fd
        guard fd >= 0 else { throw fileError("Can’t open this folder. Check access or select it again") }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0 else {
            let error = fileError("Can’t inspect this folder")
            close(fd)
            throw error
        }
        if let parent, metadata.st_dev != parent.device || metadata.st_flags & UInt32(UF_HIDDEN) != 0 {
            close(fd)
            throw RuleError("Choose a visible subfolder on this volume.")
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

    func list(limit: Int? = nil) throws -> [String] {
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
            try Task.checkCancellation()
            if let limit, names.count >= limit { return names }
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw fileError("Couldn’t finish reading this folder") }
                return names
            }
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(bytes: $0.prefix(length), encoding: .utf8)
            }
            if let name, name != ".", name != ".." { names.append(name) }
        }
    }

    func readyFile(_ name: String, includeBusy: Bool = false) throws -> Snapshot? {
        guard case .ready(let file) = try inspectFile(name, includeBusy: includeBusy) else { return nil }
        return file
    }

    fileprivate enum Inspection { case skipped, busy, ready(Snapshot) }

    fileprivate func inspectFile(_ name: String, includeBusy: Bool = false) throws -> Inspection {
        guard Engine.safeName(name) else { return .skipped }
        var item = stat()
        guard fstatat(fd, name, &item, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return .skipped }
            throw fileError("Can’t inspect a file in this folder")
        }
        guard item.st_mode & S_IFMT == S_IFREG, item.st_flags & UInt32(UF_HIDDEN) == 0 else { return .skipped }
        if !includeBusy && FileReadiness.isMarkedBusy(name, in: fd, metadata: item) { return .busy }
        return .ready(Snapshot(item))
    }

    /// Resolve a separately authorized destination. Never fall back to a
    /// cross-volume copy and delete if an exclusive rename isn't possible.
    func selectedDestination(_ destination: Destination) throws -> Directory {
        let selected = try Directory(destination.path, expected: destination.stamp)
        guard selected.identity.device == identity.device else {
            throw RuleError("Choose a destination on the same volume as the watched folder.")
        }
        guard selected.identity != identity else {
            throw RuleError("Choose a destination other than the watched folder.")
        }
        return selected
    }

    /// A dangling link, directory or otherwise ineligible entry still occupies a name.
    func vacant(_ name: String) throws -> Bool {
        var item = stat()
        if fstatat(fd, name, &item, AT_SYMLINK_NOFOLLOW) == 0 { return false }
        guard errno == ENOENT else { throw fileError("Couldn’t check for a filename conflict") }
        return true
    }

    /// Returns nil only when a direct subfolder must be created at apply time.
    func inspectTarget(_ folder: String, _ name: String, external: Destination?) throws -> Identity? {
        let collision = RuleError("A file with that name already exists. Change the prefix or destination.")
        if let external {
            let selected = try selectedDestination(external)
            guard try selected.vacant(name) else { throw collision }
            return selected.identity
        }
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
            throw collision
        }
        guard errno == ENOENT else { throw fileError("Can’t inspect the destination file") }
        return directory
    }
}
