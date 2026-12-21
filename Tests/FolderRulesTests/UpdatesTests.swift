import Foundation
import Testing
@testable import FolderRules

@MainActor
struct UpdatesTests {
    @Test func checksAndLinksToFolderRulesReleases() {
        #expect(Updates.endpoint.absoluteString == "https://api.github.com/repos/tobiolutimehin/FolderRules/releases/latest")
        #expect(Updates.releasePage.absoluteString == "https://github.com/tobiolutimehin/FolderRules/releases/latest")
    }

    @Test func comparesNumericTagsWithInstalledVersion() throws {
        let update = try Updates.result(for: "v1.10.0", installed: "1.9.0")
        #expect(update.newer)
        #expect(update.status == "Folder Rules 1.10.0 is available.")
        for tag in ["1.2.0", "v1.1.9"] {
            let current = try Updates.result(for: tag, installed: "1.2.0")
            #expect(!current.newer)
            #expect(current.status == "Folder Rules 1.2.0 is up to date.")
        }
    }

    @Test func unbundledBuildDoesNotClaimToBeCurrent() throws {
        let result = try Updates.result(for: "v1.2.0", installed: nil)
        #expect(!result.newer)
        #expect(result.status == "Latest Folder Rules release: 1.2.0.")
    }

    @Test(arguments: ["", "v1.2", "1.2.0-beta", "v1.2.0\n", "2x0x0"])
    func rejectsUnexpectedTags(_ tag: String) {
        #expect(throws: URLError(.cannotParseResponse)) {
            try Updates.result(for: tag, installed: "1.2.0")
        }
    }
}
