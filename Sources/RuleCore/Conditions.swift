import Foundation

/// The editor keeps partially entered numbers as strings. Only active comparisons
/// need numeric operands. Both draft validation and a live scan use the same parser.
public struct Conditions: Codable, Equatable, Sendable {
    public enum NameOperator: String, CaseIterable, Codable, Sendable {
        case contains
        case startsWith = "starts with"
        case endsWith = "ends with"
        case isEqual = "is"
        case isNot = "is not"
        case doesNotContain = "does not contain"
    }

    public enum Kind: String, CaseIterable, Codable, Sendable {
        case any = "Any kind"
        case image = "Image"
        case movie = "Video"
        case audio = "Audio"
        case pdf = "PDF"
        case document = "Document"
        case text = "Text"
        case spreadsheet = "Spreadsheet"
        case presentation = "Presentation"
        case archive = "Archive"
        case diskImage = "Disk image"

        /// A fixed vocabulary keeps results independent of installed applications.
        static func detect(_ filename: String) -> Kind? {
            switch (filename as NSString).pathExtension.lowercased() {
            case "png", "jpg", "jpeg", "gif", "tif", "tiff", "webp", "heic", "heif", "bmp", "svg", "avif",
                 "arw", "cr2", "cr3", "dng", "nef", "raw": .image
            case "mov", "mp4", "m4v", "avi", "mkv", "webm", "mpeg", "mpg", "wmv", "flv": .movie
            case "wav", "mp3", "m4a", "aac", "aif", "aiff", "ogg", "flac", "opus", "wma": .audio
            case "pdf": .pdf
            case "doc", "docx", "odt", "pages": .document
            case "txt", "rtf", "md", "markdown", "log": .text
            case "xls", "xlsx", "csv", "numbers", "ods", "tsv": .spreadsheet
            case "ppt", "pptx", "key", "odp": .presentation
            case "zip", "rar", "tar", "gz", "tgz", "tbz", "7z", "bz2", "xz", "cab", "zst": .archive
            case "dmg", "iso", "img", "sparseimage": .diskImage
            default: nil
            }
        }
    }

    public enum SizeOperator: String, CaseIterable, Codable, Sendable {
        case any = "Any size"
        case greater = "Larger than"
        case less = "Smaller than"
        case equal = "Exactly"
    }

    public enum Unit: String, CaseIterable, Codable, Sendable {
        case bytes = "bytes"
        case kib = "KiB"
        case mib = "MiB"
        case gib = "GiB"

        fileprivate var multiplier: Int64 {
            switch self {
            case .bytes: 1
            case .kib: 1 << 10
            case .mib: 1 << 20
            case .gib: 1 << 30
            }
        }
    }

    public enum Age: String, CaseIterable, Codable, Sendable {
        case any = "Any time"
        case older = "Older than"
        case within = "Within last"
    }

    public enum AgeBasis: String, CaseIterable, Codable, Sendable {
        case modified, arrival, capture, archiveTransfer

        public var label: String {
            switch self {
            case .modified: "Modified"
            case .arrival: "Added to folder"
            case .capture: "Captured"
            case .archiveTransfer: "Archived"
            }
        }
    }

    public var ageBasis: AgeBasis?
    public var nameOperator: NameOperator = .contains
    public var matchCase = false
    public var ignoreExtension = false
    public var kind: Kind = .any
    public var sizeOperator: SizeOperator = .any
    public var amount = ""
    public var unit: Unit = .mib
    public var age: Age = .any
    public var days = ""

    public init() {}

    public var hasFileFilter: Bool {
        kind != .any || sizeOperator != .any || age != .any
    }

    public var summary: String {
        var details: [String] = []
        if matchCase { details.append("Match case") }
        if ignoreExtension { details.append("Ignore extension") }
        if kind != .any { details.append(kind.rawValue) }
        if sizeOperator != .any {
            details.append("\(sizeOperator.rawValue) \(amount) \(unit.rawValue)")
        }
        if age != .any {
            let label = dayCount == 1 ? "day" : "days"
            details.append("\((ageBasis ?? .modified).label) \(age.rawValue.lowercased()) \(days) \(label)")
        }
        return details.joined(separator: " · ")
    }

    private static func decimal(_ input: String) -> Int64? {
        guard input.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int64(input)
    }

    private var byteCount: Int64? {
        let scale = unit.multiplier
        guard amount.utf8.count <= 19, let value = Self.decimal(amount), value <= Int64.max / scale else { return nil }
        return value * scale
    }

    private var dayCount: Int? {
        guard days.utf8.count <= 5, let value = Self.decimal(days), (1...36_500).contains(value) else { return nil }
        return Int(value)
    }

    public func validate(text: String? = nil) throws {
        let needsText = nameOperator != .contains || matchCase || ignoreExtension
        if let text, needsText || !text.isEmpty, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw RuleError("Enter a filename or part of a name for this comparison.")
        }
        if amount.utf8.count > 19 || (sizeOperator != .any && byteCount == nil) {
            throw RuleError("Enter a whole size from 0 to \(Int64.max / unit.multiplier) \(unit.rawValue).")
        }
        if days.utf8.count > 5 || (age != .any && dayCount == nil) {
            throw RuleError("Enter a whole number of days from 1 to 36,500.")
        }
    }

    public func matchesName(_ filename: String, text: String) -> Bool {
        if text.isEmpty { return true }
        let candidate = ignoreExtension ? (filename as NSString).deletingPathExtension : filename
        let options: String.CompareOptions = matchCase ? [] : [.caseInsensitive]
        switch nameOperator {
        case .isEqual, .isNot:
            let equal = candidate.compare(text, options: options) == .orderedSame
            return nameOperator == .isEqual ? equal : !equal
        case .contains, .doesNotContain:
            let found = candidate.range(of: text, options: options) != nil
            return nameOperator == .contains ? found : !found
        case .startsWith:
            return candidate.range(of: text, options: options.union(.anchored)) != nil
        case .endsWith:
            return candidate.range(of: text, options: options.union([.anchored, .backwards])) != nil
        }
    }

    public func matchesFile(name: String, size: Int64, modified: Date, now: Date = Date()) -> Bool {
        matchesFile(name: name, size: size, modified: modified, now: now, boundary: ageBoundary(at: now))
    }

    // Share a cutoff across files in one pass. Recompute it on each scan
    // because a calendar day can be shorter or longer than 24 hours.
    func ageBoundary(at now: Date) -> Date? {
        guard age != .any, let count = dayCount else { return nil }
        return Calendar.current.date(byAdding: .day, value: -count, to: now)
    }

    func matchesFile(name: String, size: Int64, modified: Date, now: Date, boundary: Date?) -> Bool {
        matchesFile(name: name, size: size, date: (ageBasis ?? .modified) == .modified ? modified : nil,
                    now: now, boundary: boundary)
    }

    func matchesFile(name: String, size: Int64, date: Date?, now: Date, boundary: Date?) -> Bool {
        if kind != .any && Kind.detect(name) != kind { return false }
        guard acceptsSize(size) else { return false }
        if age == .any { return true }
        guard let boundary, let date, date <= now else { return false }
        return age == .older ? date < boundary : date >= boundary
    }

    private func acceptsSize(_ size: Int64) -> Bool {
        switch sizeOperator {
        case .any: true
        case .greater: byteCount.map { size > $0 } ?? false
        case .less: byteCount.map { size < $0 } ?? false
        case .equal: byteCount == size
        }
    }
}
