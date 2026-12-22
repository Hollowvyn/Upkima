import Foundation
import Testing
@testable import RuleCore
@testable import MacFileSystem

struct RuleCatalogTests {
    @Test(arguments: RuleTemplate.allCases)
    func startersCreateFreshValidRules(_ item: RuleTemplate) throws {
        var existing = item.draft(existing: [])
        #expect(!item.title.isEmpty && !item.detail.isEmpty && !item.symbol.isEmpty)
        #expect(existing.name == item.title)
        existing.enabled = false
        existing.name = item.title.uppercased()
        existing.needsDestination = true
        var third = existing
        third.name = "\(item.title) 3"
        let next = item.draft(existing: [third, existing])
        try Engine.validate(next)
        #expect(next.name == "\(item.title) 2" && next.enabled)
        #expect(next.id != existing.id)
        #expect(next.externalDestination == nil && next.needsDestination == nil && next.trash == nil)
        #expect(item.draft(existing: [next, existing, third]).name == "\(item.title) 4")
    }

    @Test func catalogUsesLocalDestinationsAndDoesNotShareEdits() throws {
        let folder = WatchedFolder(path: "/unused")
        var edit = RuleTemplate.invoices.draft(existing: folder.rules)
        edit.destination = "Tax"
        edit.contains = "April"
        let another = RuleTemplate.invoices.draft(existing: folder.rules)
        #expect(another.destination == "Invoices" && another.contains == "invoice")
        #expect(another.extensions == ["pdf"] && another.id != edit.id)
        #expect(folder.rules.isEmpty && !folder.watching)
        let newest = RuleTemplate.keepNewest.draft(existing: [another])
        #expect(newest.keepNewest == 20 && newest.destination == "Archive")
        #expect(Set(RuleTemplate.allCases.map(\.id)).count == 6)
    }

    @Test func dateStartersUseModificationTimeAndRespectScope() throws {
        let files = FileManager.default
        let location = files.temporaryDirectory.appending(component: UUID().uuidString)
        try files.createDirectory(at: location, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: location) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let examples = ["setup.iso": 16, "driver.mpkg": 19, "trial.pkg": 12, "Screenshot-3.HEIC": 8,
                        "Screenshot-2.jpg": 6, "A Screenshot.png": 10, "Screenshot-3.pdf": 10, "notes": 35]
        for (name, age) in examples {
            let url = location.appending(component: name)
            try Data().write(to: url)
            let date = try #require(Calendar.current.date(byAdding: .day, value: -age, to: now))
            try files.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        var group = try WatchedFolder.selected(path: location.path)
        group.rules = [RuleTemplate.screenshots, .downloads, .cleanup].map { $0.draft(existing: []) }
        let planned = try Engine.preview(group, now: now)
        #expect(planned.map(\.displayDestination) == [
            "Screenshots/Screenshot-3.HEIC", "Installers/driver.mpkg", "Archive/notes", "Installers/setup.iso"
        ])
        #expect(try files.contentsOfDirectory(atPath: location.path).count == examples.count)
    }
}
