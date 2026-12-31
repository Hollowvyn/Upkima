import Foundation
import Testing
@testable import InstalledApps

struct InstalledComponentTests {
    @Test func discoversOnlyDirectApprovedDirectoriesAndKnownEmbeddedHosts() async throws {
        let f = try ComponentFixture()
        let host = try f.app("Host", id: "test.host")
        let embedded = try f.extensionBundle(in: host, name: "HostWidget", id: "test.host.widget")
        let outside = try f.app("Unapproved", id: "test.outside", in: f.root)
        _ = try f.extensionBundle(in: outside, name: "HiddenWidget", id: "test.outside.widget")
        let widget = try f.widget("Standalone")
        let nested = try f.widget("Nested", in: f.widgets.appendingPathComponent("UnrelatedFolder"))
        let pane = try f.preferencePane("Settings")
        let unrelated = try f.widget("NotApproved", in: f.root.appendingPathComponent("OtherLibrary"))
        let service = f.service(running: [
            RunningApplicationFact(processID: 31, bundleID: "test.outside", url: outside)
        ])

        let initial = try await service.refreshComponents(approvedRoots: [])
        #expect(initial.components.count == 1)
        #expect(initial.components.first?.url.path == embedded.path)
        #expect(initial.components.first?.format == .widgetExtension)
        #expect(initial.components.first?.host?.url.path == host.path)
        #expect(initial.components.first?.canReviewRemoval == false)
        let known = await service.componentDirectories()
        #expect(known.allSatisfy { $0.location == .userStandalone && $0.url.path.hasPrefix(f.library.path + "/") })

        let approved = try await service.refreshComponents(approvedRoots: [f.widgets, f.preferencePanes])
        #expect(!approved.incomplete)
        let paths = Set(approved.components.map(\.id))
        #expect(paths == [embedded.path, widget.path, pane.path])
        #expect(!paths.contains(nested.path))
        #expect(!paths.contains(unrelated.path))
        let attempted = try await service.refreshComponents(approvedRoots: [f.widgets, unrelated.deletingLastPathComponent()])
        #expect(attempted.incomplete)
        #expect(!attempted.components.contains { $0.url.path == unrelated.path })
        #expect(await f.receipts.calls == 0)
    }

    @Test func targetedReviewChecksPackageEvidenceAndMetadataWithoutListingOtherRoots() async throws {
        let f = try ComponentFixture()
        let widget = try f.widget("Sample")
        let service = f.service()
        let listed = try #require(try await service.refreshComponents(approvedRoots: [f.widgets]).components.first)
        #expect(listed.canReviewRemoval)
        #expect(!listed.ownershipChecked)
        #expect(await f.receipts.calls == 0)

        let checked = try #require(try await service.revalidateComponent(listed, approvedRoots: [f.widgets]))
        #expect(checked.canReviewRemoval)
        #expect(checked.ownershipChecked)
        #expect(listed.matchesExactCopy(checked))
        #expect(!listed.matchesReviewedCopy(checked))
        #expect(await f.receipts.calls == 1)
        let addresses = await f.receipts.lastPaths
        #expect(Set(addresses.map(\.path)) == [widget.path, widget.appendingPathComponent("Info.plist").path,
                                               widget.appendingPathComponent("Widget.html").path])

        await f.receipts.set(.claimed)
        let claimed = try #require(try await service.revalidateComponent(listed, approvedRoots: [f.widgets]))
        #expect(claimed.managedClaim)
        #expect(!claimed.canReviewRemoval)
        #expect(listed.matchesExactCopy(claimed))
        await f.receipts.set(.unavailable)
        let unknown = try #require(try await service.revalidateComponent(listed, approvedRoots: [f.widgets]))
        #expect(!unknown.canReviewRemoval)
        #expect(!unknown.ownershipChecked)

        await f.receipts.set(.unclaimed)
        try Data("changed".utf8).write(to: widget.appendingPathComponent("Widget.html"))
        #expect(try await service.revalidateComponent(listed, approvedRoots: [f.widgets]) == nil)
        #expect(try await service.revalidateComponent(checked, approvedRoots: []) == nil)
    }

    @Test func componentRootAndEntrySymlinksDoNotInheritApproval() async throws {
        let f = try ComponentFixture()
        let widget = try f.widget("Sample")
        let outside = try f.widget("Outside", in: f.root.appendingPathComponent("Other"))
        let alias = f.widgets.appendingPathComponent("Alias.wdgt")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: outside)
        let service = f.service()
        let initial = try await service.refreshComponents(approvedRoots: [f.widgets])
        let link = try #require(initial.components.first { $0.url.path == alias.path })
        #expect(!link.canReviewRemoval)
        #expect(link.identity == nil)
        #expect(!initial.components.contains { $0.url.path == outside.path })
        let listed = try #require(initial.components.first { $0.url.path == widget.path })
        #expect(await service.authorizedComponentRoot(f.widgets, format: .legacyWidget, approvedRoots: [f.widgets]) != nil)

        let displaced = f.root.appendingPathComponent("MovedWidgets")
        try FileManager.default.moveItem(at: f.widgets, to: displaced)
        try FileManager.default.createSymbolicLink(at: f.widgets, withDestinationURL: outside.deletingLastPathComponent())
        let changed = try await service.refreshComponents(approvedRoots: [f.widgets])
        #expect(changed.incomplete)
        #expect(changed.components.isEmpty)
        #expect(await service.authorizedComponentRoot(f.widgets, format: .legacyWidget, approvedRoots: [f.widgets]) == nil)
        #expect(try await service.revalidateComponent(listed, approvedRoots: [f.widgets]) == nil)
    }

    @Test func metadataReadsRejectRedirectedLeafAndAncestorPaths() async throws {
        let f = try ComponentFixture()
        let widget = try f.widget("Sample")
        let originalInfo = widget.appendingPathComponent("Info.plist")
        let elsewhere = f.root.appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: false)
        let moved = elsewhere.appendingPathComponent("Info.plist")
        try FileManager.default.moveItem(at: originalInfo, to: moved)
        try FileManager.default.createSymbolicLink(at: originalInfo, withDestinationURL: moved)
        #expect(readSmallMetadata(originalInfo) == nil)

        let alias = f.root.appendingPathComponent("Redirected")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: elsewhere)
        #expect(readSmallMetadata(alias.appendingPathComponent("Info.plist")) == nil)
        #expect(readSmallMetadata(moved) != nil)
        let result = try await f.service().refreshComponents(approvedRoots: [f.widgets])
        #expect(result.components.first?.metadataComplete == false)
        #expect(result.components.first?.canReviewRemoval == false)
    }

    @Test func nonApplicationCaskLinkAndReceiptOnlyClaimsProtectComponents() async throws {
        let f = try ComponentFixture()
        let widget = try f.widget("Sample")
        let room = f.prefix.appendingPathComponent("Caskroom/widget-test")
        let receipt = room.appendingPathComponent(".metadata/INSTALL_RECEIPT.json")
        let link = room.appendingPathComponent("1.0/Sample.wdgt")
        let files = FileManager.default
        try files.createDirectory(at: receipt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: link, withDestinationURL: widget)
        let record: [String: Any] = [
            "source": ["tap": "homebrew/cask", "version": "1.0"],
            "uninstall_artifacts": [["widget": [widget.lastPathComponent], "target": widget.path]]
        ]
        try JSONSerialization.data(withJSONObject: record).write(to: receipt)
        let service = f.service(prefixes: [f.prefix])
        let linked = try #require(try await service.refreshComponents(approvedRoots: [f.widgets]).components.first)
        #expect(linked.managedClaim)
        #expect(!linked.canReviewRemoval)
        #expect(await f.receipts.calls == 0)

        try files.removeItem(at: link)
        let receiptOnly = try #require(try await service.refreshComponents(approvedRoots: [f.widgets]).components.first)
        #expect(receiptOnly.managedClaim)
        #expect(!receiptOnly.canReviewRemoval)
        try files.removeItem(at: receipt)
        let partial = try await service.refreshComponents(approvedRoots: [f.widgets])
        #expect(partial.incomplete)
        #expect(partial.components.first?.canReviewRemoval == false)
    }

    @Test func knownHostAndMalformedOrUnsupportedComponentsRemainProtected() async throws {
        let f = try ComponentFixture()
        let pane = try f.preferencePane("Settings")
        let malformed = try f.widget("Malformed", mainHTML: false)
        let audioRoot = f.library.appendingPathComponent("Audio/Plug-Ins/Components")
        let audio = try f.bundle("Audio", ext: "component", in: audioRoot, id: "test.audio")
        let running = RunningApplicationFact(processID: 42, bundleID: "com.apple.systempreferences")
        let service = f.service(running: [running])
        let list = try await service.refreshComponents(approvedRoots: [f.widgets, f.preferencePanes, audioRoot])
        let copies = Dictionary(uniqueKeysWithValues: list.components.map { ($0.id, $0) })
        #expect(copies[pane.path]?.canReviewRemoval == false)
        #expect(copies[pane.path]?.protectionReason?.contains("running") == true)
        #expect(copies[malformed.path]?.metadataComplete == false)
        #expect(copies[malformed.path]?.canReviewRemoval == false)
        #expect(copies[audio.path]?.format == .audioUnit)
        #expect(copies[audio.path]?.canReviewRemoval == false)
        #expect(await f.receipts.calls == 0)

        let idle = f.service()
        let available = try #require(try await idle.refreshComponents(approvedRoots: [f.preferencePanes]).components.first)
        #expect(available.canReviewRemoval)
        let checked = try #require(try await idle.revalidateComponent(available, approvedRoots: [f.preferencePanes]))
        #expect(checked.ownershipChecked)
        #expect(checked.canReviewRemoval)
    }

    @Test func restoreChecksPortableMetadataAndClaimsAtTheVacantOriginalLocation() async throws {
        let f = try ComponentFixture()
        let widget = try f.widget("Sample")
        let service = f.service()
        let listed = try #require(try await service.refreshComponents(approvedRoots: [f.widgets]).components.first)
        let checked = try #require(try await service.revalidateComponent(listed, approvedRoots: [f.widgets]))
        let fingerprint = try #require(checked.metadataFingerprint)
        let moved = f.trash.appendingPathComponent(widget.lastPathComponent)
        try FileManager.default.moveItem(at: widget, to: moved)
        let unclaimed = try await service.componentRestoreOwnership(trashURL: moved, originalURL: widget,
            format: .legacyWidget, approvedRoots: [f.widgets], expectedMetadataFingerprint: fingerprint)
        #expect(unclaimed == .unclaimed)
        let addresses = await f.receipts.lastPaths
        #expect(addresses.allSatisfy { $0.path == widget.path || $0.path.hasPrefix(widget.path + "/") })
        #expect(!FileManager.default.fileExists(atPath: widget.path))
        await f.receipts.set(.claimed)
        #expect(try await service.componentRestoreOwnership(trashURL: moved, originalURL: widget,
            format: .legacyWidget, approvedRoots: [f.widgets], expectedMetadataFingerprint: fingerprint) == .claimed)
        try Data("changed".utf8).write(to: moved.appendingPathComponent("Widget.html"))
        #expect(try await service.componentRestoreOwnership(trashURL: moved, originalURL: widget,
            format: .legacyWidget, approvedRoots: [f.widgets], expectedMetadataFingerprint: fingerprint) == .unavailable)
    }

    @Test func receiptParserTreatsOnlyExactEmptyReceiptEvidenceAsUnclaimed() throws {
        let f = try ComponentFixture()
        let url = try f.widget("Sample")
        let unclaimed: [String: Any] = ["path": url.path, "path-info": []]
        let claimed: [String: Any] = ["path": url.path, "path-info": [["pkgid": "test.pkg"]]]
        let wrongPath: [String: Any] = ["path": f.root.path, "path-info": []]
        func encode(_ value: [String: Any]) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
        }
        let noReceipt = try encode(unclaimed)
        let existingReceipt = try encode(claimed)
        let unrelatedReceipt = try encode(wrongPath)
        #expect(ComponentPackageReceiptInspector.parse(noReceipt, expected: url) == .unclaimed)
        #expect(ComponentPackageReceiptInspector.parse(existingReceipt, expected: url) == .claimed)
        #expect(ComponentPackageReceiptInspector.parse(unrelatedReceipt, expected: url) == .unavailable)
        #expect(ComponentPackageReceiptInspector.parse(Data(), expected: url) == .unavailable)
    }

    @Test func syntheticComponentScanMeasuresDirectInventoryOverhead() async throws {
        let f = try ComponentFixture()
        for index in 0..<80 {
            let host = try f.app("Category-\(index % 8)/App-\(index)", id: "test.host\(index)")
            if index.isMultiple(of: 2) {
                _ = try f.extensionBundle(in: host, name: "Widget", id: "test.host\(index).widget")
            }
        }
        _ = try f.widget("Standalone")
        let service = f.service()
        _ = try await service.refresh()
        _ = try await service.refreshComponents(approvedRoots: [f.widgets])
        var appTimes: [Double] = []
        var componentTimes: [Double] = []
        for _ in 0..<3 {
            let start = ContinuousClock.now
            let apps = try await service.refresh()
            appTimes.append(Self.milliseconds(ContinuousClock.now - start))
            #expect(apps.applications.count == 80)
            let componentStart = ContinuousClock.now
            let components = try await service.refreshComponents(approvedRoots: [f.widgets])
            componentTimes.append(Self.milliseconds(ContinuousClock.now - componentStart))
            #expect(components.components.count == 41)
            #expect(!components.incomplete)
        }
        print("Component scan fixture (80 apps, 40 embedded widgets, one approved standalone widget), " +
              "median app inventory \(appTimes.sorted()[1]) ms, app + direct component inventory \(componentTimes.sorted()[1]) ms; " +
              "three samples each, synthetic unsigned bundles, zero package queries.")
        #expect(await f.receipts.calls == 0)
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15
    }
}

private actor ComponentReceiptProbe {
    private var result: ComponentReceiptStatus = .unclaimed
    private(set) var calls = 0
    private(set) var lastPaths: [URL] = []

    func set(_ value: ComponentReceiptStatus) { result = value }

    func check(_ paths: [URL]) -> ComponentReceiptStatus {
        calls += 1
        lastPaths = paths
        return result
    }
}

private final class ComponentFixture {
    let root = URL.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    let receipts = ComponentReceiptProbe()
    var apps: URL { root.appendingPathComponent("Applications") }
    var home: URL { root.appendingPathComponent("Home") }
    var library: URL { home.appendingPathComponent("Library") }
    var widgets: URL { library.appendingPathComponent("Widgets") }
    var preferencePanes: URL { library.appendingPathComponent("PreferencePanes") }
    var trash: URL { root.appendingPathComponent(".Trash") }
    var prefix: URL { root.appendingPathComponent("Homebrew") }

    init() throws {
        for directory in [apps, widgets, preferencePanes, trash] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func service(prefixes: [URL] = [], running: [RunningApplicationFact] = []) -> InstalledAppsService {
        let probe = receipts
        return InstalledAppsService(roots: [apps], prefixes: prefixes, supportHome: home, runningApplications: { running },
                                    componentReceiptCheck: { await probe.check($0) })
    }

    func app(_ name: String, id: String, in parent: URL? = nil) throws -> URL {
        let url = (parent ?? apps).appendingPathComponent(name + ".app")
        let executable = url.appendingPathComponent("Contents/MacOS/Sample")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        try writeInfo(["CFBundleIdentifier": id, "CFBundleExecutable": "Sample", "CFBundleVersion": "1",
                       "CFBundleShortVersionString": "1.0"], at: url.appendingPathComponent("Contents/Info.plist"))
        return url
    }

    func extensionBundle(in app: URL, name: String, id: String) throws -> URL {
        let url = app.appendingPathComponent("Contents/PlugIns/\(name).appex")
        try writeInfo(["CFBundleIdentifier": id, "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
                       "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"]],
                      at: url.appendingPathComponent("Contents/Info.plist"))
        return url
    }

    func widget(_ name: String, in parent: URL? = nil, mainHTML: Bool = true) throws -> URL {
        let url = (parent ?? widgets).appendingPathComponent(name + ".wdgt")
        var info: [String: Any] = ["CFBundleIdentifier": "test.widget.\(name)", "CFBundleVersion": "1",
                                   "CFBundleShortVersionString": "1.0"]
        if mainHTML { info["MainHTML"] = "Widget.html" }
        try writeInfo(info, at: url.appendingPathComponent("Info.plist"))
        if mainHTML { try Data("<html></html>".utf8).write(to: url.appendingPathComponent("Widget.html")) }
        return url
    }

    func preferencePane(_ name: String) throws -> URL {
        let url = preferencePanes.appendingPathComponent(name + ".prefPane")
        let executable = url.appendingPathComponent("Contents/MacOS/Pane")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        try writeInfo(["CFBundleIdentifier": "test.pane.\(name)", "CFBundleExecutable": "Pane",
                       "NSPrincipalClass": "SamplePane", "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0"],
                      at: url.appendingPathComponent("Contents/Info.plist"))
        return url
    }

    func bundle(_ name: String, ext: String, in parent: URL, id: String) throws -> URL {
        let url = parent.appendingPathComponent(name + "." + ext)
        try writeInfo(["CFBundleIdentifier": id, "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0"],
                      at: url.appendingPathComponent("Contents/Info.plist"))
        return url
    }

    private func writeInfo(_ info: [String: Any], at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: url)
    }
}
