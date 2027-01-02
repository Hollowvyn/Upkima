import Foundation

/// An anchored stem pattern. Fields are nonempty and separated by literal text.
/// Keep the parsed form in the rule so scans never reparse a pattern per file.
public struct FilenamePattern: Codable, Equatable, Sendable {
    public let text: String
    public let fields: [String]
    private let literals: [[UInt8]]
    private let problem: String?

    public init(_ text: String) {
        self.text = text
        var names: [String] = []
        var parts: [[UInt8]] = []
        do {
            guard Engine.safeName(text) else { throw RuleError("Use a visible filename pattern of 1–255 bytes.") }
            var rest = text.precomposedStringWithCanonicalMapping[...]
            while let start = rest.firstIndex(of: "{") {
                let prefix = rest[..<start]
                guard !prefix.contains("}"), let end = rest[start...].firstIndex(of: "}") else {
                    throw RuleError("Pair every brace in the filename pattern.")
                }
                guard !prefix.isEmpty || names.isEmpty else { throw RuleError("Separate fields with literal text.") }
                let key = String(rest[rest.index(after: start)..<end])
                guard key.utf8.count <= 32, key.first?.isLetter == true,
                      key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }),
                      !names.contains(key), RenameField(rawValue: "{\(key)}") == nil, names.count < 8 else {
                    throw RuleError("Use up to 8 unique field names like {project} or {order_id}. Avoid built-in tokens.")
                }
                names.append(key)
                parts.append(Array(prefix.utf8))
                rest = rest[rest.index(after: end)...]
            }
            guard !names.isEmpty, !rest.contains("}") else { throw RuleError("Name a field in braces, such as {project}.") }
            parts.append(Array(rest.utf8))
            problem = nil
        } catch { problem = error.localizedDescription }
        fields = names
        literals = parts
    }

    public init(from decoder: Decoder) throws { self.init(try decoder.singleValueContainer().decode(String.self)) }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }

    func validate() throws {
        if let problem { throw RuleError(problem) }
    }

    /// Earliest and latest possible delimiters must agree. Two linear passes
    /// over bounded input avoid guessing a split or backtracking.
    public func captures(in filename: String) -> [String: String]? {
        guard problem == nil, filename.utf8.count <= 255, let first = literals.first, let last = literals.last else { return nil }
        let stem = (filename as NSString).deletingPathExtension.precomposedStringWithCanonicalMapping
        let bytes = Array(stem.utf8)
        let end = bytes.count - last.count
        guard first.count < end, bytes.starts(with: first), bytes[end...].elementsEqual(last) else { return nil }
        var start = first.count
        var splits: [Int] = []
        for literal in literals.dropFirst().dropLast() {
            let limit = end - literal.count
            guard start + 1 < limit, let split = ((start + 1)..<limit).first(where: { bytes[$0...].starts(with: literal) }) else { return nil }
            splits.append(split)
            start = split + literal.count
        }
        var cursor = end
        for index in splits.indices.reversed() {
            let literal = literals[index + 1]
            let split = splits[index]
            let latest = (split..<(cursor - literal.count)).reversed().first { bytes[$0...].starts(with: literal) }
            guard latest == split else { return nil }
            cursor = split
        }
        start = first.count
        var values = [String: String]()
        for (index, split) in (splits + [end]).enumerated() {
            let value = String(decoding: bytes[start..<split], as: UTF8.self)
            guard Engine.safeName(value) else { return nil }
            values[fields[index]] = value
            start = split + literals[index + 1].count
        }
        return values
    }

    var placeholders: [String: String] { Dictionary(uniqueKeysWithValues: fields.map { ($0, $0) }) }
}
