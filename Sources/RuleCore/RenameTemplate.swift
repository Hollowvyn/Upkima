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

// Adapted from Forel's ActionExecutor.swift date and rename substitutions,
// 2026-12-19. Use one supplied modification date and a single parsing pass.
// Inserted filenames are literal values and are never parsed as templates.

import Foundation

public enum RenameTemplate {
    private enum Part {
        case literal(String)
        case token(String)
    }

    public static func validate(_ pattern: String) throws {
        _ = try parse(pattern)
    }

    private static func parse(_ pattern: String) throws -> [Part] {
        let suffix = RenamePatternTokens.suffix
        let body = pattern.hasSuffix(suffix) ? String(pattern.dropLast(suffix.count)) : pattern
        guard pattern.utf8.count <= 255, Engine.safeName(body), !body.hasSuffix(".") else {
            throw RuleError("Use a visible filename template of up to 255 bytes, without path separators or a final dot.")
        }
        var parts: [Part] = []
        var buffer = ""
        var insideToken = false
        let bracesError = RuleError("Surround each filename token with one pair of braces.")
        for scalar in body.unicodeScalars {
            switch scalar {
            case "{":
                guard !insideToken else { throw bracesError }
                if !buffer.isEmpty { parts.append(.literal(buffer)) }
                insideToken = true
                buffer = "{"
            case "}":
                guard insideToken else { throw bracesError }
                buffer += "}"
                guard buffer != "{extension}" else {
                    throw RuleError("The extension is kept automatically. Use .{extension} only at the end.")
                }
                guard RenamePatternTokens.placeholders.contains(buffer) else {
                    throw RuleError("Unknown token \(buffer). Choose a token from the menu.")
                }
                parts.append(.token(buffer))
                insideToken = false
                buffer = ""
            default:
                buffer.unicodeScalars.append(scalar)
            }
        }
        guard !insideToken else { throw bracesError }
        if !buffer.isEmpty { parts.append(.literal(buffer)) }
        return parts
    }

    static func keepsExtension(of filename: String, in target: String) -> Bool {
        (filename as NSString).pathExtension == (target as NSString).pathExtension
    }

    public static func render(_ pattern: String, filename: String, modified: Date) throws -> String {
        let parts = try parse(pattern)
        guard Engine.safeName(filename) else { throw RuleError("The source filename is unsafe.") }
        let ext = (filename as NSString).pathExtension
        if ext.isEmpty && pattern.hasSuffix(RenamePatternTokens.suffix) {
            throw RuleError("This file has no extension. Omit .{extension} in the template.")
        }
        var values = try dateValues(modified)
        values["{name}"] = (filename as NSString).deletingPathExtension
        values["{kind}"] = Conditions.Kind.detect(filename)?.rawValue
        var output = ""
        for part in parts {
            switch part {
            case .literal(let text): output += text
            case .token(let token):
                guard let value = values[token], !value.isEmpty else {
                    throw RuleError("This file has no value for \(token). Choose another token.")
                }
                output += value
            }
        }
        // Normalize the generated stem once, preserving the extension's bytes and case.
        output = output.precomposedStringWithCanonicalMapping
        if !ext.isEmpty { output += "." + ext }
        guard Engine.safeName(output), keepsExtension(of: filename, in: output) else {
            throw RuleError("The result would change the extension or create an unsafe name. Keep it under 256 bytes.")
        }
        return output
    }

    private static func dateValues(_ date: Date) throws -> [String: String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day,
              let hour = parts.hour, let minute = parts.minute else {
            throw RuleError("The file's modification date is unavailable.")
        }
        let yyyy = String(format: "%04d", year)
        func padded(_ value: Int) -> String { String(format: "%02d", value) }
        return [
            "{date_modified}": "\(yyyy)-\(padded(month))-\(padded(day))",
            "{year}": yyyy, "{month}": padded(month), "{day}": padded(day),
            "{hour}": padded(hour), "{minute}": padded(minute), "{quarter}": String((month - 1) / 3 + 1)
        ]
    }
}
