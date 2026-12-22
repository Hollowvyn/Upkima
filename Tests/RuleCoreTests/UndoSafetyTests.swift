import RuleApplication
import Foundation
import Testing
@testable import RuleCore
@testable import MacFileSystem
@testable import LocalStore

private var fm: FileManager { .default }

private final class Workspace {
    let base = fm.temporaryDirectory.appending(component: UUID().uuidString)
    var inbox: URL { base.appending(component: "To file") }
    var archive: URL { (separate ? base : inbox).appending(component: "Catalog") }
    var input: URL { inbox.appending(component: "Exhibit %2F #3.txt") }
    var output: URL { archive.appending(component: "Saved " + input.lastPathComponent) }
    let original = Data([2, 0, 7])
    let separate: Bool

    init(separate: Bool) throws {
        self.separate = separate
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        try fm.createDirectory(at: archive, withIntermediateDirectories: false)
        try original.write(to: input)
    }

    deinit { try? fm.removeItem(at: base) }

    func select() throws -> WatchedFolder {
        var folder = try WatchedFolder.selected(path: inbox.path)
        var rule = Rule(name: "Exhibits", extensions: ["txt"], destination: "Catalog", prefix: "Saved ")
        if separate { rule.externalDestination = try Destination.selected(path: archive.path) }
        folder.rules = [rule]
        return folder
    }

    func preview() throws -> Plan {
        try #require(Engine.preview(select()).first)
    }

    func read(_ file: URL) throws -> Data { try Data(contentsOf: file) }
}

private func reloaded(_ receipt: MoveReceipt, patch: [String: Any] = [:]) throws -> MoveReceipt {
    let saved = try JSONEncoder().encode(receipt)
    var fields = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
    for (key, value) in patch { fields[key] = value }
    return try JSONDecoder().decode(MoveReceipt.self, from: JSONSerialization.data(withJSONObject: fields))
}

@Suite struct UndoSafetyTests {
    @Test(arguments: [true, false])
    func interruptedOperationsOnlyObserveTheTwoNames(separate: Bool) throws {
        let w = try Workspace(separate: separate)
        let preview = try w.preview()
        let pending = try Engine.prepare(preview)
        let intent = try reloaded(pending)
        #expect(try intent.matches(w.select()))
        #expect(intent.destination == preview.displayDestination)
        #expect(!intent.canUndo)
        #expect(throws: RuleError.self) { try Engine.undo(intent) }
        #expect(try Engine.recover(intent) == nil)
        #expect(try w.read(w.input) == w.original)

        let moved = try reloaded(Engine.perform(pending))
        #expect(moved.canUndo)
        #expect(try Engine.recover(intent) == moved)
        #expect(throws: RuleError.self) { try Engine.perform(moved) }
        #expect(try !Engine.recoveredUndo(moved))
        #expect(try w.read(w.output) == w.original)
        #expect(!fm.fileExists(atPath: w.input.path))

        try Engine.undo(moved)
        #expect(try Engine.recoveredUndo(moved))
        #expect(try w.read(w.input) == w.original)
        #expect(try fm.contentsOfDirectory(atPath: w.archive.path).isEmpty)
        #expect(throws: RuleError.self) { try Engine.undo(moved) }
    }

    enum Collision: CaseIterable {
        case document, directory, brokenLink

        func install(at path: URL) throws {
            switch self {
            case .document: try Data([42]).write(to: path)
            case .directory: try fm.createDirectory(at: path, withIntermediateDirectories: false)
            case .brokenLink: try fm.createSymbolicLink(atPath: path.path, withDestinationPath: "absent")
            }
        }

        func verify(at path: URL) throws {
            switch self {
            case .document: #expect(try Data(contentsOf: path) == Data([42]))
            case .directory: #expect(try fm.contentsOfDirectory(atPath: path.path).isEmpty)
            case .brokenLink: #expect(try fm.destinationOfSymbolicLink(atPath: path.path) == "absent")
            }
        }
    }

    @Test(arguments: Collision.allCases)
    func aNewOccupantWinsInEitherDirection(_ collision: Collision) throws {
        let w = try Workspace(separate: true)
        let pending = try Engine.prepare(w.preview())
        try collision.install(at: w.output)
        #expect(throws: RuleError.self) { try Engine.perform(pending) }
        #expect(throws: RuleError.self) { try Engine.recover(pending) }
        try collision.verify(at: w.output)
        #expect(try w.read(w.input) == w.original)

        try fm.removeItem(at: w.output)
        let moved = try Engine.perform(pending)
        try collision.install(at: w.input)
        #expect(throws: RuleError.self) { try Engine.undo(moved) }
        #expect(throws: RuleError.self) { try Engine.recoveredUndo(moved) }
        try collision.verify(at: w.input)
        #expect(try w.read(w.output) == w.original)

        try fm.removeItem(at: w.input)
        try Engine.undo(moved)
        #expect(try w.read(w.input) == w.original)
    }

    enum Change: CaseIterable {
        case newInode, edit, missing, symbolicLink, download
    }

    @Test(arguments: Change.allCases, [true, false])
    func aChangedFileStopsThePendingOperation(_ change: Change, reversing: Bool) throws {
        let w = try Workspace(separate: false)
        let prepared = try Engine.prepare(w.preview())
        let receipt = try reversing ? Engine.perform(prepared) : prepared
        let file = reversing ? w.output : w.input
        let other = reversing ? w.input : w.output
        let parked = w.base.appending(component: "Original")
        switch change {
        case .newInode: try w.original.write(to: file, options: .atomic)
        case .edit: try Data([1, 4, 1, 4]).write(to: file)
        case .missing: try fm.removeItem(at: file)
        case .symbolicLink:
            try fm.moveItem(at: file, to: parked)
            try fm.createSymbolicLink(at: file, withDestinationURL: parked)
        case .download: try Data().write(to: file.appendingPathExtension("part"))
        }
        if reversing {
            #expect(throws: RuleError.self) { try Engine.undo(receipt) }
            #expect(throws: RuleError.self) { try Engine.recoveredUndo(receipt) }
        } else {
            #expect(throws: RuleError.self) { try Engine.perform(receipt) }
            #expect(throws: RuleError.self) { try Engine.recover(receipt) }
        }
        #expect(!fm.fileExists(atPath: other.path))
        if change == .symbolicLink { #expect(try w.read(parked) == w.original) }
        if change != .missing {
            #expect(try w.read(file) == (change == .edit ? Data([1, 4, 1, 4]) : w.original))
        }
    }

    @Test(arguments: [true, false])
    func replacingASelectedDirectoryInvalidatesEveryEarlierPlan(separate: Bool) throws {
        let w = try Workspace(separate: separate)
        let selection = try w.select()
        let plan = try #require(Engine.preview(selection).first)
        let intent = try Engine.prepare(plan)
        let old = w.base.appending(component: "Previous")
        try fm.moveItem(at: w.archive, to: old)
        try fm.createDirectory(at: w.archive, withIntermediateDirectories: false)
        if separate {
            #expect(try Engine.preview(selection).first?.blockedReason != nil)
        }
        #expect(throws: RuleError.self) { try Engine.prepare(plan) }
        #expect(throws: RuleError.self) { try Engine.perform(intent) }
        #expect(throws: RuleError.self) { try Engine.recover(intent) }
        #expect(try w.read(w.input) == w.original)
        #expect(try fm.contentsOfDirectory(atPath: w.archive.path).isEmpty)
        #expect(try fm.contentsOfDirectory(atPath: old.path).isEmpty)
    }

    @Test(arguments: [true, false], [true, false])
    func evenALinkToTheOriginalDirectoryCannotStandInForIt(separate: Bool, replaceRoot: Bool) throws {
        let w = try Workspace(separate: separate)
        let intent = try Engine.prepare(w.preview())
        let moved = try Engine.perform(intent)
        let path = replaceRoot ? w.inbox : w.archive
        let parked = w.base.appending(component: "Parked")
        try fm.moveItem(at: path, to: parked)
        try fm.createSymbolicLink(at: path, withDestinationURL: parked)
        #expect(throws: RuleError.self) { try Engine.undo(moved) }
        #expect(throws: RuleError.self) { try Engine.recoveredUndo(moved) }
        #expect(throws: RuleError.self) { try Engine.recover(intent) }
        #expect(try w.read(w.output) == w.original)

        try fm.removeItem(at: path)
        try fm.createDirectory(at: path, withIntermediateDirectories: false)
        if replaceRoot {
            #expect(try !moved.matches(WatchedFolder.selected(path: path.path)))
        }
        #expect(throws: RuleError.self) { try Engine.undo(moved) }
        #expect(throws: RuleError.self) { try Engine.recoveredUndo(moved) }
        #expect(try fm.contentsOfDirectory(atPath: path.path).isEmpty)
    }

    @Test func aNewChildIsPrivateAndAnExistingChildKeepsItsPermissions() throws {
        let w = try Workspace(separate: false)
        try fm.removeItem(at: w.archive)
        let plan = try w.preview()
        _ = try Engine.prepare(plan)
        let created = try fm.attributesOfItem(atPath: w.archive.path)
        #expect(created[.posixPermissions] as? Int == 0o700)

        try fm.setAttributes([.posixPermissions: 0o750], ofItemAtPath: w.archive.path)
        _ = try Engine.prepare(plan)
        let reused = try fm.attributesOfItem(atPath: w.archive.path)
        #expect(reused[.posixPermissions] as? Int == 0o750)
    }

    @Test func serializedPathsAreCheckedBeforeAnyRename() throws {
        let w = try Workspace(separate: false)
        let pending = try Engine.prepare(w.preview())
        let invalid = [
            "source": "../escaped.txt",
            "target": "renamed.txt\u{0}tail",
            "folder": "./Catalog",
            "rootPath": w.inbox.path + "/../To file"
        ]
        for (field, path) in invalid {
            let corrupt = try reloaded(pending, patch: [field: path])
            #expect(throws: RuleError.self) { try Engine.perform(corrupt) }
            #expect(throws: RuleError.self) { try Engine.recover(corrupt) }
        }
        let done = try Engine.perform(pending)
        for (field, path) in invalid {
            let corrupt = try reloaded(done, patch: [field: path])
            #expect(throws: RuleError.self) { try Engine.undo(corrupt) }
            #expect(throws: RuleError.self) { try Engine.recoveredUndo(corrupt) }
        }
        #expect(!fm.fileExists(atPath: w.base.appending(component: "escaped.txt").path))
        #expect(try w.read(w.output) == w.original)
    }

    @Test(arguments: [true, false])
    func folderIdentityAndBirthTimeMustBothAgree(separate: Bool) throws {
        let w = try Workspace(separate: separate)
        let intent = try Engine.prepare(w.preview())
        let directory = try Directory(w.inbox.path)
        let output = try Directory(w.archive.path)
        func invalidStamp(_ stamp: FolderStamp) -> [String: Any] {
            ["inode": stamp.inode, "seconds": stamp.seconds + 1, "nanos": stamp.nanos]
        }
        let changes: [String: Any] = [
            "rootStamp": invalidStamp(directory.stamp),
            "destinationStamp": invalidStamp(output.stamp),
            "rootID": ["device": directory.identity.device, "inode": output.identity.inode],
            "destinationID": ["device": output.identity.device, "inode": directory.identity.inode]
        ]
        for (field, value) in changes {
            let wrong = try reloaded(intent, patch: [field: value])
            #expect(throws: RuleError.self) { try Engine.perform(wrong) }
        }
        let moved = try Engine.perform(intent)
        for (field, value) in changes {
            let pending = try reloaded(intent, patch: [field: value])
            let done = try reloaded(moved, patch: [field: value])
            #expect(throws: RuleError.self) { try Engine.recover(pending) }
            #expect(throws: RuleError.self) { try Engine.undo(done) }
            #expect(throws: RuleError.self) { try Engine.recoveredUndo(done) }
        }
        #expect(try w.read(w.output) == w.original)
        #expect(!fm.fileExists(atPath: w.input.path))
    }

    @Test func anUnverifiedMoveGrantsNoRestoreAuthority() throws {
        let w = try Workspace(separate: true)
        let done = try Engine.perform(Engine.prepare(w.preview()))
        let unknown = try reloaded(done, patch: ["state": ["moved": [String: Any]()]])
        #expect(!unknown.canUndo)
        #expect(throws: RuleError.self) { try Engine.undo(unknown) }
        #expect(throws: RuleError.self) { try Engine.recoveredUndo(unknown) }
        #expect(try w.read(w.output) == w.original)
    }
}

@Suite struct StoreSQLiteTests {
    private func withDatabase(_ test: (StoreDatabase) throws -> Void) throws {
        let directory = fm.temporaryDirectory.appending(component: UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let path = try #require(realpath(directory.path, nil))
        defer { free(path) }
        let file = URL(filePath: String(cString: path)).appending(component: "scratch.sqlite")
        try test(StoreDatabase(url: file))
    }

    @Test func deferredConstraintErrorAtCommitReleasesTheTransaction() throws {
        try withDatabase { db in
            try db.execute("PRAGMA foreign_keys = ON")
            try db.execute("CREATE TABLE owners (id INTEGER PRIMARY KEY)")
            try db.execute("CREATE TABLE files (owner REFERENCES owners(id) DEFERRABLE INITIALLY DEFERRED)")
            do {
                try db.transaction {
                    try db.execute("INSERT INTO files VALUES (9)")
                    #expect(try db.scalar("SELECT COUNT(*) FROM files") == 1)
                }
                Issue.record("The deferred constraint should prevent commit")
            } catch is StorageError {}
            #expect(try db.scalar("SELECT COUNT(*) FROM files") == 0)
            try db.transaction {
                try db.execute("INSERT INTO owners VALUES (9)")
                try db.execute("INSERT INTO files VALUES (9)")
            }
            #expect(try db.scalar("SELECT owner FROM files") == 9)
        }
    }

    @Test func blobBindingsAndFetchedBytesAreIndependentAcrossRows() throws {
        try withDatabase { db in
            try db.execute("CREATE TABLE batch (value BLOB NOT NULL UNIQUE)")
            let write = try SQLiteStatement(db.handle, "INSERT INTO batch VALUES (?)")
            let bytes = Data([0, 48, 0, 255])
            try write.run(bytes)
            #expect(throws: StorageError.self) { try write.run(bytes) }
            try write.run(Data())
            let read = try SQLiteStatement(db.handle, "SELECT value, NULL FROM batch ORDER BY rowid")
            try #require(try read.step())
            let saved = try read.data()
            #expect(throws: StorageError.self) { try read.data(column: 1) }
            try #require(try read.step())
            #expect(try read.data().isEmpty)
            #expect(try !read.step())
            #expect(saved == bytes)
        }
    }
}
