import Foundation

/// One vocabulary for the editor, saved rules and renderer.
enum RenameField: String, Sendable {
    case name = "{name}"
    case fileExtension = "{extension}"
    case kind = "{kind}"
    case date = "{date_modified}"
    case year = "{year}"
    case month = "{month}"
    case day = "{day}"
    case hour = "{hour}"
    case minute = "{minute}"
    case quarter = "{quarter}"
}

public enum RenamePatternTokens {
    public struct Token: Sendable, Hashable {
        public let placeholder: String
        public let label: String
    }

    public struct Group: Sendable, Hashable {
        public let title: String
        public let tokens: [Token]

        fileprivate init(_ title: String, _ items: [(RenameField, String)]) {
            self.title = title
            self.tokens = items.map { Token(placeholder: $0.0.rawValue, label: $0.1) }
        }
    }

    public static let groups = [
        Group("File", [
            (.name, "Original name"),
            (.fileExtension, "Original extension"),
            (.kind, "File kind")
        ]),
        Group("Last modified", [
            (.date, "Date (YYYY-MM-DD)"),
            (.year, "Year"),
            (.month, "Month"),
            (.day, "Day"),
            (.hour, "Hour"),
            (.minute, "Minute"),
            (.quarter, "Quarter")
        ])
    ]

    static let placeholders = Set(groups.flatMap(\.tokens).map(\.placeholder))
    static let suffix = "." + RenameField.fileExtension.rawValue

    public static func inserting(_ token: String, into pattern: String) -> String {
        let original = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicit = original.hasSuffix(suffix)
        var base = explicit ? String(original.dropLast(suffix.count)) : original

        if token == RenameField.fileExtension.rawValue {
            if explicit { return original }
            if base.isEmpty { base = RenameField.name.rawValue }
            return base + (base.hasSuffix(".") ? token : suffix)
        }

        if let last = base.last, !last.isWhitespace, !"-_.".contains(last) {
            base.append("-")
        }
        return base + token + (explicit ? suffix : "")
    }
}
