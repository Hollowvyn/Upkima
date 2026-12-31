import Foundation
import Testing
@testable import MacFileSystem
@testable import RuleCore

@Suite struct LifecycleClockTests {
    private func ageRule(_ basis: Conditions.AgeBasis, days: Int = 60) -> Rule {
        var rule = Rule(name: "Age", extensions: ["pdf"], destination: "Archive")
        var conditions = Conditions()
        conditions.age = .older
        conditions.days = String(days)
        conditions.ageBasis = basis
        rule.conditions = conditions
        return rule
    }

    @Test func newArrivalOfOldDocumentKeepsItsFullWindowAcrossRename() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appending(component: "old.pdf")
        try Data("Synthetic PDF".utf8).write(to: file)
        try manager.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -1000 * 86400)], ofItemAtPath: file.path)
        var folder = try WatchedFolder.selected(path: root.path)
        folder.rules = [ageRule(.arrival)]
        let added = try #require(Directory(root.path).arrivalDate("old.pdf"))
        let now = Date()
        #expect(try Engine.preview(folder, now: now).isEmpty)
        let renamed = root.appending(component: "renamed.pdf")
        try manager.moveItem(at: file, to: renamed)
        #expect(try Directory(root.path).arrivalDate("renamed.pdf") == added)
        let boundary = try #require(Calendar.current.date(byAdding: .day, value: 60, to: added))
        #expect(try Engine.preview(folder, now: boundary).isEmpty)
        let plans = try Engine.preview(folder, now: boundary.addingTimeInterval(1))
        #expect(plans.map(\.source.lastPathComponent) == ["renamed.pdf"])
        folder.rules = [ageRule(.modified)]
        #expect(try Engine.preview(folder, now: now).count == 1)
    }

    @Test func missingArrivalDoesNotFallThroughToDestructiveAlternative() throws {
        let tick = FileTimestamp(seconds: 100, nanoseconds: 0)
        let original = Snapshot(identity: Identity(device: 1, inode: 1), size: 12, birth: tick, modified: tick, changed: tick)
        let file = Engine.Candidate(name: "old.pdf", ext: "pdf", original: original, first: 0)
        var fallback = Rule(name: "Trash", extensions: ["pdf"], destination: "")
        fallback.trash = true
        var unmatched: [UnmatchedFile] = []
        let candidates = try Engine.match([file], rules: [ageRule(.arrival), fallback], ranked: false,
                                          only: nil, now: Date(), onProtected: nil, report: { unmatched.append($0) })
        #expect(candidates.winners.isEmpty)
        #expect(unmatched.first?.reason.contains("reliable local date") == true)
    }

    @Test(arguments: [Rule.CaptureKind.screenshot, .screenRecording])
    func captureRenameCollisionUndoAndAge(kind: Rule.CaptureKind) throws {
        let manager = FileManager.default
        let fixture = manager.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? manager.removeItem(at: fixture) }
        let root = fixture.appending(component: "Captures")
        let simulatedTrash = fixture.appending(component: "SimulatedTrash")
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        try manager.createDirectory(at: simulatedTrash, withIntermediateDirectories: true)
        let now = Date()
        let parts = Calendar(identifier: .gregorian).dateComponents(in: .current, from: now)
        let localDay = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
        let localTime = String(format: "%02d.%02d.%02d", parts.hour!, parts.minute!, parts.second!)
        let nativePrefix = kind == .screenshot ? "Screenshot " : "Screen Recording "
        let ext = kind == .screenshot ? "PNG" : "MOV"
        let name = nativePrefix + localDay + " at " + localTime + "." + ext
        let source = root.appending(component: name)
        try Data("Synthetic capture".utf8).write(to: source)
        let expected = kind.canonicalName(name, at: now)
        try Data("Existing capture".utf8).write(to: root.appending(component: expected))
        var folder = try WatchedFolder.selected(path: root.path)
        var rename = Rule(name: "Capture name", extensions: [], destination: "")
        rename.captureKind = kind
        rename.renameInPlace = true
        folder.rules = [rename]
        let plan = try #require(Engine.preview(folder).first)
        #expect(plan.destination.lastPathComponent == kind.canonicalName(name, at: now, collision: 2))
        #expect(manager.fileExists(atPath: source.path))
        let receipt = try Engine.perform(Engine.prepare(plan))
        #expect(receipt.canUndo)
        #expect(try Engine.preview(folder).isEmpty)
        try Engine.undo(receipt)
        #expect(manager.fileExists(atPath: source.path))

        let second = try #require(Engine.preview(folder).first)
        let renamed = try Engine.perform(Engine.prepare(second))
        #expect(renamed.canUndo)
        var expire = Rule(name: "Expire", extensions: [], destination: "")
        expire.captureKind = kind
        expire.trash = true
        var conditions = Conditions()
        conditions.ageBasis = .capture
        conditions.age = .older
        conditions.days = "30"
        expire.conditions = conditions
        folder.rules = [expire, rename]
        let bin = try Destination.selected(path: simulatedTrash.path)
        let future = try #require(Calendar.current.date(byAdding: .day, value: 31, to: now))
        let reviewed = try Engine.scan(folder, now: future, resolveTrash: { _ in bin })
        #expect(reviewed.contains { $0.source == second.destination && $0.trash })
        #expect(reviewed.allSatisfy { $0.trash && $0.destination.deletingLastPathComponent().path == bin.path })
    }

    @Test func unverifiedCaptureNameDoesNotAuthorizeRename() throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: root.appending(component: "Screenshot 2020-01-01 at 01.01.01.png"))
        var folder = try WatchedFolder.selected(path: root.path)
        var rename = Rule(name: "Capture", extensions: [], destination: "")
        rename.captureKind = .screenshot
        rename.renameInPlace = true
        folder.rules = [rename]
        let report = try Engine.review(folder)
        #expect(report.plans.isEmpty)
        #expect(report.unmatched.first?.reason.contains("reliable local date") == true)
    }
}
