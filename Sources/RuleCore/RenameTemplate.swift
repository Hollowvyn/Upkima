import Foundation

public enum RenameTemplate {
    public static func validate(_ pattern: String, fields: [String: String] = [:]) throws {
        _ = try expand(pattern, fields: fields) { $0.rawValue }
    }

    package static func subfolder(_ template: String, fields: [String: String]) throws -> String {
        let name = try expand(template, fields: fields) { _ in
            throw RuleError("Use only the named fields from the filename pattern in a subfolder.")
        }.precomposedStringWithCanonicalMapping
        guard Engine.safeName(name) else { throw RuleError("The resulting subfolder must be one safe, visible name of at most 255 bytes.") }
        return name
    }

    package static func keepsExtension(of filename: String, in target: String) -> Bool {
        let expected = (filename as NSString).pathExtension
        let actual = (target as NSString).pathExtension
        return expected.utf8.elementsEqual(actual.utf8)
    }

    public static func render(_ pattern: String, filename: String, modified: Date, fields: [String: String] = [:]) throws -> String {
        guard Engine.safeName(filename) else {
            throw RuleError("Choose a visible file with a valid name.")
        }
        let original = filename as NSString
        let ext = original.pathExtension
        lazy var local = Calendar(identifier: .gregorian).dateComponents(in: .current, from: modified)

        let base = try expand(pattern, fields: fields) { field in
            switch field {
            case .name:
                return ext.isEmpty ? filename : original.deletingPathExtension
            case .fileExtension:
                guard !ext.isEmpty else {
                    throw RuleError("Remove .{extension} to include files without an extension.")
                }
                return ""
            case .kind:
                guard let kind = Conditions.Kind.detect(filename) else {
                    throw RuleError("This file’s extension has no known kind. Remove {kind} to include it.")
                }
                return kind.rawValue
            case .date, .year, .month, .day, .hour, .minute, .second, .quarter:
                return try dateValue(field, local)
            }
        }

        // Normalize only the new stem. Keep every byte of the source extension,
        // including its spelling and any decomposed Unicode characters.
        let stem = base.precomposedStringWithCanonicalMapping
        let result = ext.isEmpty ? stem : stem + "." + ext
        guard Engine.safeName(result), keepsExtension(of: filename, in: result) else {
            throw RuleError("The new name must be visible, keep its extension and fit in 255 UTF-8 bytes.")
        }
        return result
    }

    /// Walk only the original template. Text emitted by a field can contain
    /// braces, including strings that look like other fields.
    private static func expand(_ pattern: String, fields: [String: String], value: (RenameField) throws -> String) throws -> String {
        guard Engine.safeName(pattern), !pattern.hasSuffix(".") else {
            throw RuleError("Use a visible filename template of at most 255 UTF-8 bytes without a final period.")
        }
        var output = ""
        var input = pattern.unicodeScalars[...]
        while let scalar = input.popFirst() {
            switch scalar {
            case "}":
                throw RuleError("Remove the unmatched closing brace from the filename template.")
            case "{":
                guard let end = input.firstIndex(of: "}") else {
                    throw RuleError("Close the filename token with a matching brace.")
                }
                let spelling = "{" + String(input[...end])
                input = input[input.index(after: end)...]
                guard let field = RenameField(rawValue: spelling) else {
                    let key = String(spelling.dropFirst().dropLast())
                    guard let field = fields[key] else {
                        throw RuleError("Define \(spelling) in the filename pattern or choose a token from Insert token.")
                    }
                    output += field
                    continue
                }
                if field == .fileExtension {
                    guard input.isEmpty, pattern.hasSuffix(RenamePatternTokens.suffix),
                          !pattern.hasSuffix("." + RenamePatternTokens.suffix) else {
                        throw RuleError("Use .{extension} only once at the end of the template.")
                    }
                    // The renderer supplies the original dot and extension exactly once.
                    output.removeLast()
                }
                output += try value(field)
            default:
                output.unicodeScalars.append(scalar)
            }
        }
        return output
    }

    private static func dateValue(_ field: RenameField, _ local: DateComponents) throws -> String {
        guard let year = local.year, let month = local.month, let day = local.day,
              let hour = local.hour, let minute = local.minute, let second = local.second else {
            throw RuleError("The modification date is unavailable for this file.")
        }

        switch field {
        case .date: return String(format: "%04d-%02d-%02d", year, month, day)
        case .year: return String(format: "%04d", year)
        case .month: return String(format: "%02d", month)
        case .day: return String(format: "%02d", day)
        case .hour: return String(format: "%02d", hour)
        case .minute: return String(format: "%02d", minute)
        case .second: return String(format: "%02d", second)
        case .quarter: return String(1 + (month - 1) / 3)
        default: throw RuleError("Choose a modification date token.")
        }
    }
}
