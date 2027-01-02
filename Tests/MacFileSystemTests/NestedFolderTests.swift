import Foundation
import MacFileSystem
import RuleCore
import Testing

struct NestedFolderTests {
    @Test func depthOutputPackagesCyclesPermissionsAndParentReplacement() throws {
        let files = FileManager.default
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        for name in ["One", "One/Two", "One/Two/Three", "One/Filed", ".hidden", "Example.app", "Denied"] {
            let child = root.appending(path: name)
            try files.createDirectory(at: child, withIntermediateDirectories: true)
            try Data([1]).write(to: child.appending(component: "Invoice.pdf"))
        }
        let denied = root.appending(component: "Denied")
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: denied.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path) }
        try files.createSymbolicLink(at: root.appending(path: "One/Loop"), withDestinationURL: root)
        let target = root.appending(path: "One/Two/Busy.pdf")
        try Data([4]).write(to: target)
        try Data([2]).write(to: target.appendingPathExtension("part"))
        var folder = try WatchedFolder.selected(path: root.path)
        folder.rules = [Rule(name: "Invoices", extensions: ["pdf"], destination: "Filed")]
        #expect(try Engine.preview(folder).isEmpty)
        folder.recursionDepth = 1
        #expect(try Engine.preview(folder).map(\.displaySource) == ["One/Invoice.pdf"])
        folder.recursionDepth = 2
        let plans = try Engine.review(folder).plans
        #expect(plans.map(\.displaySource) == ["One/Invoice.pdf", "One/Two/Invoice.pdf"])
        let plan = try #require(plans.last)
        #expect(plan.displayDestination == "One/Two/Filed/Invoice.pdf")
        var config = Configuration()
        config.folders = [folder]
        #expect(try Backup.decode(Backup(config).encoded()).configuration.folders.first?.recursionDepth == 2)
        #expect(try PolicyDocument.decode(PolicyDocument(config).encode()).configuration.folders.first?.recursionDepth == 2)
        let first = root.appending(component: "One")
        try files.moveItem(at: first, to: root.appending(component: "Prior"))
        try files.createDirectory(at: first, withIntermediateDirectories: false)
        try files.moveItem(at: root.appending(path: "Prior/Two"), to: first.appending(component: "Two"))
        #expect(throws: (any Error).self) { try Engine.prepare(plan) }
        #expect(!files.fileExists(atPath: root.appending(path: "One/Two/Filed").path))
    }
}
