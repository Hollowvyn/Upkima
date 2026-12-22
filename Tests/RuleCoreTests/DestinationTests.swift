import Foundation
import Testing
@testable import RuleCore
@testable import MacFileSystem

@Suite struct DestinationTests {
    private func withInbox(_ test: (URL, WatchedFolder, URL) throws -> Void) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(component: UUID().uuidString)
        let inbox = root.appending(component: "Inbox")
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = inbox.appending(component: "Statement.pdf")
        try Data("only copy".utf8).write(to: source)
        var folder = try WatchedFolder.selected(path: inbox.path)
        folder.rules = [Rule(name: "Statements", extensions: ["pdf"], destination: "Filed")]
        try test(root, folder, source)
    }

    @Test func crossVolumePreviewRefusesTheMoveBeforeAnyWrite() throws {
        // macOS mounts devfs on /dev. Open the directory only to check its
        // identity. Never call perform or create any entry on that volume.
        try withInbox { _, original, source in
            var folder = original
            let destination = try Destination.selected(path: "/dev")
            let inbox = try Directory(folder.path)
            let dev = try Directory(destination.path)
            try #require(inbox.identity.device != dev.identity.device)
            folder.rules[0].externalDestination = destination
            let plan = try #require(try Engine.preview(folder).first)
            let reason = try #require(plan.blockedReason)
            #expect(reason.contains("same volume"))
            #expect(throws: RuleError.self) { try Engine.prepare(plan) }
            #expect(try Data(contentsOf: source) == Data("only copy".utf8))
        }
    }

    @Test func externalRouteCannotFeedAnyWatcherEvenThroughAnotherPath() throws {
        try withInbox { root, original, _ in
            let archive = root.appending(component: "Archive")
            try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: false)
            let destination = try Destination.selected(path: archive.path)
            var folder = original
            folder.rules[0].externalDestination = destination
            let protected = root.appending(component: "App Data").path
            var config = Configuration()
            config.folders = [folder]
            try config.validateRoutes(protectedPath: protected)
            config.folders.append(try WatchedFolder.selected(path: archive.path))
            #expect(throws: RuleError.self) { try config.validateRoutes(protectedPath: protected) }

            // Model a second name for the same selected directory. Checking
            // path strings alone would allow a route back into a watch.
            config.folders[1].path = root.appending(component: "Alias").path
            #expect(throws: RuleError.self) { try config.validateRoutes(protectedPath: protected) }
            config.folders[0].rules[0].enabled = false
            try config.validateRoutes(protectedPath: protected)
        }
    }

    @Test func directChildIsAllowedUnlessItIsAlsoAWatchedRoot() throws {
        try withInbox { root, folder, _ in
            let protected = root.appending(component: "App Data").path
            var config = Configuration()
            config.folders = [folder]
            try config.validateRoutes(protectedPath: protected)
            config.folders.append(WatchedFolder(path: folder.path + "/filed"))
            #expect(throws: RuleError.self) { try config.validateRoutes(protectedPath: protected) }
        }
    }

    @Test func appDataAndItsDescendantsAreProtectedButSimilarNamesAreAllowed() throws {
        try withInbox { root, original, _ in
            let protected = root.appending(component: "App Data")
            let child = protected.appending(component: "History")
            let sibling = root.appending(component: "App Data Exports")
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: false)
            var config = Configuration()
            config.folders = [original]
            for url in [protected, child] {
                config.folders[0].rules[0].externalDestination = try Destination.selected(path: url.path)
                #expect(throws: RuleError.self) { try config.validateRoutes(protectedPath: protected.path) }
            }
            #expect(throws: RuleError.self) { try config.validateRoutes(protectedPath: protected.path.uppercased()) }
            config.folders[0].rules[0].externalDestination = try Destination.selected(path: sibling.path)
            try config.validateRoutes(protectedPath: protected.path)
        }
    }

    @Test func importedLiveDestinationCannotBeReenabledUntilReselected() throws {
        try withInbox { root, original, source in
            let old = root.appending(component: "Old")
            let chosen = root.appending(component: "Chosen")
            let fm = FileManager.default
            try fm.createDirectory(at: old, withIntermediateDirectories: false)
            try fm.createDirectory(at: chosen, withIntermediateDirectories: false)
            var config = Configuration()
            config.folders = [original]
            config.folders[0].rules[0].externalDestination = try Destination.selected(path: old.path)
            let backup = try Backup.decode(Backup(config).encoded())
            var imported = original
            imported.rules = backup.rules(forIndex: 0)
            let restored = try #require(imported.rules.first)
            #expect(restored.id != original.rules[0].id)
            #expect(!restored.enabled)
            #expect(restored.needsDestination == true)
            #expect(restored.externalDestination == nil)
            #expect(try Engine.preview(imported).isEmpty)

            // Re-enabling alone must not fall back to the old child label.
            imported.rules[0].enabled = true
            #expect(throws: RuleError.self) { try Engine.preview(imported) }
            imported.rules[0].externalDestination = try Destination.selected(path: chosen.path)
            imported.rules[0].needsDestination = nil
            let plan = try #require(try Engine.preview(imported).first)
            #expect(plan.displayDestination == chosen.appending(component: source.lastPathComponent).path)
            let receipt = try Engine.perform(Engine.prepare(plan))
            #expect(try Data(contentsOf: plan.destination) == Data("only copy".utf8))
            #expect(try fm.contentsOfDirectory(atPath: old.path).isEmpty)
            #expect(!fm.fileExists(atPath: original.path + "/Filed"))
            try Engine.undo(receipt)
            #expect(try Data(contentsOf: source) == Data("only copy".utf8))
        }
    }

    @Test func importingAChildRuleKeepsItsRelativeDestination() throws {
        try withInbox { _, original, _ in
            var config = Configuration()
            config.folders = [original]
            let backup = try Backup.decode(Backup(config).encoded())
            var folder = original
            folder.rules = backup.rules(forIndex: 0)
            let rule = try #require(folder.rules.first)
            #expect(!rule.enabled)
            #expect(rule.externalDestination == nil)
            #expect(rule.needsDestination != true)
            folder.rules[0].enabled = true
            #expect(try Engine.preview(folder).first?.displayDestination == "Filed/Statement.pdf")
        }
    }
}
