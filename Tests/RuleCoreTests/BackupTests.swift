import Foundation
import Testing
import RuleCore

@Test func backupKeepsCleanupRulesButDoesNotEnableThemOrReuseTheirIDs() throws {
    var config = Configuration()
    config.checkUpdates = true
    let rule = Rule(name: "Receipts", extensions: ["pdf"], destination: "Filed")
    var cleanup = Rule(name: "Recycle installers", extensions: ["dmg"], destination: "")
    cleanup.trash = true
    cleanup.keepNewest = 10
    config.folders = [.init(path: "/example", watching: true, rules: [rule, cleanup])]
    let decoded = try Backup.decode(Backup(config).encoded())
    #expect(decoded.version == 2)
    #expect(decoded.configuration == config)
    let imported = try #require(decoded.rules(forIndex: 0).first)
    #expect(!imported.enabled)
    #expect(imported.id != rule.id)
    #expect(imported.name == rule.name)
    let importedCleanup = try #require(decoded.rules(forIndex: 0).last)
    #expect(importedCleanup.id != cleanup.id)
    #expect(!importedCleanup.enabled)
    #expect(importedCleanup.trash == true && importedCleanup.keepNewest == 10)
    #expect(decoded.rules(forIndex: 1).isEmpty)
}

@Test func rejectBrokenBackups() throws {
    #expect(throws: Backup.Invalid.format) { try Backup.decode(Data("hello".utf8)) }
    #expect(throws: Backup.Invalid.empty) { try Backup.decode(Backup(Configuration()).encoded()) }
    #expect(throws: Backup.Invalid.tooLarge) { try Backup.decode(Data(count: Backup.maximumBytes + 1)) }
    var config = Configuration()
    config.folders = [.init(path: "/example", rules: [
        Rule(name: "Unsafe", extensions: ["pdf"], destination: "../other")
    ])]
    let data = try Backup(config).encoded()
    #expect(throws: (any Error).self) { try Backup.decode(data) }
}
