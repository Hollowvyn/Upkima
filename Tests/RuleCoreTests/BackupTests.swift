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

@Test func lifecycleConfigurationUsesVersionFourAndImportsPaused() throws {
    var incoming = Rule(name: "Archive by arrival", extensions: ["pdf"], destination: "Archive")
    var age = Conditions()
    age.age = .older
    age.days = "60"
    age.ageBasis = .arrival
    incoming.conditions = age
    incoming.datedArchive = true
    var archive = WatchedFolder(path: "/example", watching: true, rules: [incoming])
    archive.archiveRetentionDays = 30

    var rename = Rule(name: "Rename screenshots", extensions: ["png"], destination: "")
    rename.renameInPlace = true
    rename.captureKind = .screenshot
    var config = Configuration()
    config.folders = [archive, WatchedFolder(path: "/captures", rules: [rename])]
    let data = try Backup(config).encoded()
    let decoded = try Backup.decode(data)
    #expect(decoded.version == 4)
    #expect(decoded.configuration == config)
    let imported = try #require(decoded.rules(forIndex: 0).first)
    #expect(!imported.enabled && imported.id != incoming.id)
    #expect(imported.conditions?.ageBasis == .arrival && imported.datedArchive == true)
    let capture = try #require(decoded.rules(forIndex: 1).first)
    #expect(!capture.enabled && capture.renameInPlace == true && capture.captureKind == .screenshot)

    var mislabeled = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    mislabeled["version"] = 3
    let downgraded = try JSONSerialization.data(withJSONObject: mislabeled)
    #expect(throws: Backup.Invalid.format) { try Backup.decode(downgraded) }
}
