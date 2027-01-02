import Foundation

/// The configured search term is part of the rule. File text never leaves the reader.
public struct DocumentMatch: Codable, Equatable, Sendable {
    public var term: String
    public var negative: Bool
    public var fields: [InvoiceField]?
    package var allowNames: Bool?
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
        if let fields {
            guard !fields.isEmpty, Set(fields).count == fields.count,
                  rule.ignore != true, rule.trash != true, rule.datedArchive != true, rule.orderedActions == nil,
                  Set(rule.templateFields).count == rule.templateFields.count,
                  fields.allSatisfy({ field in
                      let token = "{\(field.rawValue)}"
                      return rule.renamePattern?.contains(token) == true ||
                          (rule.externalDestination == nil && rule.destination.contains(token))
                  }) else {
                throw RuleError("Use each approved invoice field once or more in a move or rename template. Give filename fields different names.")
            }
        }
        guard !rule.extensions.isEmpty, rule.extensions.allSatisfy({ Self.formats.contains($0.lowercased()) }),
              rule.keepNewest == nil, rule.captureKind == nil else {
            throw RuleError("For text matching, choose txt, md, csv or tsv without capture or keep-newest options.")
        }
    }
}
