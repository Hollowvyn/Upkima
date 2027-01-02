import Foundation

/// The configured search term is part of the rule. File text never leaves the reader.
public struct DocumentMatch: Codable, Equatable, Sendable {
    public var term: String
    public var negative: Bool
    package var approval: FolderStamp?
    package static let formats: Set<String> = ["txt", "md", "csv", "tsv"]
    package static let limit: Int64 = 262_144

    public init(term: String = "", negative: Bool = false) {
        self.term = term
        self.negative = negative
    }

    package func validate(for rule: Rule) throws {
        guard !term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, term.utf8.count <= 256,
              term.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw RuleError("Use a short search phrase on one line.")
        }
        guard !rule.extensions.isEmpty, rule.extensions.allSatisfy({ Self.formats.contains($0.lowercased()) }),
              rule.keepNewest == nil, rule.captureKind == nil else {
            throw RuleError("For text matching, choose txt, md, csv or tsv without capture or keep-newest options.")
        }
    }
}
