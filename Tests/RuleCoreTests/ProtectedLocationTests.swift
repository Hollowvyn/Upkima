import Foundation
import RuleCore
import Testing

@Suite struct ProtectedLocationTests {
    @Test func aNewOrReactivatedSensitiveRouteIsRejectedButLegacyEditsRemainPossible() throws {
        var dangerous = WatchedFolder(path: "/Users/fixture/Library/Application Support/Example")
        dangerous.rules = [Rule(name: "File documents", extensions: ["txt"], destination: "Filed")]
        var legacy = Configuration()
        legacy.folders = [dangerous]
        #expect(throws: RuleError.self) { try legacy.validateProtectedLocations(replacing: Configuration()) }

        var next = legacy
        var ordinary = WatchedFolder(path: "/Users/fixture/Downloads")
        ordinary.rules = [Rule(name: "Sort", extensions: ["txt"], destination: "Filed")]
        next.folders.append(ordinary)
        try next.validateProtectedLocations(replacing: legacy)

        next.folders[0].watching = true
        #expect(throws: RuleError.self) { try next.validateProtectedLocations(replacing: legacy) }
        next.folders[0].watching = false
        next.folders[0].rules[0].enabled = false
        try next.validateProtectedLocations(replacing: legacy)
    }

    @Test func anAppBundleDestinationIsProtectedButASimilarlyNamedFolderIsAllowed() throws {
        var folder = WatchedFolder(path: "/Users/fixture/Downloads")
        folder.rules = [Rule(name: "Sort", extensions: ["txt"], destination: "Example.APP")]
        var config = Configuration()
        config.folders = [folder]
        #expect(throws: RuleError.self) { try config.validateProtectedLocations(replacing: Configuration()) }
        config.folders[0].rules[0].destination = "Example.app notes"
        try config.validateProtectedLocations(replacing: Configuration())
    }

    @Test func componentRootsAndBundleDestinationsRejectNewRoutesWithoutBlockingOrdinaryFolders() throws {
        var folder = WatchedFolder(path: "/Users/fixture/Library/PreferencePanes/Pane.prefPane/Contents")
        folder.rules = [Rule(name: "Sort", extensions: ["txt"], destination: "Filed")]
        var config = Configuration()
        config.folders = [folder]
        #expect(throws: RuleError.self) { try config.validateProtectedLocations(replacing: Configuration()) }

        folder.path = "/Users/fixture/Downloads"
        folder.rules[0].destination = "Clock.WDGT"
        config.folders = [folder]
        #expect(throws: RuleError.self) { try config.validateProtectedLocations(replacing: Configuration()) }
        config.folders[0].rules[0].destination = "Clock.wdgt Exports"
        try config.validateProtectedLocations(replacing: Configuration())

        folder.path = "/Users/fixture/Library/Audio/Samples"
        folder.rules[0].destination = "Filed"
        config.folders = [folder]
        try config.validateProtectedLocations(replacing: Configuration())
    }

    @Test func userProtectionSurvivesEncodingAndBlocksNewRulesWithoutRevokingExistingSettings() throws {
        let old = try JSONDecoder().decode(Configuration.self, from: Data("{\"folders\":[],\"checkUpdates\":false}".utf8))
        #expect(old.protectedDirectoryPaths.isEmpty)
        var configuration = old
        var watched = WatchedFolder(path: "/Users/fixture/Documents/Code")
        watched.rules = [Rule(name: "File", extensions: ["txt"], destination: "Filed")]
        configuration.folders = [watched]
        var protected = configuration
        protected.protectedDirectoryPaths = ["/Users/fixture/Documents"]
        try protected.validateProtectedLocations(replacing: configuration)
        #expect(throws: RuleError.self) { try protected.validateProtectedLocations(replacing: old) }

        let decoded = try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(protected))
        #expect(decoded.protectedDirectoryPaths == protected.protectedDirectoryPaths)
        let backup = try Backup.decode(Backup(decoded).encoded())
        #expect(backup.version == 3)
        #expect(backup.configuration.protectedDirectoryPaths == protected.protectedDirectoryPaths)
        #expect(backup.rules(forIndex: 0).allSatisfy { !$0.enabled })
    }
    @Test func archiveLocationsRemainProtectedAfterRelocationAndLegacyExport() throws {
        let manual = "/Users/fixture/Documents/Private"
        let first = "/Users/fixture/External Backups/Applications"
        let second = "/Volumes/Fixture/Upkima Backups/Applications"
        var config = Configuration()
        config.protectedDirectoryPaths = [manual, first]
        config.setApplicationBackupLocation(ApplicationBackupLocation(path: first, approvalToken: "first"))
        config.setApplicationBackupLocation(ApplicationBackupLocation(path: second, approvalToken: "second"))
        config.protectedDirectoryPaths.removeAll { $0 == first }
        #expect(Set(config.effectiveProtectedDirectoryPaths) == [manual, first, second])
        #expect(config.protectedDirectoryPaths == [manual])
        #expect(config.currentApplicationBackupLocation?.path == second)
        config.setApplicationBackupLocation(nil)
        #expect(config.currentApplicationBackupLocation == nil)
        #expect(Set(config.applicationBackupProtectedRoots) == [first, second])

        var watched = WatchedFolder(path: first)
        watched.rules = [Rule(name: "Zip archive", extensions: ["zip"], destination: "Filed")]
        config.folders = [watched]
        #expect(throws: RuleError.self) { try config.validateProtectedLocations(replacing: Configuration()) }
        let encoded = try JSONEncoder().encode(config)
        let decodedObject = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        let object = try #require(decodedObject)
        #expect(Set(object["protectedDirectories"] as? [String] ?? []) == [manual, first, second])
        #expect(object["manualProtectedDirectories"] as? [String] == [manual])
        let reopened = try JSONDecoder().decode(Configuration.self, from: encoded)
        #expect(reopened == config)

        let exported = try Backup.decode(Backup(reopened).encoded())
        #expect(exported.version == 3)
        #expect(exported.configuration.applicationBackupLocations == nil)
        #expect(Set(exported.configuration.protectedDirectoryPaths) == [manual, first, second])
    }

}
