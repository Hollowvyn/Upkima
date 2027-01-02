import Foundation

public struct DateFolders: Codable, Equatable, Sendable {
    public enum Source: String, CaseIterable, Codable, Sendable {
        case modified = "Modified", created = "Created", arrival = "Added to folder", capture = "Captured"
    }
    public enum Layout: String, CaseIterable, Codable, Sendable {
        case year = "YYYY", month = "YYYY/MM", day = "YYYY/MM/DD"
    }
    public var source: Source = .modified
    public var layout: Layout = .month

    public init(source: Source = .modified, layout: Layout = .month) {
        self.source = source
        self.layout = layout
    }

    package func components(for rule: Rule, name: String, file: Snapshot, now: Date, zone: TimeZone = .current) throws -> [String] {
        let evidence: Date?
        switch source {
        case .modified: evidence = file.modificationDate
        case .created: evidence = file.birth.seconds > 0 ? file.creationDate : nil
        case .arrival: evidence = rule.clock(.arrival, for: name, file: file, now: now)
        case .capture: evidence = rule.clock(.capture, for: name, file: file, now: now)
        }
        guard let date = evidence, date <= now else { throw RuleError("No reliable \(source.rawValue.lowercased()) date. Review this file manually.") }
        let parts = Calendar(identifier: .gregorian).dateComponents(in: zone, from: date)
        guard let year = parts.year, (1...9999).contains(year), let month = parts.month, let day = parts.day else {
            throw RuleError("This date cannot be used as a folder name.")
        }
        var result = [String(format: "%04d", year)]
        if layout != .year { result.append(String(format: "%02d", month)) }
        if layout == .day { result.append(String(format: "%02d", day)) }
        return result
    }
}

/// Only an existing prefix can have stamps in Preview. A receipt pins every level.
package struct DateRoute: Codable, Equatable, Sendable {
    package let base: Destination?
    package let names: [String]
    package var stamps: [FolderStamp] = []

    package init(base: Destination?, names: [String]) {
        self.base = base
        self.names = names
    }

    package var path: String { ([base?.path].compactMap { $0 } + names).joined(separator: "/") }
}
