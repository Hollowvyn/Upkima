extension Rule {
    /// The editor and the preview must agree on which rules get first refusal.
    public func place(in rules: inout [Rule]) {
        let position = rules.firstIndex { $0.id == id }
        if let position {
            rules[position] = self
        } else {
            rules.insert(self, at: ignore == true ? rules.startIndex : rules.endIndex)
        }
    }
}

public struct DraftPreview: Equatable, Sendable {
    public struct Match: Identifiable, Equatable, Sendable {
        public var id: String { name }
        public let name: String
        public let destination: String
        public let blockedReason: String?

        package init(name: String, destination: String, blockedReason: String?) {
            self.name = name
            self.destination = destination
            self.blockedReason = blockedReason
        }
    }

    public let checked: Int
    public let isComplete: Bool
    public let total: Int
    public let protectedCount: Int
    public let matches: [Match]
    public let protectionReason: String?

    public static let scanLimit = 500
    public static let displayLimit = 6

    package init(checked: Int, isComplete: Bool, total: Int, protectedCount: Int, matches: [Match],
                 protectionReason: String? = nil) {
        self.checked = checked
        self.isComplete = isComplete
        self.total = total
        self.protectedCount = protectedCount
        self.matches = matches
        self.protectionReason = protectionReason
    }
}
