import Foundation
import MacFileSystem
import RuleCore
import Testing

struct PolicyTests {
    private let fixture = """
    policyVersion: 1
    folders:
      - id: "62C78DBB-BAC3-47CF-9AB3-C923D73D8D01"
        path: Downloads
        archiveRetentionDays: 30
        rules:
          - id: "76BC6FC1-3E12-4268-BE80-3B96216CCF05"
            name: Archive old downloads
            conditions:
              age: Older than
              ageBasis: arrival
              days: "60"
            destination: Archive
            datedArchive: true
    """

    @Test func portableRoundTripUsesModelDefaultsAndStableIDs() throws {
        let policy = try PolicyDocument.decode(Data(fixture.utf8))
        let config = try policy.resolved(root: "/private/tmp/example", protectedPath: "/private/tmp/store")
        let folder = try #require(config.folders.first)
        let rule = try #require(folder.rules.first)
        #expect(folder.path == "/private/tmp/example/Downloads")
        #expect(folder.watching == false)
        #expect(folder.archiveRetentionDays == 30)
        #expect(rule.datedArchive == true)
        #expect(rule.conditions?.ageBasis == .arrival)
        #expect(rule.conditions?.days == "60")
        let encoded = try PolicyDocument(config).encode(relativeTo: "/private/tmp/example")
        let roundTrip = try PolicyDocument.decode(encoded).resolved(root: "/private/tmp/example", protectedPath: "/private/tmp/store")
        #expect(roundTrip == config)
        #expect(String(decoding: encoded, as: UTF8.self).contains("path: \"Downloads\""))
    }

    @Test func rejectsUnknownDuplicateAndInvalidKeys() throws {
        for invalid in [
            fixture.replacingOccurrences(of: "policyVersion: 1", with: "policyVersion: 9"),
            fixture.replacingOccurrences(of: "policyVersion: 1", with: "policyVersion: 1\npolicyVersion: 1"),
            fixture.replacingOccurrences(of: "ageBasis: arrival", with: "madeUpBasis: arrival"),
            fixture.replacingOccurrences(of: "path: Downloads", with: "path: ../Downloads"),
            fixture.replacingOccurrences(of: "archiveRetentionDays: 30", with: "archiveRetentionDays: -1"),
            fixture.replacingOccurrences(of: "days: \"60\"", with: "days: 60"),
            fixture.replacingOccurrences(of: "destination: Archive", with: "destination: &anchor Archive")
        ] {
            #expect(throws: (any Error).self) {
                try PolicyDocument.decode(Data(invalid.utf8)).resolved(root: "/private/tmp/example", protectedPath: "/private/tmp/store")
            }
        }
        #expect(throws: (any Error).self) {
            try PolicyDocument.decode(Data(fixture.utf8)).resolved(root: nil, protectedPath: "/private/tmp/store")
        }
    }

    @Test func policyUpdateReusesExistingSelectionAndPreservesUnrelatedSources() throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["Downloads", "Other"] {
            try FileManager.default.createDirectory(at: root.appending(component: name), withIntermediateDirectories: true)
        }
        let path = PolicyDocument.normalized(root.path)
        let downloads = try WatchedFolder.selected(path: path + "/Downloads")
        let other = try WatchedFolder.selected(path: path + "/Other")
        var previous = Configuration()
        previous.folders = [downloads, other]
        previous.checkUpdates = true
        let policy = try PolicyDocument.decode(Data(fixture.utf8))
        let merged = try PolicyInstall.proposal(policy, root: path, previous: previous, protectedPath: path + "/Store")
        #expect(merged.folders.count == 2)
        #expect(merged.folders[0].id == downloads.id)
        #expect(merged.folders[0].selection == downloads.selection)
        #expect(merged.folders[1] == other)
        #expect(merged.checkUpdates)
        #expect(try PolicyInstall.proposal(policy, root: path, previous: merged, protectedPath: path + "/Store") == merged)
        let export = try PolicyDocument(merged).encode(relativeTo: path)
        #expect(!String(decoding: export, as: UTF8.self).contains("selection:"))
    }

    @Test func nativeJSONAndPortableProtectionRoundTrip() throws {
        let root = "/private/tmp/example"
        var config = Configuration()
        config.protectedDirectoryPaths = [root + "/Private"]
        config.setApplicationBackupLocation(.init(path: root + "/Backups", approvalToken: "private-token"))
        config.folders = [WatchedFolder(path: root + "/Downloads", rules: [
            Rule(name: "File PDFs", extensions: ["pdf"], destination: "Filed")
        ])]
        let yaml = try PolicyDocument(config).encode(relativeTo: root)
        let text = String(decoding: yaml, as: UTF8.self)
        #expect(!text.contains("applicationBackupLocations"))
        #expect(!text.contains("private-token"))
        #expect(text.contains("protectedDirectories:"))
        let restored = try PolicyDocument.decode(yaml).resolved(root: root, protectedPath: root + "/Store")
        #expect(Set(restored.protectedDirectoryPaths) == Set([root + "/Private", root + "/Backups"]))
        #expect(restored.currentApplicationBackupLocation == nil)
        let legacy = try PolicyDocument.decode(Backup(config).encoded()).resolved(root: nil, protectedPath: root + "/Store")
        #expect(legacy.folders == restored.folders)
        #expect(Set(legacy.protectedDirectoryPaths) == Set(restored.protectedDirectoryPaths))
    }

}
