import Foundation

/// The policy format uses a deliberately bounded, unambiguous YAML 1.2 subset
/// (block mappings/sequences, JSON-style scalars, and quoted/plain strings).
/// It requires no dependencies and rejects aliases, tags and duplicate keys.
package enum PolicyYAML {
    private struct Line {
        let number: Int
        let indent: Int
        let value: String

        func error(_ message: String) -> PolicyError {
            PolicyError("Line \(number): \(message)")
        }
    }

    package static func decode(_ data: Data) throws -> [String: Any] {
        guard data.count <= Backup.maximumBytes, let source = String(data: data, encoding: .utf8) else {
            throw PolicyError("Use a UTF-8 policy no larger than 8 MB.")
        }
        var lines: [Line] = []
        for (number, raw) in source.components(separatedBy: .newlines).enumerated() {
            let indentation = raw.prefix(while: { $0 == " " }).count
            guard !raw.dropFirst(indentation).hasPrefix("\t"), indentation % 2 == 0 else {
                throw PolicyError("Line \(number + 1): indent with pairs of spaces.")
            }
            let value = withoutComment(String(raw.dropFirst(indentation))).trimmingCharacters(in: .whitespaces)
            if value.isEmpty { continue }
            let line = Line(number: number + 1, indent: indentation, value: value)
            // Both "-" followed by a mapping and the familiar "- key: value"
            // spelling become identical to the parser.
            if value.hasPrefix("- "), mapping(String(value.dropFirst(2))) != nil {
                lines.append(Line(number: line.number, indent: indentation, value: "-"))
                lines.append(Line(number: line.number, indent: indentation + 2, value: String(value.dropFirst(2))))
            } else {
                lines.append(line)
            }
        }
        guard !lines.isEmpty else { throw PolicyError("The policy is empty.") }
        var parser = Parser(lines: lines)
        guard let map = try parser.node(indent: 0, depth: 0) as? [String: Any], parser.index == lines.count else {
            throw PolicyError("The policy must be a single top-level mapping.")
        }
        return map
    }

    package static func encode(_ object: [String: Any]) throws -> Data {
        var lines: [String] = []
        try emit(object, indent: 0, lines: &lines)
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        guard data.count <= Backup.maximumBytes else { throw PolicyError("The policy exceeds 8 MB.") }
        return data
    }

    private static func emit(_ node: Any, indent: Int, lines: inout [String]) throws {
        let spaces = String(repeating: " ", count: indent)
        if let mapping = node as? [String: Any] {
            for key in mapping.keys.sorted() {
                guard let value = mapping[key] else { continue }
                if isCollection(value) {
                    lines.append(spaces + key + ":")
                    try emit(value, indent: indent + 2, lines: &lines)
                } else {
                    lines.append(spaces + key + ": " + (try scalarText(value)))
                }
            }
        } else if let sequence = node as? [Any] {
            for value in sequence {
                if isCollection(value) {
                    lines.append(spaces + "-")
                    try emit(value, indent: indent + 2, lines: &lines)
                } else {
                    lines.append(spaces + "- " + (try scalarText(value)))
                }
            }
        }
    }

    private static func isCollection(_ value: Any) -> Bool {
        if let map = value as? [String: Any] { return !map.isEmpty }
        if let list = value as? [Any] { return !list.isEmpty }
        return false
    }

    private static func scalarText(_ object: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    private static func withoutComment(_ text: String) -> String {
        var quote: Character?
        var escaped = false
        var preceding: Character?
        for (index, character) in zip(text.indices, text) {
            defer { preceding = character }
            if escaped { escaped = false; continue }
            if quote == "\"" && character == "\\" { escaped = true; continue }
            if let current = quote {
                if character == current { quote = nil }
                continue
            }
            if character == "\"" || character == "'" { quote = character; continue }
            if character == "#", preceding == nil || preceding?.isWhitespace == true {
                return String(text[..<index])
            }
        }
        return text
    }

    private static func mapping(_ text: String) -> (String, String)? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let key = String(text[..<colon])
        guard !key.isEmpty, key.utf8.allSatisfy({ byte in
            (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 95 || byte == 45
        }) else { return nil }
        let tail = text[text.index(after: colon)...]
        guard tail.isEmpty || tail.first == " " else { return nil }
        return (key, tail.trimmingCharacters(in: .whitespaces))
    }

    private struct Parser {
        let lines: [Line]
        var index = 0

        mutating func node(indent: Int, depth: Int) throws -> Any {
            guard depth <= 32, index < lines.count, lines[index].indent == indent else {
                throw PolicyError("Unexpected indentation or excessive nesting in policy.")
            }
            if lines[index].value == "-" || lines[index].value.hasPrefix("- ") {
                var result: [Any] = []
                while index < lines.count && lines[index].indent == indent {
                    let line = lines[index]
                    guard line.value == "-" || line.value.hasPrefix("- ") else {
                        throw line.error("Expected another sequence item.")
                    }
                    index += 1
                    if line.value == "-" {
                        result.append(try node(indent: indent + 2, depth: depth + 1))
                    } else {
                        result.append(try scalar(String(line.value.dropFirst(2)), line: line))
                    }
                }
                return result
            }
            var result: [String: Any] = [:]
            while index < lines.count && lines[index].indent == indent {
                let line = lines[index]
                guard let (key, value) = mapping(line.value) else { throw line.error("Expected a key followed by a colon.") }
                guard result[key] == nil else { throw line.error("Duplicate key '\(key)'.") }
                index += 1
                if value.isEmpty {
                    result[key] = try node(indent: indent + 2, depth: depth + 1)
                } else {
                    result[key] = try scalar(value, line: line)
                }
            }
            return result
        }

        private func scalar(_ value: String, line: Line) throws -> Any {
            if value == "null" { return NSNull() }
            if value == "true" { return true }
            if value == "false" { return false }
            if let integer = Int(value), String(integer) == value { return integer }
            if value.hasPrefix("\"") || value.hasPrefix("[") || value.hasPrefix("{") {
                guard let parsed = try? JSONSerialization.jsonObject(with: Data(value.utf8), options: .fragmentsAllowed),
                      parsed is String || parsed is [Any] || value == "{}" else {
                    throw line.error("Use JSON-style double quotes or an array; write mappings as blocks.")
                }
                if let array = parsed as? [Any], array.contains(where: { $0 is [String: Any] || $0 is [Any] }) {
                    throw line.error("Write nested collections as blocks.")
                }
                return parsed
            }
            if let first = value.first, "&*!>|%@`'~?".contains(first) || value == "---" || value == "..." {
                throw line.error("Unsupported YAML syntax. Use a double-quoted string if this is literal text.")
            }
            return value
        }
    }
}
