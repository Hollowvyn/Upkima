import Darwin
import FileSafety
import Foundation
import RuleCore

extension Engine {
    /// First enabled match wins. Preview is read-only, even for missing subfolders.
    public static func preview(_ folder: WatchedFolder, only names: Set<String>? = nil,
                               now: Date = Date(), userProtectedDirectories: [String] = []) throws -> [Plan] {
        try scan(folder, only: names, now: now, userProtectedDirectories: userProtectedDirectories, report: nil)
    }

    /// Only the interactive review needs names and reasons for skipped files.
    public static func review(_ folder: WatchedFolder, only names: Set<String>? = nil,
                              now: Date = Date(), userProtectedDirectories: [String] = []) throws -> PreviewReport {
        var unmatched: [UnmatchedFile] = []
        var inspected: [String: Snapshot] = [:]
        let plans = try scan(folder, only: names, now: now, userProtectedDirectories: userProtectedDirectories,
                             inspected: { inspected[$0] = $1 }, report: { unmatched.append($0) })
        // Plans already retain their own snapshots. Keep metadata for unmatched files only.
        for plan in plans { inspected[plan.displaySource] = nil }
        let decisions = PreviewDecisions(rules: folder.rules, now: now, unmatched: inspected)
        return PreviewReport(plans: plans, unmatched: unmatched.sorted { $0.name < $1.name }, decisions: decisions)
    }

    static func scan(_ folder: WatchedFolder, only names: Set<String>? = nil, now: Date = Date(),
                     userProtectedDirectories: [String] = [],
                     reader: DocumentReader = readLocalText, approvedRoot: FolderStamp? = nil,
                     resolveTrash: (URL) throws -> Destination = TrashLocation.resolve(for:),
                     list: (Directory, Bool) throws -> [String] = { directory, _ in try directory.list() },
                     onProtected: ((String, UUID) -> Void)? = nil,
                     onSafetyProtected: ((String) -> Void)? = nil,
                     onUnavailable: ((UUID) -> Void)? = nil,
                     inspected: ((String, Snapshot) -> Void)? = nil,
                     report: ((UnmatchedFile) -> Void)? = nil) throws -> [Plan] {
        if folder.recursionDepth != nil {
            return try nestedScan(folder, only: names, now: now, protected: userProtectedDirectories,
                                  inspected: inspected, report: report, reader: reader)
        }
        let rules = folder.rules.filter(\.enabled)
        try rules.forEach(validate)
        let directory = try Directory(folder.path, expected: folder.selection)
        let rootProtection = try directory.ruleProtectionReason(asWatched: true, userProtectedDirectories: userProtectedDirectories)
        if let rootProtection {
            onSafetyProtected?(rootProtection)
            // A background scan never inspects entries of a protected root.
            if report == nil { return [] }
        }
        let root = URL(filePath: folder.path, directoryHint: .isDirectory)
        let ranked = rules.contains { $0.keepNewest != nil }
        let readsOpened = rules.contains(where: \.needsLastOpened)
        let readsArrival = rules.contains(where: \.needsArrivalEvidence)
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
            // Safety exclusions come before ranking, ignore rules and moves.
            // They must never occupy a keep-newest slot or become a candidate.
            let userProtection = userProtectedDirectories.isEmpty ? nil : ApplicationPathProtection.userProtectionReason(
                for: folder.path + "/" + name, userProtectedDirectories: userProtectedDirectories)
            if let reason = rootProtection ?? ApplicationPathProtection.reason(for: name) ?? userProtection {
                if requested, report != nil || onSafetyProtected != nil, try directory.visibleForProtectionReview(name) {
                    onSafetyProtected?(reason)
                    report?(UnmatchedFile(name: name, reason: reason))
                }
                continue
            }
            let inspection = try directory.inspectFile(name, readArrival: readsArrival && first != nil,
                                                       readOpened: readsOpened && first != nil)
            guard case .ready(let original) = inspection else {
                if case .busy = inspection, requested {
                    report?(UnmatchedFile(name: name, reason: "This file is busy. Preview again when the transfer finishes."))
                }
                continue
            }
            if requested { inspected?(name, original) }
            guard let first else {
                report?(UnmatchedFile.explain(name: name, ext: ext, size: original.size,
                                              modified: original.modificationDate, rules: rules, eligible: nil))
                continue
            }
            files.append(Candidate(name: name, ext: ext, original: original, first: first))
        }

        var extracted: [String: [String: String]] = [:]
        let (winners, retained, firstTimed) = try match(files, rules: rules, ranked: ranked, only: names,
                                                       now: now, onProtected: onProtected, content: { rule, file in
            guard let filter = rule.documentMatch, folder.watching, let approved = filter.approval,
                  filter.fields == nil || filter.allowNames == true,
                  approved == (approvedRoot ?? folder.selection), DocumentMatch.formats.contains(file.ext),
                  (1...DocumentMatch.limit).contains(file.original.size),
                  let text = reader(directory, file.name, file.original) else { return nil }
            guard text.localizedCaseInsensitiveContains(filter.term) != filter.negative else { return false }
            if let fields = filter.fields, names?.contains(file.name) ?? true {
                extracted[file.name] = InvoiceField.extract(fields, from: text)
            }
            return true
        }, onUnavailable: onUnavailable, report: report)

        // Reservation order is always alphabetical, independent of ranking.
        var plans: [Plan] = []
        var reserved = Set<String>()
        var next: [String: Int] = [:]
        var trashFolder: Destination?
        var checkedTrash = false
        let datedDay = rules.contains(where: { $0.datedArchive == true }) ? archiveDay(now) : nil
        var checkedParents: Set<String> = []
        var protectedParents: [String: String] = [:]
        for (file, index) in winners.sorted(by: { $0.file.name < $1.file.name }) {
            try Task.checkCancellation()
            let name = file.name, original = file.original, modified = file.modified
            let rule = rules[index]
            if let actions = rule.orderedActions {
                var plan = project(actions, for: rule, file: file, in: folder, root: root, directory: directory,
                                   protected: userProtectedDirectories, reserved: &reserved)
                plan.timeSensitive = (firstTimed.map { $0 <= index } ?? false) || rule.captureKind != nil
                plans.append(plan)
                continue
            }
            let trash = rule.trash == true
            var external = rule.externalDestination
            let invoice = extracted[name] ?? [:]
            var captures = rule.filenamePattern?.captures(in: name) ?? [:]
            captures.merge(invoice) { first, _ in first }
            var subfolder = rule.destination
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
                    if rule.documentMatch?.fields != nil && invoice.isEmpty {
                        throw RuleError("Missing, ambiguous or unsafe invoice fields. Check the labelled lines and ISO date.")
                    }
                    if rule.renameInPlace == true, let kind = rule.captureKind,
                       let date = kind.capturedAt(name, file: original, now: now) {
                        var collision = 1
                        repeat {
                            target = kind.canonicalName(name, at: date, collision: collision)
                            if try directory.vacant(target), !reserved.contains(root.appending(component: target).path.lowercased()) { break }
                            collision += 1
                            guard collision <= 10_000 else { throw RuleError("Too many captures share this timestamp.") }
                        } while true
                    } else {
                        if !captures.isEmpty && external == nil && rule.renameInPlace != true {
                            subfolder = try RenameTemplate.subfolder(rule.destination, fields: captures)
                        }
                        target = try renderedName(for: rule, filename: name, modified: modified, fields: captures)
                    }
                } catch { renderError = error.localizedDescription }
            }
            let ordinaryParent = external.map { URL(filePath: $0.path, directoryHint: .isDirectory) }
                ?? (rule.renameInPlace == true ? root : root.appending(component: trash ? "Trash" : subfolder, directoryHint: .isDirectory))
            let datedBase = rule.datedArchive == true ? subfolder : nil
            let batchDay = datedBase == nil ? nil : datedDay
            var parent = batchDay.map { ordinaryParent.appending(component: $0, directoryHint: .isDirectory) } ?? ordinaryParent
            var route: DateRoute?
            if let folders = rule.dateFolders, renderError == nil {
                do {
                    let dates = try folders.components(for: rule, name: name, file: original, now: now)
                    for date in dates { parent.append(component: date, directoryHint: .isDirectory) }
                    route = DateRoute(base: external, names: (external == nil ? [subfolder] : []) + dates)
                } catch { renderError = error.localizedDescription }
            }
            if let policy = rule.conflictPolicy, policy != .block, renderError == nil {
                do {
                    let output: Directory?
                    if var path = route {
                        output = try path.traverse(from: directory, for: .preview, protected: userProtectedDirectories)
                        route = path
                    } else if rule.renameInPlace == true {
                        guard name.caseInsensitiveCompare(target) != .orderedSame,
                              rule.prefix.isEmpty || !name.hasPrefix(rule.prefix) else {
                            throw RuleError("Unchanged, case-only or already prefixed. This file stays in place.")
                        }
                        output = directory
                    } else if let external {
                        output = try directory.selectedDestination(external)
                    } else {
                        output = try directory.vacant(subfolder) ? nil : Directory(parent: directory, child: subfolder)
                    }
                    guard let chosen = try resolveConflict(target, parent: parent, output: output, policy: policy,
                                                          reserved: reserved, next: &next, protected: userProtectedDirectories) else {
                        let path = external == nil ? (route?.path ?? (rule.renameInPlace == true ? "" : subfolder)) : parent.path
                        let label = path.isEmpty ? target : path + "/" + target
                        report?(UnmatchedFile(name: name, reason: "Skip · \(label) is already taken or reserved in this preview.",
                                              skippedBy: rule.id))
                        continue
                    }
                    target = chosen
                } catch is CancellationError { throw CancellationError() }
                catch { renderError = error.localizedDescription }
            }
            let destination = parent.appending(component: target, directoryHint: .notDirectory)
            var plan = Plan(folderID: folder.id, ruleID: rule.id, ruleName: rule.name,
                            source: root.appending(component: name, directoryHint: .notDirectory),
                            destination: destination, trash: trash, externalDestination: external,
                            root: directory.identity, original: original)
            if !trash, datedBase == nil, rule.renameInPlace != true || rule.captureKind == nil {
                plan.conflictPolicy = rule.conflictPolicy ?? .block
            }
            plan.captures = captures
            plan.invoiceValues = invoice
            plan.datedArchiveBase = datedBase
            plan.renameInPlace = rule.renameInPlace == true
            do {
                if let renderError { throw RuleError(renderError) }
                if var route {
                    let output = try route.traverse(from: directory, for: .preview, protected: userProtectedDirectories)
                    plan.dateRoute = route
                    plan.destinationFolder = output?.identity
                    if let output, try !output.vacant(target) { throw RuleError("The date folder already contains this filename.") }
                } else if let datedBase, let batchDay {
                    let inspected = try inspectArchiveTarget(root: directory, base: datedBase, batch: batchDay, target: target)
                    plan.archiveBaseStamp = inspected.base
                    plan.destinationFolder = inspected.batch
                } else if plan.renameInPlace {
                    guard name != target, rule.prefix.isEmpty || !name.hasPrefix(rule.prefix) else {
                        throw RuleError("Already named. This file will stay in place.")
                    }
                    guard name.caseInsensitiveCompare(target) != .orderedSame else {
                        throw RuleError("Only capitalization would change. Rename this file in Finder.")
                    }
                    guard try directory.vacant(target) else { throw RuleError("The name is already taken.") }
                    plan.destinationFolder = directory.identity
                } else {
                    plan.destinationFolder = try directory.inspectTarget(subfolder, target, external: external)
                }
                if checkedParents.insert(parent.path).inserted {
                    protectedParents[parent.path] = ruleLocationProtectionReason(parent.path, userProtectedDirectories: userProtectedDirectories)
                }
                let userProtection = userProtectedDirectories.isEmpty ? nil : ApplicationPathProtection.userProtectionReason(
                    for: destination.path, userProtectedDirectories: userProtectedDirectories)
                if let reason = protectedParents[parent.path] ?? ApplicationPathProtection.reason(for: target) ?? userProtection {
                    plan.blockedReason = reason
                } else if !reserved.insert(destination.path.lowercased()).inserted {
                    throw RuleError("Another file in this preview has the same destination.")
                }
            } catch {
                plan.temporaryBlock = (error as? RuleError)?.temporary == true
                plan.blockedReason = trash
                    ? renderError ?? "Can’t move this file to Trash. Check for a name conflict or an access restriction."
                    : error.localizedDescription
            }
            plan.retained = retained[index] ?? [:]
            plan.timeSensitive = (firstTimed.map { $0 <= index } ?? false) || rule.captureKind != nil || rule.dateFolders != nil
            plans.append(plan)
        }
        return plans
    }
}

func fileError(_ message: String) -> RuleError {
    let code = errno
    let description = NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedDescription
    return RuleError("\(message). \(description)", temporary: [EBUSY, EAGAIN, EINTR, ETIMEDOUT].contains(code))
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
        try self.init(fd: open(physical, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC), expected: expected, path: physical)
    }

    /// Pin the exact child directory for both forward moves and reversals.
    convenience init(parent: Directory, child: String) throws {
        guard Engine.safeName(child) else { throw RuleError("Invalid destination folder name.") }
        try self.init(fd: openat(parent.fd, child, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC),
                      within: parent.identity)
    }

    private init(fd: Int32, expected: FolderStamp? = nil, path: String? = nil, within parent: Identity? = nil) throws {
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
        var current = FolderStamp(inode: metadata.st_ino, seconds: metadata.st_birthtimespec.tv_sec,
                            nanos: metadata.st_birthtimespec.tv_nsec)
        if let path, expected == nil || expected?.volumeID != nil {
            do { current.volumeID = try Self.volumeID(fd, path: path) }
            catch { close(fd); throw error }
        }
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

    func readyFile(_ name: String, includeBusy: Bool = false, readArrival: Bool = false, readOpened: Bool = false) throws -> Snapshot? {
        guard case .ready(let file) = try inspectFile(name, includeBusy: includeBusy, readArrival: readArrival, readOpened: readOpened) else { return nil }
        return file
    }

    fileprivate enum Inspection { case skipped, busy, ready(Snapshot) }

    fileprivate func inspectFile(_ name: String, includeBusy: Bool = false, readArrival: Bool = false, readOpened: Bool = false) throws -> Inspection {
        guard Engine.safeName(name) else { return .skipped }
        var item = stat()
        guard fstatat(fd, name, &item, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return .skipped }
            throw fileError("Can’t inspect a file in this folder")
        }
        guard item.st_mode & S_IFMT == S_IFREG, item.st_flags & UInt32(UF_HIDDEN) == 0 else { return .skipped }
        if !includeBusy && FileReadiness.isMarkedBusy(name, in: fd, metadata: item) { return .busy }
        var snapshot = Snapshot(item)
        if readArrival { snapshot.arrivalDate = arrivalDate(name) }
        if readOpened { snapshot.lastOpened = lastOpened(name, expected: snapshot) }
        return .ready(snapshot)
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
