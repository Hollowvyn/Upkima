import Foundation

/// A starter describes defaults only. Rules created from it have their own
/// identifiers, destinations, and settings, even when two share a title.
public struct RuleTemplate: Sendable, Identifiable, Equatable, CaseIterable {
    public let id: String
    public let title: String
    public let detail: String
    public let symbol: String

    private enum Action: Equatable {
        case file(String)
        case retain(Int, archive: String)
        case protect
    }

    private let action: Action
    private let types: [String]
    private let text: String
    private let startsWith: Bool
    private let minimumAge: Int?

    private init(_ id: String, _ title: String, _ detail: String, icon: String,
                 action: Action, types: [String] = [], text: String = "",
                 startsWith: Bool = false, days: Int? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        symbol = icon
        self.action = action
        self.types = types
        self.text = text
        self.startsWith = startsWith
        minimumAge = days
    }

    public static let cleanup = Self(
        "cleanup", "Archive old files", "Archive files that haven’t changed in 30 days.",
        icon: "archivebox", action: .file("Archive"), days: 30)
    public static let keepNewest = Self(
        "keepNewest", "Keep the newest files", "Leave the newest 20 files here and archive the rest.",
        icon: "clock", action: .retain(20, archive: "Archive"))
    public static let downloads = Self(
        "downloads", "Archive installers", "File installers and disk images after 14 days.",
        icon: "shippingbox", action: .file("Installers"),
        types: ["dmg", "pkg", "mpkg", "iso", "img", "sparseimage"], days: 14)
    public static let screenshots = Self(
        "screenshots", "Archive screenshots", "File images starting with “Screenshot” after a week.",
        icon: "camera.viewfinder", action: .file("Screenshots"),
        types: ["png", "jpg", "jpeg", "heic", "tif", "tiff"], text: "Screenshot", startsWith: true, days: 7)
    public static let protect = Self(
        "protect", "Protect marked files", "Leave files starting with “Keep-” where they are.",
        icon: "shield", action: .protect, text: "Keep-", startsWith: true)
    public static let invoices = Self(
        "invoices", "File invoices", "Collect PDFs with “invoice” in their name in Invoices.",
        icon: "doc.text", action: .file("Invoices"), types: ["pdf"], text: "invoice")

    public static let allCases: [Self] = [.cleanup, .keepNewest, .downloads, .screenshots, .protect, .invoices]

    public func draft(existing: [Rule]) -> Rule {
        let names = Set(existing.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var rule = Rule(name: title, extensions: types, contains: text, destination: "")
        var number = 2
        while names.contains(rule.name.lowercased()) {
            rule.name = "\(title) \(number)"
            number += 1
        }

        switch action {
        case .file(let directory):
            rule.destination = directory
        case .protect:
            rule.ignore = true
        case .retain(let count, let directory):
            rule.keepNewest = count
            rule.destination = directory
        }

        if startsWith || minimumAge != nil {
            var filter = Conditions()
            if startsWith { filter.nameOperator = .startsWith }
            if let days = minimumAge {
                filter.days = String(days)
                filter.age = .older
            }
            rule.conditions = filter
        }
        return rule
    }
}
