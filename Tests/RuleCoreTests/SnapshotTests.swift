import Darwin
import Foundation
import Testing
@testable import RuleCore
@testable import MacFileSystem

struct SnapshotTests {
    // Produced with the v1 array-backed snapshot and checkpoint encoders.
    private let record = #"{"birth":[-1,22],"changed":[1700000002,195],"identity":{"device":7,"inode":123},"modified":[1700000000,55],"size":1024}"#

    @Test func legacyMetadataRoundTripsAndMatchesTheOriginalCheckpoint() throws {
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(record.utf8))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        #expect(try encoder.encode(snapshot) == Data(record.utf8))

        let saved = """
        {
            "folderID": "A6000000-0000-0000-0000-000000000008",
            "identities": ["+YpZLvOuiQ6V3z55RnTzMmFUurG2CefrT/FAcJmuG/M="],
            "overflow": false,
            "root": "DEVbUpMUmO1zgjR4Pe9jx41aqR2vgx7rUDiuAUtfkwY="
        }
        """
        let baseline = try JSONDecoder().decode(WatchBaseline.self, from: Data(saved.utf8))
        #expect(baseline.applies(to: baseline.folderID, stamp: FolderStamp(inode: 11, seconds: 4, nanos: 3)))
        #expect(baseline.contains("report.pdf", snapshot))
        #expect(!baseline.contains("other.pdf", snapshot))
    }

    @Test func orderingAndIdentityKeepSingleNanosecondDifferences() {
        var raw = stat()
        raw.st_mtimespec = timespec(tv_sec: 1_700_000_000, tv_nsec: 999_999_998)
        let initial = Snapshot(raw)
        raw.st_mtimespec.tv_nsec += 1
        let edited = Snapshot(raw)
        #expect(initial.modified < edited.modified)
        #expect(initial.sameFile(as: edited))
        #expect(!initial.unchanged(as: edited))
        #expect(!initial.matchesAcrossRename(edited))

        raw.st_mtimespec = timespec(tv_sec: 1_700_000_001, tv_nsec: 0)
        #expect(edited.modified < Snapshot(raw).modified)
        raw.st_birthtimespec.tv_nsec += 1
        #expect(!initial.sameFile(as: Snapshot(raw)))
    }

    @Test(arguments: ["[]", "[1]", "[1,2,3]"])
    func invalidTimestampShapesFailDecoding(_ value: String) {
        let invalid = record.replacingOccurrences(of: "[-1,22]", with: value)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(Snapshot.self, from: Data(invalid.utf8))
        }
    }
}
