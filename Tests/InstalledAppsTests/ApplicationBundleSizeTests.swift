import Foundation
import InstalledApps
import Testing

@Suite struct ApplicationBundleSizeTests {
    private struct Fixture {
        let root: URL
        let bundle: URL
        let contents: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appending(component: UUID().uuidString, directoryHint: .isDirectory)
            bundle = root.appending(component: "Example.app", directoryHint: .isDirectory)
            contents = bundle.appending(component: "Contents", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        }

        func application(at url: URL? = nil, location: ApplicationLocation = .additional,
                         complete: Bool = true) throws -> InstalledApplication {
            let identity = try #require(ApplicationFileIdentity.read(at: bundle))
            return InstalledApplication(url: url ?? bundle, bundleID: "com.fixture.example", name: "Example",
                                        identity: identity, location: location, metadataComplete: complete)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func estimateReadsOnlyBundleFileMetadataAndDeduplicatesHardLinks() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let fm = FileManager.default

        let original = f.contents.appending(component: "Payload")
        try Data(repeating: 1, count: 17).write(to: original)
        try fm.linkItem(at: original, to: f.contents.appending(component: "HardLink"))

        let framework = f.contents.appending(component: "Framework", directoryHint: .isDirectory)
        try fm.createDirectory(at: framework, withIntermediateDirectories: false)
        try Data(repeating: 2, count: 11).write(to: framework.appending(component: "Inner"))
        try fm.createSymbolicLink(atPath: framework.appending(component: "Current").path, withDestinationPath: "Inner")

        let outside = f.root.appending(component: "Unrelated", directoryHint: .isDirectory)
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        let distant = outside.appending(component: "Large")
        try Data().write(to: distant)
        let outsideHandle = try FileHandle(forWritingTo: distant)
        try outsideHandle.truncate(atOffset: 1_000_000_000)
        try outsideHandle.close()
        try fm.createSymbolicLink(at: f.contents.appending(component: "OutsideDirectory"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: f.contents.appending(component: "OutsideFile"), withDestinationURL: distant)

        let sparse = f.contents.appending(component: "Sparse")
        try Data().write(to: sparse)
        let sparseHandle = try FileHandle(forWritingTo: sparse)
        try sparseHandle.truncate(atOffset: 100_000_000)
        try sparseHandle.close()

        let app = try f.application()
        let result = try await ApplicationBundleSize.estimate(app)
        #expect(result == 100_000_028)
    }

    @Test func replacedBundleAndRedirectedAncestorNeverInheritASizeEstimate() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let fm = FileManager.default
        let app = try f.application()
        let moved = f.root.appending(component: "Moved.app", directoryHint: .isDirectory)
        try fm.moveItem(at: f.bundle, to: moved)
        try fm.createDirectory(at: f.bundle, withIntermediateDirectories: false)
        try Data([7]).write(to: f.bundle.appending(component: "Replacement"))
        #expect(try await ApplicationBundleSize.estimate(app) == nil)

        let parent = f.root.appending(component: "Redirect", directoryHint: .isDirectory)
        try fm.createSymbolicLink(at: parent, withDestinationURL: f.root)
        let redirected = try f.application(at: parent.appending(component: "Example.app", directoryHint: .isDirectory))
        #expect(try await ApplicationBundleSize.estimate(redirected) == nil)
    }

    @Test func unapprovedOrUnverifiedCopiesHaveUnknownSize() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try Data([9]).write(to: f.contents.appending(component: "Payload"))
        let runningOnly = try f.application(location: .runningOutsideRoots)
        let unverified = try f.application(complete: false)
        let approvedDrop = try f.application(location: .approvedDrop)
        #expect(try await ApplicationBundleSize.estimate(runningOnly) == nil)
        #expect(try await ApplicationBundleSize.estimate(unverified) == nil)
        #expect(try await ApplicationBundleSize.estimate(approvedDrop) == 1)
    }

    @Test func entryLimitReturnsUnknownInsteadOfAPartialNumber() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try Data([1, 2]).write(to: f.contents.appending(component: "One"))
        try Data([3, 4, 5]).write(to: f.contents.appending(component: "Two"))
        let app = try f.application()
        // The Contents directory and two files are three real entries.
        #expect(try await ApplicationBundleSize.estimate(app, entryLimit: 2) == nil)
        #expect(try await ApplicationBundleSize.estimate(app, entryLimit: 3) == 5)
    }

    @Test func excessiveDepthAndCancellationStopInspection() async throws {
        let f = try Fixture()
        defer { f.remove() }
        var current = f.contents
        for _ in 0..<64 {
            current = current.appending(component: "d", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false)
        }
        let app = try f.application()
        #expect(try await ApplicationBundleSize.estimate(app) == nil)

        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ApplicationBundleSize.estimate(app)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    @Test func reportsMetadataCostForOneThousandFilesLazily() async throws {
        let f = try Fixture()
        defer { f.remove() }
        for index in 0..<1_000 {
            try Data([1]).write(to: f.contents.appending(component: "File-\(index)"))
        }
        let app = try f.application()
        var times: [Double] = []
        for _ in 0..<3 {
            let start = ContinuousClock.now
            let estimate = try await ApplicationBundleSize.estimate(app)
            let elapsed = (ContinuousClock.now - start).components
            times.append(Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1_000_000_000_000_000)
            #expect(estimate == 1_000)
        }
        print("Duplicate size metadata scan: 1,001 entries, median of 3 = \(times.sorted()[1]) ms")
    }
}
