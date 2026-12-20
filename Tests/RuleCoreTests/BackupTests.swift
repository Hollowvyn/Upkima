import Foundation
import Testing
import RuleCore

@Test func backupDoesNotTransferPermissionOrIDs() throws {
    var config = Configuration()
    config.checkUpdates = true
    let rule = Rule(name: "Receipts", extensions: ["pdf"], destination: "Filed")
    config.folders = [.init(path: "/example", watching: true, rules: [rule])]
    let decoded = try Backup.decode(Backup(config).encoded())
    #expect(decoded.configuration == config)
    let imported = try #require(decoded.rules(forIndex: 0).first)
    #expect(!imported.enabled)
    #expect(imported.id != rule.id)
    #expect(imported.name == rule.name)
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
