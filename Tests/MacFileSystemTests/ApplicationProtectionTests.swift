import Foundation
import RuleCore
import Testing
@testable import MacFileSystem

@Suite struct ApplicationProtectionTests {
    private let files = FileManager.default

    private func withRoot(_ body: (URL) throws -> Void) throws {
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try body(root)
    }

    private func folder(at url: URL, rules: [Rule]) throws -> WatchedFolder {
        try files.createDirectory(at: url, withIntermediateDirectories: true)
        var folder = try WatchedFolder.selected(path: url.path)
        folder.rules = rules
        return folder
    }

    @Test(arguments: ["Library/Application Support/Example", "Library/Preferences", "Library/Containers/Example/Data",
                      "Library/Group Containers/Shared", "Library/Keychains", "Library/Application Support/MobileSync/Backup",
                      "Example.app/Contents/Resources", "Backups.backupdb/2026", "Library/Backups/Upkima",
                      "Library/Widgets/Example.wdgt/Contents", "Library/PreferencePanes/Example.prefPane/Contents",
                      "Library/Audio/Plug-Ins/Components/Example.component/Contents", "Library/QuickLook",
                      "Example.app/Contents/PlugIns/Helper.appex/Contents", "Library/Spotlight/Example.mdimporter"])
    func protectedRootNeverReturnsAMoveOrLooksUpTrash(_ relativePath: String) throws {
        try withRoot { root in
            let url = root.appending(path: relativePath)
            let watched = try folder(at: url, rules: [RuleTemplate.cleanup.draft(existing: [])])
            let original = url.appending(component: "settings.pdf")
            let bytes = Data("protected preferences".utf8)
            try bytes.write(to: original)
            try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -90 * 86_400)], ofItemAtPath: original.path)
            let review = try Engine.review(watched)
            #expect(review.plans.isEmpty)
            let reason = try #require(review.unmatched.first(where: { $0.name == original.lastPathComponent })?.reason)
            #expect(reason.contains("Protected"))
            var trashLookups = 0
            #expect(try Engine.scan(watched, resolveTrash: { _ in
                trashLookups += 1
                throw RuleError("Unexpected Trash lookup")
            }).isEmpty)
            #expect(trashLookups == 0)
            let draft = try DraftPreview.scan(folder: watched, rule: watched.rules[0])
            #expect(draft.protectionReason == reason && draft.matches.isEmpty)
            #expect(try Data(contentsOf: original) == bytes)
        }
    }

    @Test func ordinaryFolderReportsProtectedBundlesComponentsAndKeychainWithoutBlockingOtherFiles() throws {
        try withRoot { root in
            let inbox = root.appending(component: "Inbox")
            let watched = try folder(at: inbox, rules: [Rule(name: "All files", extensions: ["app", "wdgt", "prefpane", "txt", "keychain-db"], destination: "Filed")])
            let bundle = inbox.appending(path: "Example.app/Contents")
            try files.createDirectory(at: bundle, withIntermediateDirectories: true)
            try Data([1]).write(to: bundle.appending(component: "Info.plist"))
            let keychain = inbox.appending(component: "backup.keychain-db")
            try Data([2]).write(to: keychain)
            let widget = inbox.appending(path: "Example.wdgt/Contents")
            let pane = inbox.appending(path: "Example.prefPane/Contents")
            try files.createDirectory(at: widget, withIntermediateDirectories: true)
            try files.createDirectory(at: pane, withIntermediateDirectories: true)
            try Data([4]).write(to: widget.appending(component: "Info.plist"))
            try Data([5]).write(to: pane.appending(component: "Info.plist"))
            let note = inbox.appending(component: "Example.app-notes.txt")
            try Data([3]).write(to: note)
            let report = try Engine.review(watched)
            let reasons = Dictionary(uniqueKeysWithValues: report.unmatched.map { ($0.name, $0.reason) })
            #expect(reasons["Example.app"]?.contains("Protected application bundle") == true)
            #expect(reasons["backup.keychain-db"]?.contains("Protected credentials") == true)
            #expect(reasons["Example.wdgt"]?.contains("Protected application component") == true)
            #expect(reasons["Example.prefPane"]?.contains("Protected application component") == true)
            let move = try #require(report.plans.first)
            #expect(report.plans.map(\.source) == [note])
            #expect(move.blockedReason == nil)
            _ = try Engine.perform(Engine.prepare(move))
            #expect(try Data(contentsOf: move.destination) == Data([3]))
            #expect(try Data(contentsOf: bundle.appending(component: "Info.plist")) == Data([1]))
            #expect(try Data(contentsOf: keychain) == Data([2]))
            #expect(try Data(contentsOf: widget.appending(component: "Info.plist")) == Data([4]))
            #expect(try Data(contentsOf: pane.appending(component: "Info.plist")) == Data([5]))
        }
    }

    @Test func protectedDestinationNeverReceivesAFileOrCreatesABundle() throws {
        try withRoot { root in
            let inbox = root.appending(component: "Inbox")
            var watched = try folder(at: inbox, rules: [Rule(name: "File", extensions: ["txt"], destination: "Made.app")])
            let source = inbox.appending(component: "note.txt")
            try Data([7]).write(to: source)
            let blocked = try #require(Engine.preview(watched).first)
            #expect(blocked.blockedReason?.contains("Protected application bundle") == true)
            #expect(throws: RuleError.self) { try Engine.prepare(blocked) }
            #expect(!files.fileExists(atPath: inbox.appending(component: "Made.app").path))

            watched.rules[0].destination = "Made.prefPane"
            let component = try #require(Engine.preview(watched).first)
            #expect(component.blockedReason?.contains("Protected application component") == true)
            #expect(throws: RuleError.self) { try Engine.prepare(component) }
            #expect(!files.fileExists(atPath: inbox.appending(component: "Made.prefPane").path))

            let support = root.appending(path: "Library/Application Support/Example")
            try files.createDirectory(at: support, withIntermediateDirectories: true)
            watched.rules[0].externalDestination = try Destination.selected(path: support.path)
            let external = try #require(Engine.preview(watched).first)
            #expect(external.blockedReason?.contains("Protected application data") == true)
            #expect(throws: RuleError.self) { try Engine.prepare(external) }
            #expect(try files.contentsOfDirectory(atPath: support.path).isEmpty)
            #expect(try Data(contentsOf: source) == Data([7]))
        }
    }

    @Test func repositoryCreatedAfterPreviewOrPreparationBlocksMoveAndUndo() throws {
        try withRoot { root in
            let inbox = root.appending(component: "Inbox")
            let watched = try folder(at: inbox, rules: [Rule(name: "File", extensions: ["txt"], destination: "Filed")])
            let source = inbox.appending(component: "note.txt")
            let marker = root.appending(component: ".git")
            try Data([9]).write(to: source)
            let plan = try #require(Engine.preview(watched).first)

            // Git worktrees use a regular .git file. Do not read its contents.
            try Data("gitdir: somewhere".utf8).write(to: marker)
            let review = try Engine.review(watched)
            #expect(review.plans.isEmpty)
            #expect(review.unmatched.first?.reason.contains("Protected source repository") == true)
            #expect(throws: RuleError.self) { try Engine.prepare(plan) }
            try files.removeItem(at: marker)

            let prepared = try Engine.prepare(plan)
            try files.createDirectory(at: marker, withIntermediateDirectories: false)
            #expect(throws: RuleError.self) { try Engine.perform(prepared) }
            #expect(try Data(contentsOf: source) == Data([9]))
            #expect(!files.fileExists(atPath: plan.destination.path))
            try files.removeItem(at: marker)

            let receipt = try Engine.perform(prepared)
            try files.createDirectory(at: marker, withIntermediateDirectories: false)
            // Recovery observes a committed move without replaying it.
            #expect(try Engine.recover(prepared) != nil)
            #expect(throws: RuleError.self) { try Engine.undo(receipt) }
            #expect(try Data(contentsOf: plan.destination) == Data([9]))
            try files.removeItem(at: marker)
            try Engine.undo(receipt)
            #expect(try Data(contentsOf: source) == Data([9]))
        }
    }

    @Test func protectedPathMatchingUsesComponentsAndNormalizesCase() throws {
        try withRoot { root in
            for relative in ["LiBrArY/Preferences/Example", "Old.APP/Contents", "Library/Application Support/MobileSync/Backup/Device"] {
                #expect(ruleLocationProtectionReason(root.appending(path: relative).path) != nil)
            }
            for relative in ["Library Exports/Preferences", "Old.app-notes/Contents", "Library/CloudStorage/Ordinary Documents",
                             "Library/Widgets Export/Notes", "Library/Audio/Samples", "Widget.wdgt.zip", "PreferencePane.prefPane Notes"] {
                #expect(ruleLocationProtectionReason(root.appending(path: relative).path) == nil)
            }
        }
    }

    @Test func outerComponentBoundaryAndSystemLocationHavePriorityOverEmbeddedHelpers() throws {
        try withRoot { root in
            let embedded = root.appending(path: "Editor.app/Contents/PlugIns/Widget.appex/Contents")
            #expect(ruleLocationProtectionReason(embedded.path)?.contains("Protected application bundle") == true)
            let helper = root.appending(path: "LiBrArY/PreferencePanes/Legacy.PREFpane/Contents/Helper.app/Contents")
            #expect(ruleLocationProtectionReason(helper.path)?.contains("Protected application component") == true)
            let plugin = root.appending(path: "Library/Audio/Plug-Ins/VST3/Synth.vst3/Contents")
            #expect(ruleLocationProtectionReason(plugin.path)?.contains("Protected application component") == true)
        }
        #expect(ruleLocationProtectionReason("/Library/PreferencePanes/System.prefPane/Contents")?.contains("Protected system-managed") == true)
    }

    @Test func legacyPlanAndReceiptCannotMoveOrUndoInsideAComponentPackage() throws {
        try withRoot { root in
            let location = root.appending(path: "Library/Widgets/Clock.wdgt/Contents")
            let filed = location.appending(component: "Filed", directoryHint: .isDirectory)
            try files.createDirectory(at: filed, withIntermediateDirectories: true)
            let source = location.appending(component: "Settings.txt")
            let destination = filed.appending(component: source.lastPathComponent)
            let bytes = Data("widget settings".utf8)
            try bytes.write(to: source)
            let originalDirectory = try Directory(location.path)
            let destinationDirectory = try Directory(parent: originalDirectory, child: "Filed")
            let observedSource = try originalDirectory.readyFile(source.lastPathComponent)
            let original = try #require(observedSource)
            // Model an old plan/receipt created before component protections
            // existed. The normal planner would never produce either today.
            let stalePlan = Plan(folderID: UUID(), ruleID: UUID(), ruleName: "Old rule", source: source,
                                 destination: destination, trash: false, externalDestination: nil,
                                 root: originalDirectory.identity, original: original)
            let prepared = MoveReceipt(rootPath: location.path, source: source.lastPathComponent, folder: "Filed",
                                       target: destination.lastPathComponent, isExternal: false, original: original,
                                       rootID: originalDirectory.identity, destinationID: destinationDirectory.identity,
                                       rootStamp: originalDirectory.stamp, destinationStamp: destinationDirectory.stamp,
                                       retainedCount: nil, retained: [:])
            #expect(throws: RuleError.self) { try Engine.prepare(stalePlan) }
            #expect(throws: RuleError.self) { try Engine.perform(prepared) }
            #expect(try Data(contentsOf: source) == bytes)
            #expect(!files.fileExists(atPath: destination.path))

            // Simulate a committed move performed by the older app. Recovery
            // may observe it, but must never replay it or allow Undo to modify
            // files inside a component now recognized as protected.
            try files.moveItem(at: source, to: destination)
            let recoveredMove = try Engine.recover(prepared)
            let recovered = try #require(recoveredMove)
            #expect(recovered.canUndo)
            #expect(throws: RuleError.self) { try Engine.undo(recovered) }
            #expect(!files.fileExists(atPath: source.path))
            #expect(try Data(contentsOf: destination) == bytes)
        }
    }

    @Test func customProtectionBlocksExistingPlansAndUndoAtTheMutationBoundary() throws {
        try withRoot { root in
            let inbox = root.appending(component: "Documents")
            let watched = try folder(at: inbox, rules: [Rule(name: "File", extensions: ["txt"], destination: "Filed")])
            let source = inbox.appending(component: "note.txt")
            try Data([14]).write(to: source)
            let plan = try #require(Engine.preview(watched).first)
            let chosen = [inbox.path.uppercased()]
            let review = try Engine.review(watched, userProtectedDirectories: chosen)
            #expect(review.plans.isEmpty)
            #expect(review.unmatched.first?.reason.contains("Protected by your settings") == true)
            #expect(throws: RuleError.self) { try Engine.prepare(plan, userProtectedDirectories: chosen) }
            #expect(!files.fileExists(atPath: inbox.appending(component: "Filed").path))

            let prepared = try Engine.prepare(plan)
            #expect(throws: RuleError.self) { try Engine.perform(prepared, userProtectedDirectories: chosen) }
            #expect(try Data(contentsOf: source) == Data([14]))
            let moved = try Engine.perform(prepared)
            #expect(throws: RuleError.self) { try Engine.undo(moved, userProtectedDirectories: chosen) }
            #expect(try Data(contentsOf: plan.destination) == Data([14]))
            try Engine.undo(moved)
            #expect(try Data(contentsOf: source) == Data([14]))

            let similar = root.appending(component: "Documents Export")
            let independent = try folder(at: similar, rules: watched.rules)
            try Data().write(to: similar.appending(component: "export.txt"))
            #expect(try Engine.preview(independent, userProtectedDirectories: chosen).count == 1)
        }
    }

    @Test func protectedDestinationAndSystemAliasesUseComponentBoundaries() throws {
        try withRoot { root in
            let inbox = root.appending(component: "Inbox")
            let watched = try folder(at: inbox, rules: [Rule(name: "File", extensions: ["txt"], destination: "Filed")])
            try Data([7]).write(to: inbox.appending(component: "note.txt"))
            let protected = [inbox.appending(component: "Filed").path]
            let plan = try #require(Engine.preview(watched, userProtectedDirectories: protected).first)
            #expect(plan.blockedReason?.contains("Protected by your settings") == true)
            #expect(!files.fileExists(atPath: protected[0]))
            let live = try #require(Engine.preview(watched).first)
            #expect(throws: RuleError.self) { try Engine.prepare(live, userProtectedDirectories: protected) }
            #expect(!files.fileExists(atPath: protected[0]))
        }
        #expect(ruleLocationProtectionReason("/private/tmp/Important", userProtectedDirectories: ["/tmp/Important"])?.contains("Protected by your settings") == true)
        #expect(ruleLocationProtectionReason("/System/Volumes/Data/Users/fixture/Documents", userProtectedDirectories: ["/Users/fixture/Documents"])?.contains("Protected by your settings") == true)
    }
}
