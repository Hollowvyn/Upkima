import Foundation

public enum InvoiceField: String, Codable, CaseIterable, Sendable {
    case number = "invoice_number"
    case date = "invoice_date"

    package var label: String {
        switch self {
        case .number: "Invoice number"
        case .date: "Invoice date"
        }
    }
    package var example: String { self == .number ? "INV-104" : "2026-04-15" }

    private func valid(_ value: String) -> Bool {
        switch self {
        case .number:
            return (1...64).contains(value.utf8.count) && value.first.map({ $0.isLetter || $0.isNumber }) == true &&
                value.utf8.contains(where: { (48...57).contains($0) }) &&
                value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
                    (97...122).contains($0) || $0 == 45 || $0 == 95 }
        case .date:
            let parts = value.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.map(\.count) == [4, 2, 2], value.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) }),
                  let y = Int(parts[0]), (1...9999).contains(y), let m = Int(parts[1]), let d = Int(parts[2]) else { return false }
            let calendar = Calendar(identifier: .gregorian)
            return DateComponents(year: y, month: m, day: d).isValidDate(in: calendar)
        }
    }

    /// Only whole, uniquely labelled lines can supply output values.
    package static func extract(_ fields: [Self], from text: String) -> [String: String]? {
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            guard let field = fields.first(where: { $0.label.caseInsensitiveCompare(key) == .orderedSame }) else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard values[field.rawValue] == nil, field.valid(value) else { return nil }
            values[field.rawValue] = value
        }
        return values.count == fields.count ? values : nil
    }
}

extension Rule {
    package var templateFields: [String] {
        (filenamePattern?.fields ?? []) + (documentMatch?.fields ?? []).map(\.rawValue)
    }

    package var fieldExamples: [String: String] {
        var result = filenamePattern?.placeholders ?? [:]
        for field in documentMatch?.fields ?? [] { result[field.rawValue] = field.example }
        return result
    }
}
