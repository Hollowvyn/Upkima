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
    public package(set) var conflictPolicy: ConflictPolicy?
    public package(set) var captures: [String: String] = [:]
    public let trash: Bool
    public package(set) var blockedReason: String?
    package var outputs: [ActionOutput] = []
    package var copyFile = false
    package var invoiceValues: [String: String] = [:]
    package var temporaryBlock = false
    package var nested: NestedParent?
    package var sourcePrefix: String { nested.map { $0.relative + "/" } ?? "" }
    public var displaySource: String { archiveSource?.relativePath ?? sourcePrefix + source.lastPathComponent }
    public var displayDestination: String {
        if let final = outputs.last {
            return sourcePrefix + final.url.path.dropFirst(source.deletingLastPathComponent().path.count + 1)
        }
        return stepDestination
    }
    package var stepDestination: String {
        if trash { return "Trash/" + source.lastPathComponent }
        if renameInPlace { return sourcePrefix + destination.lastPathComponent }
        if externalDestination != nil { return destination.path }
        if let dateRoute { return sourcePrefix + dateRoute.path + "/" + destination.lastPathComponent }
        if let datedArchiveBase { return datedArchiveBase + "/" + destination.deletingLastPathComponent().lastPathComponent + "/" + destination.lastPathComponent }
        return sourcePrefix + destination.deletingLastPathComponent().lastPathComponent + "/" + destination.lastPathComponent
    }

    package let externalDestination: Destination?

    package let root: Identity
    package let original: Snapshot
    package var destinationFolder: Identity?
    // The kept peers must still exist when a ranked plan runs. Copies of
    // the same Swift dictionary share storage until mutated.
    package var retained: [String: Snapshot] = [:]
    package var timeSensitive = false
    package var renameInPlace = false
    package var dateRoute: DateRoute?
    package var datedArchiveBase: String?
    package var archiveBaseStamp: FolderStamp?
    package var archiveSource: ArchiveMember?

    package init(folderID: UUID, ruleID: UUID, ruleName: String, source: URL, destination: URL,
                 trash: Bool, externalDestination: Destination?, root: Identity, original: Snapshot) {
        self.folderID = folderID
        self.ruleID = ruleID
        self.ruleName = ruleName
        self.source = source
        self.destination = destination
        self.trash = trash
        self.externalDestination = externalDestination
        self.root = root
        self.original = original
    }
}

package struct RuleError: LocalizedError {
    let message: String
    package let temporary: Bool
    package init(_ message: String, temporary: Bool = false) {
        self.message = message
        self.temporary = temporary
    }
    package var errorDescription: String? { message }
}

extension Rule {
    package func acceptsName(_ name: String, ext: String) -> Bool {
        acceptsExtension(ext) && (conditions ?? Conditions()).matchesName(name, text: contains)
        && (captureKind?.accepts(name) ?? true)
        && (filenamePattern == nil || filenamePattern?.captures(in: name) != nil)
    }
}

public enum Engine {
    private static let forbidden = CharacterSet.controlCharacters
        .union(.newlines).union(CharacterSet(charactersIn: "/\\:"))

    package static func safeName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255
            && name == name.trimmingCharacters(in: .whitespaces)
            && name.rangeOfCharacter(from: forbidden) == nil
            && !SystemFileFilter.isExcluded(name)
    }

    /// Syntactic checks only. Imported paths never trigger filesystem calls.
    package static func validDirectoryPath(_ path: String) -> Bool {
        let components = path.split(separator: "/")
        return path.hasPrefix("/") && !components.isEmpty &&
            !components.contains(".") && !components.contains("..") &&
            path.utf8.count < 4096 && path.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static func validateNames(_ extensions: [String], text: String) throws {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-+"))
        guard extensions.count <= 32,
              extensions.allSatisfy({ (1...32).contains($0.count) &&
                  $0.rangeOfCharacter(from: allowed.inverted) == nil }) else {
            throw RuleError("Enter up to 32 extensions without dots, such as pdf or jpg. Use letters, digits, _, - or +.")
        }
        guard Set(extensions.map { $0.lowercased() }).count == extensions.count else {
            throw RuleError("Remove duplicate extensions.")
        }
        guard text.utf8.count <= 255, text.rangeOfCharacter(from: forbidden) == nil else {
            throw RuleError("Enter part of a filename without path separators or control characters.")
        }
    }

    public static func validate(_ rule: Rule) throws {
        guard (1...80).contains(rule.name.count),
              !rule.name.trimmingCharacters(in: .whitespaces).isEmpty,
              rule.name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            throw RuleError("Use a rule name of 1–80 characters on one line.")
        }
        if let rows = rule.additionalConditions {
            var ids = Set<UUID>()
            try RuleCondition.validate(rows, for: rule, depth: 0, ids: &ids)
        }
        try rule.documentMatch?.validate(for: rule)
        try rule.conditions?.validate(text: rule.contains)
        if rule.conditions?.ageBasis == .archiveTransfer {
            throw RuleError("Set archive retention on the watched source to use successful transfer age.")
        }
        if rule.conditions?.ageBasis == .capture && rule.captureKind == nil {
            throw RuleError("Choose a capture kind to use capture time.")
        }
        if rule.conflictPolicy != nil && (rule.ignore == true || rule.trash == true || rule.datedArchive == true
            || (rule.renameInPlace == true && rule.captureKind != nil)) {
            throw RuleError("Choose a conflict policy only for ordinary moves or renames.")
        }
        if let folders = rule.dateFolders {
            guard rule.datedArchive != true, rule.renameInPlace != true, rule.ignore != true, rule.trash != true,
                  folders.source != .capture || rule.captureKind != nil else {
                throw RuleError("Date folders require a move action and a capture type when using capture time.")
            }
        }
        if rule.datedArchive == true {
            guard rule.ignore != true, rule.trash != true, rule.externalDestination == nil,
                  rule.prefix.isEmpty, rule.renamePattern == nil, safeName(rule.destination) else {
                throw RuleError("Choose a visible archive subfolder and preserve the original filename.")
            }
        }
        if let keep = rule.keepNewest, !(1...10_000).contains(keep) {
            throw RuleError("Keep between 1 and 10,000 newest files.")
        }
        guard !rule.extensions.isEmpty || !rule.contains.trimmingCharacters(in: .whitespaces).isEmpty ||
                rule.captureKind != nil || rule.filenamePattern != nil ||
                rule.additionalConditions != nil || rule.conditions?.hasFileFilter == true || (rule.keepNewest != nil && rule.ignore != true) else {
            throw RuleError("Add an extension, filename filter, kind, size or modification date.")
        }
        try validateNames(rule.extensions, text: rule.contains)
        if !rule.templateFields.isEmpty || rule.filenamePattern != nil {
            try rule.filenamePattern?.validate()
            if rule.datedArchive == true && rule.destination.contains("{") {
                throw RuleError("Use a fixed base subfolder for dated archives.")
            }
            if rule.externalDestination == nil && !rule.destination.isEmpty {
                _ = try RenameTemplate.subfolder(rule.destination, fields: rule.fieldExamples)
            }
        }
        if let actions = rule.orderedActions { return try rule.validateActions(actions) }
        if rule.renameInPlace == true {
            guard rule.ignore != true, rule.trash != true, rule.keepNewest == nil,
                  rule.datedArchive != true, rule.destination.isEmpty, rule.externalDestination == nil,
                  rule.needsDestination != true else {
                throw RuleError("Rename in place cannot have another action, destination or retention limit.")
            }
            if rule.captureKind != nil {
                guard rule.prefix.isEmpty, rule.renamePattern == nil else {
                    throw RuleError("Native capture renames use the verified capture time.")
                }
                return
            }
            guard !rule.prefix.isEmpty || rule.renamePattern != nil else {
                throw RuleError("Enter a prefix or a filename template for Rename in place.")
            }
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
        } else if rule.renameInPlace != true && !safeName(rule.destination) {
            throw RuleError("Choose a visible subfolder name without slashes, colons or surrounding spaces.")
        }
        if let pattern = rule.renamePattern {
            guard rule.prefix.isEmpty else { throw RuleError("Choose a prefix or a template.") }
            try RenameTemplate.validate(pattern, fields: rule.fieldExamples)
        }
        guard rule.prefix.isEmpty || safeName(rule.prefix + "x") else {
            throw RuleError("Use a shorter prefix without a leading dot, leading space, slash or colon.")
        }
    }

    package struct Candidate {
        package let name: String
        package let ext: String
        package let original: Snapshot
        let first: Int
        package var modified: Date { original.modificationDate }

        package init(name: String, ext: String, original: Snapshot, first: Int) {
            self.name = name
            self.ext = ext
            self.original = original
            self.first = first
        }

        static func newestFirst(_ a: Self, _ b: Self) -> Bool {
            let left = a.original.modified, right = b.original.modified
            if left != right { return left > right }
            return a.name < b.name
        }
    }

    package static func match(_ candidates: [Candidate], rules: [Rule], ranked: Bool, only names: Set<String>?,
                              now: Date, onProtected: ((String, UUID) -> Void)?,
                              content: (Rule, Candidate) -> Bool? = { _, _ in nil },
                              onUnavailable: ((UUID) -> Void)? = nil, report: ((UnmatchedFile) -> Void)?) throws
    -> (winners: [(file: Candidate, rule: Int)], retained: [Int: [String: Snapshot]], firstTimed: Int?) {
        let firstTimed = rules.firstIndex(where: \.isTimed)
        let rows = rules.map { $0.additionalConditions?.map { ConditionCheck($0, now: now) } }
        let boundaries = firstTimed == nil ? nil : rules.map { $0.conditions?.ageBoundary(at: now) }
        // Visiting newest first lets every rule count only the files that
        // reached it. Earlier matches, including protected files, never enter
        // a later rule's pool. Age applies only after the top N are kept.
        let files = ranked ? candidates.sorted(by: Candidate.newestFirst) : candidates
        var retained: [Int: [String: Snapshot]] = [:]
        var winners: [(file: Candidate, rule: Int)] = []
        nextFile: for file in files {
            try Task.checkCancellation()
            let name = file.name
            let requested = names?.contains(name) ?? true
            for index in file.first..<rules.count {
                let rule = rules[index]
                guard index == file.first || rule.acceptsName(name, ext: file.ext) else { continue }
                if let checks = rows[index], rule.keepNewest != nil || rule.needsClockEvidence {
                    guard checks.result(for: rule, name: name, ext: file.ext, file: file.original,
                                        now: now, skippingAge: true) != false else { continue }
                }
                let date = rule.clock(for: name, file: file.original, now: now)
                if rule.needsClockEvidence && date == nil {
                    var filters = rule.conditions ?? Conditions()
                    filters.age = .any
                    if filters.matchesFile(name: name, size: file.original.size, modified: file.modified, now: now) {
                        if requested { onUnavailable?(rule.id) }
                        if requested { report?(UnmatchedFile(name: name, reason: "“\(rule.name)” needs a reliable local date. Review this file manually.", stoppedBy: rule.id)) }
                        continue nextFile
                    }
                }
                if rule.renameInPlace == true, rule.captureKind?.isCanonical(name) == true {
                    // A later expiry rule can still win once the file is due.
                    continue
                }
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
                guard rule.conditions?.matchesFile(name: name, size: file.original.size, date: date,
                                                   now: now, boundary: boundaries?[index]) ?? true else { continue }
                if let checks = rows[index] {
                    let result = checks.result(for: rule, name: name, ext: file.ext, file: file.original, now: now)
                    if result == false { continue }
                    if result == nil {
                        if requested { onUnavailable?(rule.id) }
                        if requested { report?(UnmatchedFile(name: name, reason: "“\(rule.name)” needs unavailable file information. Review this file manually.", stoppedBy: rule.id)) }
                        continue nextFile
                    }
                }
                if rule.documentMatch != nil {
                    try Task.checkCancellation()
                    guard let matched = content(rule, file) else {
                        if requested {
                            onUnavailable?(rule.id)
                            report?(UnmatchedFile(name: name, reason: "“\(rule.name)” needs local text access and an active watch. Unsupported, busy or unreadable files stay in place.", stoppedBy: rule.id))
                        }
                        continue nextFile
                    }
                    if !matched { continue }
                }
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
                if rules[file.first].renameInPlace == true,
                   rules[file.first].captureKind?.isCanonical(name) == true {
                    report?(UnmatchedFile(name: name, reason: "Already uses the capture name."))
                    continue nextFile
                }
                if let report, let checks = rows[file.first],
                   let mismatch = checks.first(where: {
                       $0.matches(rules[file.first], name: name, ext: file.ext, file: file.original, now: now) == false
                   }) {
                    report(UnmatchedFile(name: name, reason: "“\(rules[file.first].name)” requires \(mismatch.row.summary)."))
                    continue nextFile
                }
                report?(UnmatchedFile.explain(name: name, ext: file.ext,
                                              size: file.original.size, modified: file.modified,
                                              rules: rules, eligible: rules[file.first],
                                              evidence: rules[file.first].clock(for: name, file: file.original, now: now)))
            }
        }
        return (winners, retained, firstTimed)
    }

    package static func renderedName(for rule: Rule, filename: String, modified: Date, fields: [String: String] = [:]) throws -> String {
        let rendered = try rule.renamePattern.map {
            try RenameTemplate.render($0, filename: filename, modified: modified, fields: fields)
        } ?? rule.prefix + filename
        guard safeName(rendered), RenameTemplate.keepsExtension(of: filename, in: rendered) else {
            throw RuleError("The result is unsafe, too long or changes the extension. Edit the filename rule.")
        }
        return rendered
    }
}
