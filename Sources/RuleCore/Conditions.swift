// Forel - A native macOS file-automation app
// Copyright (C) 2026  Lab421
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

// Modified for Folder Rules, 2026-12-19. Adapted Forel's ConditionEvaluator
// matchString, detectKind, size and date comparisons. Only use the filename
// and metadata already provided by the engine.

import Foundation

public struct Conditions: Codable, Equatable, Sendable {
    public enum NameOperator: String, CaseIterable, Codable, Sendable {
        case contains, startsWith = "starts with", endsWith = "ends with"
        case isEqual = "is", isNot = "is not", doesNotContain = "does not contain"
    }

    public enum Kind: String, CaseIterable, Codable, Sendable {
        case any = "Any kind", image = "Image", movie = "Video", audio = "Audio"
        case pdf = "PDF", document = "Document", text = "Text", spreadsheet = "Spreadsheet"
        case presentation = "Presentation", archive = "Archive", diskImage = "Disk image"

        /// Extension-based classification only. Unknowns must not silently
        /// fall into a broad "document" rule and move unexpected files.
        static func detect(_ name: String) -> Kind? {
            switch (name as NSString).pathExtension.lowercased() {
            case "jpg", "jpeg", "png", "gif", "bmp", "tiff", "tif", "webp", "svg", "heic", "heif",
                 "raw", "cr2", "cr3", "nef", "arw", "dng", "avif": .image
            case "mp4", "mov", "avi", "mkv", "m4v", "wmv", "flv", "webm", "mpg", "mpeg": .movie
            case "mp3", "aac", "flac", "wav", "aiff", "aif", "m4a", "ogg", "wma", "opus": .audio
            case "pdf": .pdf
            case "doc", "docx", "odt", "pages": .document
            case "txt", "md", "markdown", "rtf", "rst", "log": .text
            case "xls", "xlsx", "numbers", "ods", "csv", "tsv": .spreadsheet
            case "ppt", "pptx", "key", "odp": .presentation
            case "zip", "tar", "gz", "bz2", "7z", "rar", "xz", "zst", "tgz", "tbz", "cab": .archive
            case "dmg", "iso", "img", "sparseimage": .diskImage
            default: nil
            }
        }
    }

    public enum SizeOperator: String, CaseIterable, Codable, Sendable {
        case any = "Any size", greater = "Larger than", less = "Smaller than", equal = "Exactly"
    }

    public enum Unit: String, CaseIterable, Codable, Sendable {
        case bytes = "bytes", kib = "KiB", mib = "MiB", gib = "GiB"

        var multiplier: Int64 {
            switch self {
            case .bytes: 1
            case .kib: 1_024
            case .mib: 1_048_576
            case .gib: 1_073_741_824
            }
        }
    }

    public enum Age: String, CaseIterable, Codable, Sendable {
        case any = "Any time", older = "Older than", within = "Within last"
    }

    public var nameOperator = NameOperator.contains
    public var matchCase = false
    public var ignoreExtension = false
    public var kind = Kind.any
    public var sizeOperator = SizeOperator.any
    public var amount = ""
    public var unit = Unit.mib
    public var age = Age.any
    public var days = ""

    public init() {}

    public var hasFileFilter: Bool { kind != .any || sizeOperator != .any || age != .any }

    public var summary: String {
        var parts: [String] = []
        if matchCase { parts.append("Match case") }
        if ignoreExtension { parts.append("Ignore extension") }
        if kind != .any { parts.append(kind.rawValue) }
        if sizeOperator != .any { parts.append("\(sizeOperator.rawValue) \(amount) \(unit.rawValue)") }
        if age != .any {
            let count = days == "1" ? "day" : "days"
            parts.append("Modified \(age.rawValue.lowercased()) \(days) \(count)")
        }
        return parts.joined(separator: " · ")
    }

    private struct Invalid: LocalizedError {
        let errorDescription: String?
    }

    private var sizeBytes: Int64? {
        guard amount.utf8.count <= 19, amount.allSatisfy({ $0.isASCII && $0.isNumber }),
              let count = Int64(amount) else { return nil }
        let (bytes, overflow) = count.multipliedReportingOverflow(by: unit.multiplier)
        return overflow ? nil : bytes
    }

    private var dayCount: Int? {
        guard days.utf8.count <= 5, days.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(days), (1...36500).contains(value) else { return nil }
        return value
    }

    public func validate(text: String? = nil) throws {
        if let text, (nameOperator != .contains || matchCase || ignoreExtension || !text.isEmpty),
           text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw Invalid(errorDescription: "Enter a filename filter or restore the default filename options.")
        }
        if (sizeOperator != .any || !amount.isEmpty) && sizeBytes == nil {
            throw Invalid(errorDescription: "Use a nonnegative whole number for file size. Try a smaller value if the size is too large.")
        }
        if (age != .any || !days.isEmpty) && dayCount == nil {
            throw Invalid(errorDescription: "Enter a whole number of days from 1 to 36500.")
        }
    }

    /// Match the full name by default. Ignore extension removes only the
    /// final suffix. Case folding preserves accents.
    public func matchesName(_ filename: String, text: String) -> Bool {
        if text.isEmpty { return true }
        let name = ignoreExtension ? (filename as NSString).deletingPathExtension : filename
        let options: String.CompareOptions = matchCase ? [] : .caseInsensitive
        func finds(_ direction: String.CompareOptions = []) -> Bool {
            name.range(of: text, options: options.union(direction)) != nil
        }
        switch nameOperator {
        case .isEqual: return name.compare(text, options: options) == .orderedSame
        case .isNot: return name.compare(text, options: options) != .orderedSame
        case .contains: return finds()
        case .doesNotContain: return !finds()
        case .startsWith: return finds(.anchored)
        case .endsWith: return finds([.anchored, .backwards])
        }
    }

    public func matchesFile(name: String, size: Int64, modified: Date, now: Date = Date()) -> Bool {
        if kind != .any && Kind.detect(name) != kind { return false }
        if sizeOperator != .any {
            guard let threshold = sizeBytes else { return false }
            switch sizeOperator {
            case .greater: guard size > threshold else { return false }
            case .less: guard size < threshold else { return false }
            case .equal: guard size == threshold else { return false }
            case .any: break
            }
        }
        guard age != .any else { return true }
        guard let count = dayCount,
              let cutoff = Calendar.current.date(byAdding: .day, value: -count, to: now)
        else { return false }
        return age == .older ? modified < cutoff : modified >= cutoff && modified <= now
    }
}
