import Foundation
import RuleCore
import Testing
@testable import MacFileSystem

struct DateFolderTests {
    private let files = FileManager.default

    private func sample(_ body: (URL, WatchedFolder, URL) throws -> Void) throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let inbox = root.appending(component: "Inbox")
        try files.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let document = inbox.appending(component: "invoice.pdf")
        try Data([4]).write(to: document)
        let stamp = try #require(ISO8601DateFormatter().date(from: "2025-12-14T12:00:00Z"))
        try files.setAttributes([.modificationDate: stamp], ofItemAtPath: document.path)
        var folder = try WatchedFolder.selected(path: inbox.path)
        folder.rules = [Rule(name: "Monthly", extensions: ["pdf"], destination: "Receipts")]
        folder.rules[0].dateFolders = DateFolders()
        try body(root, folder, inbox.appending(component: "Receipts"))
    }

    @Test func previewThenApplyAndUndoPinEveryLevel() throws {
        try sample { _, folder, receipts in
            let plan = try #require(try Engine.preview(folder).first)
            #expect(plan.displayDestination == "Receipts/2025/12/invoice.pdf")
            #expect(!files.fileExists(atPath: receipts.path))
            let receipt = try Engine.prepare(plan, in: folder)
            let persisted = try JSONDecoder().decode(MoveReceipt.self, from: JSONEncoder().encode(receipt))
            #expect(persisted.dateRoute?.stamps.count == 3 && persisted.datedArchiveBase == nil)
            let moved = try Engine.perform(persisted)
            #expect(try Data(contentsOf: plan.destination) == Data([4]))
            #expect(try Engine.recover(persisted)?.result == moved.result)
            try Engine.undo(moved)
            #expect(try Data(contentsOf: plan.source) == Data([4]))
            let existing = try #require(try Engine.preview(folder).first)
            #expect(existing.dateRoute?.stamps.count == 3)
            let year = receipts.appending(component: "2025")
            try files.moveItem(at: year, to: receipts.appending(component: "previous"))
            try files.createDirectory(at: year, withIntermediateDirectories: false)
            #expect(throws: RuleError.self) { try Engine.prepare(existing, in: folder) }
            #expect(!files.fileExists(atPath: year.appending(component: "12").path))
            var config = Configuration()
            config.folders = [folder]
            try config.validateRoutes(protectedPath: "/Unrelated")
            #expect(throws: RuleError.self) { try config.validateRoutes(protectedPath: year.path) }
            let decoded = try Backup.decode(Backup(config).encoded())
            var portable = config
            portable.folders[0].selection = nil
            #expect(decoded.configuration == portable && decoded.version == 10)
            #expect(try PolicyDocument.decode(PolicyDocument(config).encode()).configuration.folders[0].rules == folder.rules)
        }
    }

    @Test func protectedLocationsSymlinksConflictsAndReplacementsStayUntouched() throws {
        try sample { root, folder, receipts in
            let year = receipts.appending(component: "2025")
            let month = year.appending(component: "12")
            let protected = try #require(try Engine.preview(folder, userProtectedDirectories: [year.path]).first)
            #expect(protected.blockedReason != nil)
            #expect(!files.fileExists(atPath: receipts.path))
            try files.createDirectory(at: receipts, withIntermediateDirectories: false)
            let elsewhere = root.appending(component: "Elsewhere")
            try files.createDirectory(at: elsewhere, withIntermediateDirectories: false)
            try files.createSymbolicLink(at: year, withDestinationURL: elsewhere)
            #expect(try Engine.preview(folder).first?.blockedReason != nil)
            try files.removeItem(at: year)
            try Data([2]).write(to: year)
            #expect(try Engine.preview(folder).first?.blockedReason != nil)
            try files.removeItem(at: year)
            let plan = try #require(try Engine.preview(folder).first)
            let receipt = try Engine.prepare(plan, in: folder)
            try files.moveItem(at: month, to: year.appending(component: "prior"))
            try files.createDirectory(at: month, withIntermediateDirectories: false)
            #expect(throws: RuleError.self) { try Engine.perform(receipt) }
            #expect(try Data(contentsOf: plan.source) == Data([4]))
            #expect(try files.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
            try Data([8]).write(to: plan.destination)
            #expect(try Engine.preview(folder).first?.blockedReason != nil)
        }
    }

    @Test func externalSelectionAndMissingMetadata() throws {
        try sample { root, original, _ in
            let external = root.appending(component: "Selected")
            try files.createDirectory(at: external, withIntermediateDirectories: false)
            var folder = original
            folder.rules[0].destination = ""
            folder.rules[0].externalDestination = try Destination.selected(path: external.path)
            let plan = try #require(try Engine.preview(folder).first)
            #expect(plan.displayDestination.hasSuffix("/Selected/2025/12/invoice.pdf"))
            let moved = try Engine.perform(Engine.prepare(plan, in: folder))
            try Engine.undo(moved)
            try files.moveItem(at: external, to: root.appending(component: "Old"))
            try files.createDirectory(at: external, withIntermediateDirectories: false)
            #expect(throws: RuleError.self) { try Engine.prepare(plan, in: folder) }
            var noDate = plan.original
            noDate.arrivalDate = nil
            let arrival = DateFolders(source: .arrival)
            #expect(throws: RuleError.self) {
                try arrival.components(for: folder.rules[0], name: "invoice.pdf", file: noDate, now: Date())
            }
            folder.rules[0].dateFolders = DateFolders(source: .capture)
            #expect(throws: RuleError.self) { try Engine.validate(folder.rules[0]) }
        }
    }

    @Test func localCalendarCrossesYearAndMonthBoundaries() throws {
        let stamp = FileTimestamp(seconds: 1_767_227_400, nanoseconds: 0)
        let file = Snapshot(identity: Identity(device: 1, inode: 2), size: 1, birth: stamp, modified: stamp, changed: stamp)
        let rule = Rule(name: "Monthly", extensions: ["pdf"], destination: "Receipts")
        let layout = DateFolders(source: .created, layout: .day)
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        let west = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let now = file.creationDate.addingTimeInterval(1)
        #expect(try layout.components(for: rule, name: "a.pdf", file: file, now: now, zone: utc) == ["2026", "01", "01"])
        #expect(try layout.components(for: rule, name: "a.pdf", file: file, now: now, zone: west) == ["2025", "12", "31"])
    }
}
