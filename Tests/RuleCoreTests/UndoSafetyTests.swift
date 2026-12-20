// Forel - A native macOS file-automation app
// Copyright (C) 2026  Lab421
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

// Modified for Folder Rules, 2026-12-19. Exercise the Forel move-undo cases
// using actual journal receipts, plus race, collision and recovery tests.

import Foundation
import Testing
@testable import RuleCore

private struct Scenario {
    let root: URL
    var inbox: URL { root.appending(component: "Inbox") }
    var source: URL { inbox.appending(component: "Résumé #1.pdf") }
    var archive: URL { inbox.appending(component: "Receipts") }
    var moved: URL { archive.appending(component: "Filed - " + source.lastPathComponent) }
    let bytes = Data("Test receipt".utf8)
    let fm = FileManager.default

    func prepare() throws -> MoveReceipt {
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        try bytes.write(to: source)
        var folder = try WatchedFolder.selected(path: inbox.path)
        folder.rules = [.init(name: "File PDFs", extensions: ["pdf"], destination: "Receipts", prefix: "Filed - ")]
        let plan = try #require(try Engine.preview(folder).first)
        let receipt = try Engine.prepare(plan)
        #expect(receipt.matches(folder))
        #expect(receipt.source == source.lastPathComponent)
        #expect(receipt.destination == "Receipts/" + moved.lastPathComponent)
        return receipt
    }

    func move() throws -> MoveReceipt {
        let receipt = try Engine.perform(prepare())
        #expect(receipt.canUndo)
        return receipt
    }

    func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
}

private func withScenario(_ test: (Scenario) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try test(Scenario(root: root))
}

private func roundTrip(_ receipt: MoveReceipt) throws -> MoveReceipt {
    try JSONDecoder().decode(MoveReceipt.self, from: JSONEncoder().encode(receipt))
}

@Suite struct UndoSafetyTests {
    @Test func safeMoveUndoIsAllowedAfterReload() throws {
        try withScenario { s in
            let prepared = try roundTrip(s.prepare())
            #expect(!prepared.canUndo)
            #expect(throws: (any Error).self) { try Engine.undo(prepared) }
            #expect(try Engine.recover(prepared) == nil)
            #expect(try Data(contentsOf: s.source) == s.bytes)
            #expect(!s.exists(s.moved))
            let completed = try roundTrip(Engine.perform(prepared))
            #expect(completed.canUndo)
            #expect(try !Engine.recoveredUndo(completed))
            #expect(try Engine.recover(prepared) == completed)
            #expect(throws: (any Error).self) { try Engine.perform(completed) }
            try Engine.undo(completed)
            #expect(try Engine.recoveredUndo(completed))
            #expect(try Data(contentsOf: s.source) == s.bytes)
            #expect(!s.exists(s.moved))
            #expect(throws: (any Error).self) { try Engine.undo(completed) }
        }
    }

    @Test func moveUndoBlockedWhenOriginalPathIsOccupied() throws {
        try withScenario { s in
            let receipt = try s.move()
            let other = Data("Another file".utf8)
            try other.write(to: s.source)
            #expect(throws: (any Error).self) { try Engine.undo(receipt) }
            #expect(throws: (any Error).self) { try Engine.recoveredUndo(receipt) }
            #expect(try Data(contentsOf: s.moved) == s.bytes)
            #expect(try Data(contentsOf: s.source) == other)
            try s.fm.removeItem(at: s.source)
            try Engine.undo(receipt)
            #expect(try Data(contentsOf: s.source) == s.bytes)
        }
    }

    @Test func moveUndoBlockedWhenResultFileIdentityChanged() throws {
        try withScenario { s in
            let receipt = try s.move()
            try s.bytes.write(to: s.moved, options: .atomic)
            #expect(throws: (any Error).self) { try Engine.undo(receipt) }
            #expect(throws: (any Error).self) { try Engine.recoveredUndo(receipt) }
            #expect(!s.exists(s.source))
            #expect(try Data(contentsOf: s.moved) == s.bytes)
        }
    }

    @Test func changedInPlaceOrMissingFilesAreNeverRestored() throws {
        try withScenario { s in
            let receipt = try s.move()
            let handle = try FileHandle(forWritingTo: s.moved)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data([1]))
            try handle.close()
            #expect(throws: (any Error).self) { try Engine.undo(receipt) }
            #expect(try Data(contentsOf: s.moved) == s.bytes + Data([1]))
            try s.fm.removeItem(at: s.moved)
            #expect(throws: (any Error).self) { try Engine.undo(receipt) }
            #expect(!s.exists(s.source))
        }
    }

    @Test func danglingLinkAtOriginalNameStillBlocksRestore() throws {
        try withScenario { s in
            let receipt = try s.move()
            try s.fm.createSymbolicLink(atPath: s.source.path, withDestinationPath: "missing")
            #expect(throws: (any Error).self) { try Engine.undo(receipt) }
            #expect(try s.fm.destinationOfSymbolicLink(atPath: s.source.path) == "missing")
            #expect(try Data(contentsOf: s.moved) == s.bytes)
        }
    }

    @Test func symbolicLinkOrMovedChildCannotRedirectUndo() throws {
        try withScenario { s in
            let receipt = try s.move()
            let replacement = s.root.appending(component: "Old")
            try s.fm.moveItem(at: s.archive, to: replacement)
            try s.fm.createSymbolicLink(at: s.archive, withDestinationURL: replacement)
            #expect(throws: (any Error).self) { try Engine.undo(receipt) }
            #expect(!s.exists(s.source))
            try s.fm.removeItem(at: s.archive)
            try s.fm.createDirectory(at: s.archive, withIntermediateDirectories: false)
            try s.fm.moveItem(at: replacement.appending(component: s.moved.lastPathComponent), to: s.moved)
            #expect(throws: (any Error).self) { try Engine.undo(receipt) }
            #expect(!s.exists(s.source))
            #expect(try Data(contentsOf: s.moved) == s.bytes)
        }
    }

    @Test func replacementRootRequiresNewAuthority() throws {
        try withScenario { s in
            let receipt = try s.move()
            let old = s.root.appending(component: "Old")
            try s.fm.moveItem(at: s.inbox, to: old)
            try s.fm.createDirectory(at: s.inbox, withIntermediateDirectories: false)
            try s.fm.moveItem(at: old.appending(component: s.archive.lastPathComponent), to: s.archive)
            #expect(try !receipt.matches(WatchedFolder.selected(path: s.inbox.path)))
            #expect(throws: (any Error).self) { try Engine.undo(receipt) }
            #expect(!s.exists(s.source))
            #expect(try Data(contentsOf: s.moved) == s.bytes)
        }
    }

    @Test func resultLinkIsNeverFollowed() throws {
        try withScenario { s in
            let receipt = try s.move()
            let unrelated = s.root.appending(component: "Unrelated")
            try s.fm.moveItem(at: s.moved, to: unrelated)
            try s.fm.createSymbolicLink(at: s.moved, withDestinationURL: unrelated)
            #expect(throws: (any Error).self) { try Engine.undo(receipt) }
            #expect(!s.exists(s.source))
            #expect(try Data(contentsOf: unrelated) == s.bytes)
        }
    }

    @Test func stalePreparedMoveCannotExecute() throws {
        try withScenario { s in
            let prepared = try s.prepare()
            try Data("late changes".utf8).write(to: s.source)
            #expect(throws: (any Error).self) { try Engine.perform(prepared) }
            #expect(throws: (any Error).self) { try Engine.recover(prepared) }
            #expect(!s.exists(s.moved))
        }
    }

    @Test func interruptedMovesNeverReplayOrGuess() throws {
        try withScenario { s in
            let prepared = try s.prepare()
            try Data("occupied".utf8).write(to: s.moved)
            #expect(throws: (any Error).self) { try Engine.perform(prepared) }
            #expect(throws: (any Error).self) { try Engine.recover(prepared) }
            #expect(try Data(contentsOf: s.source) == s.bytes)
            #expect(try String(contentsOf: s.moved, encoding: .utf8) == "occupied")
            try s.fm.removeItem(at: s.moved)
            let done = try Engine.perform(prepared)
            try Data("changed after move".utf8).write(to: s.moved)
            #expect(throws: (any Error).self) { try Engine.recover(prepared) }
            try s.fm.removeItem(at: s.moved)
            #expect(throws: (any Error).self) { try Engine.recover(prepared) }
            #expect(throws: (any Error).self) { try Engine.recoveredUndo(done) }
            #expect(!s.exists(s.source))
        }
    }

    @Test func journalNeverAcceptsUnsafePathComponents() throws {
        try withScenario { s in
            let receipt = try s.move()
            let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(receipt))
            var fields = try #require(json as? [String: Any])
            for key in ["source", "folder", "target"] {
                let previous = fields[key]
                for bad in [".", "..", "../outside", "unsafe/child", "/tmp", "name\0"] {
                    fields[key] = bad
                    let forged = try JSONDecoder().decode(MoveReceipt.self, from: JSONSerialization.data(withJSONObject: fields))
                    #expect(throws: (any Error).self) { try Engine.undo(forged) }
                }
                fields[key] = previous
            }
            #expect(!s.exists(s.source))
            #expect(try Data(contentsOf: s.moved) == s.bytes)
        }
    }
}

private extension Scenario {
    var selected: URL { root.appending(component: "Finance #1").appending(component: "Invoices") }
    var selectedFile: URL { selected.appending(component: moved.lastPathComponent) }

    func makeExternalRule() throws -> WatchedFolder {
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        try fm.createDirectory(at: selected, withIntermediateDirectories: true)
        try bytes.write(to: source)
        var folder = try WatchedFolder.selected(path: inbox.path)
        var rule = Rule(name: "File PDFs", extensions: ["pdf"], destination: "", prefix: "Filed - ")
        rule.externalDestination = try Destination.selected(path: selected.path)
        folder.rules = [rule]
        return folder
    }
}

@Suite struct UndoSelectedFolderTests {
    @Test func externalMovePreviewAndRecoveryRoundTrip() throws {
        try withScenario { s in
            let folder = try s.makeExternalRule()
            let plan = try #require(try Engine.preview(folder).first)
            #expect(plan.blockedReason == nil)
            #expect(plan.displayDestination == s.selectedFile.path)
            let pending = try roundTrip(Engine.prepare(plan))
            #expect(pending.destination == plan.displayDestination)
            #expect(try Engine.recover(pending) == nil)
            let completed = try roundTrip(Engine.perform(pending))
            #expect(try Data(contentsOf: s.selectedFile) == s.bytes)
            #expect(!s.exists(s.source))
            #expect(try Engine.recover(pending) == completed)
            #expect(try !Engine.recoveredUndo(completed))
            try Engine.undo(completed)
            #expect(try Engine.recoveredUndo(completed))
            #expect(!s.exists(s.selectedFile))
            #expect(try Data(contentsOf: s.source) == s.bytes)
        }
    }

    @Test func replacementDestinationBlocksPreviewPreparationAndMove() throws {
        try withScenario { s in
            let folder = try s.makeExternalRule()
            let plan = try #require(try Engine.preview(folder).first)
            let pending = try Engine.prepare(plan)
            let previous = s.root.appending(component: "Old")
            try s.fm.moveItem(at: s.selected, to: previous)
            try s.fm.createDirectory(at: s.selected, withIntermediateDirectories: false)
            #expect(try Engine.preview(folder).first?.blockedReason != nil)
            #expect(throws: (any Error).self) { try Engine.prepare(plan) }
            #expect(throws: (any Error).self) { try Engine.perform(pending) }
            #expect(throws: (any Error).self) { try Engine.recover(pending) }
            #expect(try Data(contentsOf: s.source) == s.bytes)
            #expect(!s.exists(s.selectedFile))
        }
    }

    @Test func replacementDestinationBlocksUndoAndRecovery() throws {
        try withScenario { s in
            let folder = try s.makeExternalRule()
            let plan = try #require(try Engine.preview(folder).first)
            let pending = try Engine.prepare(plan)
            let receipt = try Engine.perform(pending)
            let previous = s.root.appending(component: "Old")
            try s.fm.moveItem(at: s.selected, to: previous)
            try s.fm.createSymbolicLink(at: s.selected, withDestinationURL: previous)
            #expect(throws: (any Error).self) { try Engine.undo(receipt) }
            #expect(throws: (any Error).self) { try Engine.recover(pending) }
            #expect(throws: (any Error).self) { try Engine.recoveredUndo(receipt) }
            #expect(!s.exists(s.source))
            #expect(try Data(contentsOf: previous.appending(component: s.moved.lastPathComponent)) == s.bytes)
        }
    }

    @Test func existingFileAndSameFolderCannotBeTargets() throws {
        try withScenario { s in
            var folder = try s.makeExternalRule()
            let plan = try #require(try Engine.preview(folder).first)
            let pending = try Engine.prepare(plan)
            try Data("unchanged".utf8).write(to: s.selectedFile)
            #expect(try Engine.preview(folder).first?.blockedReason != nil)
            #expect(throws: (any Error).self) { try Engine.prepare(plan) }
            #expect(throws: (any Error).self) { try Engine.perform(pending) }
            #expect(try String(contentsOf: s.selectedFile, encoding: .utf8) == "unchanged")
            folder.rules[0].externalDestination = try Destination.selected(path: s.inbox.path)
            #expect(try Engine.preview(folder).first?.blockedReason != nil)
            #expect(try Data(contentsOf: s.source) == s.bytes)
        }
    }

    @Test func backupCannotAuthorizeAnUnselectedPath() throws {
        try withScenario { s in
            var folder = try s.makeExternalRule()
            let prior = try #require(folder.rules[0].externalDestination)
            let neverChosen = s.root.appending(component: "Never chosen")
            folder.rules[0].externalDestination = Destination(path: neverChosen.path, stamp: prior.stamp)
            var config = Configuration()
            config.folders = [folder]
            let backup = try Backup.decode(Backup(config).encoded())
            var imported = try #require(backup.rules(forIndex: 0).first)
            #expect(imported.externalDestination == nil)
            #expect(imported.needsDestination == true)
            try Engine.validate(imported)
            imported.enabled = true
            #expect(throws: (any Error).self) { try Engine.validate(imported) }
            #expect(!s.exists(neverChosen))
            #expect(try Data(contentsOf: s.source) == s.bytes)
        }
    }
}
