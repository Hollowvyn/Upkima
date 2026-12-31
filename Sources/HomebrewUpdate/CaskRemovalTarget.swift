import AppKit
import Darwin
import Foundation

package enum CaskRemovalState: String, Codable, Equatable, Sendable {
    case absent, present, changedOrUnknown
}

/// The command result and observed filesystem outcomes are independent. A
/// successful exit alone does not establish that the reviewed copy was removed.
package struct CaskRemovalResult: Codable, Equatable, Sendable {
    package let bundle: CaskRemovalState
    package let installationRecord: CaskRemovalState
    package let commandSucceeded: Bool

    package init(bundle: CaskRemovalState, installationRecord: CaskRemovalState, commandSucceeded: Bool) {
        self.bundle = bundle
        self.installationRecord = installationRecord
        self.commandSucceeded = commandSucceeded
    }

    package var verified: Bool { commandSucceeded && bundle == .absent && installationRecord == .absent }

    package var message: String {
        if verified { return "Homebrew removed the reviewed application and its installation record." }
        let command = commandSucceeded ? "Homebrew finished." : "Homebrew reported a failure."
        let bundleMessage: String
        switch bundle {
        case .absent: bundleMessage = "The reviewed app location is empty."
        case .present: bundleMessage = "The reviewed app remains installed."
        case .changedOrUnknown: bundleMessage = "The app changed or its location could not be verified."
        }
        let recordMessage: String
        switch installationRecord {
        case .absent: recordMessage = "The installation record is absent."
        case .present: recordMessage = "The installation record is still present."
        case .changedOrUnknown: recordMessage = "The installation record changed or could not be verified."
        }
        return [command, bundleMessage, recordMessage].joined(separator: " ")
    }
}

/// Opaque approval evidence for one exact app, receipt, link and brew binary.
/// Create this before showing the separate managed-uninstall confirmation.
package struct CaskRemovalReview: Equatable, Sendable {
    fileprivate let target: CaskRemovalTarget
    fileprivate let evidence: RemovalEvidence

    package var brew: URL { target.brew }
    package var token: String { target.token }
    package var app: URL { target.app }
    package var installed: String { target.installed }
    package var summary: String {
        "Homebrew will uninstall \(token) from \(app.path) and remove its installation record. Associated files require a separate review. Upkima cannot undo this managed uninstall."
    }
}

package struct CaskRemovalTarget: Equatable, Sendable {
    let brew: URL
    let token: String
    let app: URL
    let installed: String
    let bundleID: String
    let current: String
    let build: String

    package init(brew: URL, token: String, app: URL, installed: String, bundleID: String, current: String, build: String) {
        self.brew = brew
        self.token = token
        self.app = app
        self.installed = installed
        self.bundleID = bundleID
        self.current = current
        self.build = build
    }

    package enum Problem: LocalizedError {
        case changed, unavailable, unsafe, running

        package var errorDescription: String? {
            switch self {
            case .changed: "The reviewed app or Homebrew installation changed. Review it again before removing it."
            case .unavailable: "Homebrew could not confirm the installed cask. Review manual removal options."
            case .unsafe: "This cask has installation or removal steps that require separate manual review."
            case .running: "The application is still running. Quit it before removing it."
            }
        }
    }

    package func review() async throws -> CaskRemovalReview {
        try await review(root: URL(fileURLWithPath: "/"))
    }

    package func uninstall(
        _ review: CaskRemovalReview, validateCopy: @escaping @Sendable () async throws -> Bool
    ) async throws -> CaskRemovalResult {
        try await uninstall(review, root: URL(fileURLWithPath: "/"), isRunning: {
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains { !$0.isTerminated }
        }, validateCopy: validateCopy)
    }

    // Explicit synthetic roots and process checks keep regressions isolated.
    func review(root: URL) async throws -> CaskRemovalReview {
        try Task.checkCancellation()
        let evidence = try localEvidence(root: root)
        try await verifyNamedCask()
        guard try localEvidence(root: root) == evidence else { throw Problem.changed }
        return CaskRemovalReview(target: self, evidence: evidence)
    }

    func uninstall(
        _ review: CaskRemovalReview, root: URL, isRunning: () -> Bool,
        validateCopy: () async throws -> Bool
    ) async throws -> CaskRemovalResult {
        try Task.checkCancellation()
        guard review.target == self, try localEvidence(root: root) == review.evidence else { throw Problem.changed }
        try await verifyNamedCask()
        guard !isRunning() else { throw Problem.running }
        // The caller refreshes inventory, ownership and helper state after
        // Homebrew's potentially slow metadata check. Re-read the exact
        // filesystem review immediately before launching the command.
        guard try await validateCopy(), try localEvidence(root: root) == review.evidence else { throw Problem.changed }
        guard !isRunning() else { throw Problem.running }
        try Task.checkCancellation()
        let succeeded: Bool
        do {
            _ = try await BrewCommand.caskUninstall(token).run(brew: brew)
            succeeded = true
        } catch is CancellationError {
            // BrewCommand checks cancellation before launch and waits for an
            // already-started mutation to finish.
            throw CancellationError()
        } catch {
            succeeded = false
        }
        return CaskRemovalResult(bundle: bundleState(review.evidence),
                                 installationRecord: recordState(review.evidence),
                                 commandSucceeded: succeeded)
    }

    private var caskroom: URL {
        brew.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Caskroom")
    }
    private var room: URL { caskroom.appendingPathComponent(token) }
    private var versionDirectory: URL { room.appendingPathComponent(installed) }
    private var link: URL { versionDirectory.appendingPathComponent(app.lastPathComponent) }
    private var metadataDirectory: URL { room.appendingPathComponent(".metadata") }
    private var receipt: URL { metadataDirectory.appendingPathComponent("INSTALL_RECEIPT.json") }
    private var config: URL { metadataDirectory.appendingPathComponent("config.json") }

    private struct Info: Decodable {
        let CFBundleIdentifier, CFBundleShortVersionString, CFBundleVersion, CFBundleExecutable: String
    }

    private func localEvidence(root: URL) throws -> RemovalEvidence {
        guard !bundleID.isEmpty, bundleID != "local.FolderRules.app", !current.isEmpty, !build.isEmpty,
              CaskTarget.owns(brew: brew, token: token, app: app, installed: installed, root: root),
              !FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/_MASReceipt/receipt").path),
              let appInfo = Stamp.readMetadata(app.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListDecoder().decode(Info.self, from: appInfo.data),
              info.CFBundleIdentifier == bundleID, info.CFBundleShortVersionString == current,
              info.CFBundleVersion == build, safeComponent(info.CFBundleExecutable),
              let appStamp = Stamp.read(app, kind: S_IFDIR),
              let parentStamp = Stamp.read(app.deletingLastPathComponent(), kind: S_IFDIR),
              let brewStamp = Stamp.read(brew.resolvingSymlinksInPath(), kind: S_IFREG),
              let caskroomStamp = Stamp.read(caskroom, kind: S_IFDIR),
              let roomStamp = Stamp.read(room, kind: S_IFDIR),
              let versionStamp = Stamp.read(versionDirectory, kind: S_IFDIR),
              let metadataStamp = Stamp.read(metadataDirectory, kind: S_IFDIR),
              let linkStamp = Stamp.read(link, kind: S_IFLNK),
              let receiptData = Stamp.readMetadata(receipt),
              let configData = Stamp.readMetadata(config),
              let receiptObject = try? JSONSerialization.jsonObject(with: receiptData.data) as? [String: Any],
              let artifacts = receiptObject["uninstall_artifacts"] as? [[String: Any]]
        else { throw Problem.changed }
        let executable = app.appendingPathComponent("Contents/MacOS/\(info.CFBundleExecutable)")
        guard let executableStamp = Stamp.read(executable, kind: S_IFREG),
              FileManager.default.isExecutableFile(atPath: executable.path) else { throw Problem.changed }
        guard supportsRemoval(artifacts), hasOnlyReviewedInstallation() else { throw Problem.unsafe }

        // Validate the same receipt and app after gathering all review evidence.
        guard CaskTarget.owns(brew: brew, token: token, app: app, installed: installed, root: root),
              Stamp.read(app, kind: S_IFDIR) == appStamp,
              Stamp.read(link, kind: S_IFLNK) == linkStamp else { throw Problem.changed }
        return RemovalEvidence(app: appStamp, parent: parentStamp, brew: brewStamp, caskroom: caskroomStamp,
                               room: roomStamp, versionDirectory: versionStamp, metadataDirectory: metadataStamp,
                               link: linkStamp, receipt: receiptData, config: configData, appInfo: appInfo, executable: executableStamp)
    }

    /// The named uninstall must not act on another version or an unexpected
    /// artifact within this token's installation directory.
    private func hasOnlyReviewedInstallation() -> Bool {
        let files = FileManager.default
        guard let versions = try? files.contentsOfDirectory(atPath: room.path),
              let entries = try? files.contentsOfDirectory(atPath: versionDirectory.path) else { return false }
        return Set(versions.filter { !$0.hasPrefix(".") }) == [installed] &&
            Set(entries.filter { !$0.hasPrefix(".") }) == [app.lastPathComponent]
    }

    private func verifyNamedCask() async throws {
        let data: Data
        do { data = try await BrewCommand.caskInfo(token).run(brew: brew) }
        catch {
            try Task.checkCancellation()
            throw Problem.unavailable
        }
        guard let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let casks = result["casks"] as? [[String: Any]], casks.count == 1, let cask = casks.first,
              cask["tap"] as? String == "homebrew/cask", cask["token"] as? String == token,
              cask["full_token"] as? String == token, cask["installed"] as? String == installed,
              cask["bundle_short_version"] as? String == current, cask["pinned"] as? Bool == false
        else { throw Problem.unavailable }
        guard cask["caveats"] is NSNull,
              let dependencies = cask["depends_on"] as? [String: Any],
              dependencies.keys.allSatisfy({ ["macos", "arch"].contains($0) }),
              let artifacts = cask["artifacts"] as? [[String: Any]], supportsRemoval(artifacts)
        else { throw Problem.unsafe }
    }

    /// Only the single app bundle and an optional ordinary quit of that same
    /// app are predictable. A cask may declare optional zap metadata; the
    /// command never passes the flag that would invoke it.
    private func supportsRemoval(_ artifacts: [[String: Any]]) -> Bool {
        var foundApp = false
        for artifact in artifacts {
            if let names = artifact["app"] as? [String] {
                guard !foundApp, names == [app.lastPathComponent],
                      Set(artifact.keys).isSubset(of: ["app", "target"]) else { return false }
                if let target = artifact["target"], target as? String != app.path { return false }
                foundApp = true
            } else if let actions = artifact["uninstall"] as? [[String: Any]] {
                guard artifact.count == 1, actions.allSatisfy(isSelfQuit) else { return false }
            } else {
                guard artifact.count == 1, artifact["zap"] != nil else { return false }
            }
        }
        return foundApp
    }

    private func isSelfQuit(_ action: [String: Any]) -> Bool {
        guard action.count == 1 else { return false }
        if let quit = action["quit"] as? String { return quit == bundleID }
        guard let quits = action["quit"] as? [String], !quits.isEmpty else { return false }
        return quits.allSatisfy { $0 == bundleID }
    }

    private func safeComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.utf8.contains(0)
    }

    private func bundleState(_ evidence: RemovalEvidence) -> CaskRemovalState {
        let state = childState(app, expected: evidence.app, parent: app.deletingLastPathComponent(),
                               parentStamp: evidence.parent, expectedParent: true)
        guard state == .present else { return state }
        guard let info = Stamp.readMetadata(app.appendingPathComponent("Contents/Info.plist")),
              info == evidence.appInfo,
              let values = try? PropertyListDecoder().decode(Info.self, from: info.data),
              safeComponent(values.CFBundleExecutable),
              Stamp.read(app.appendingPathComponent("Contents/MacOS/\(values.CFBundleExecutable)"), kind: S_IFREG) == evidence.executable,
              Stamp.read(app, kind: S_IFDIR) == evidence.app else { return .changedOrUnknown }
        return .present
    }

    private func recordState(_ evidence: RemovalEvidence) -> CaskRemovalState {
        guard evidence.caskroom.matchesDirectory(caskroom) else { return .changedOrUnknown }
        switch Stamp.probe(room) {
        case .absent:
            return evidence.caskroom.matchesDirectory(caskroom) ? .absent : .changedOrUnknown
        case let .present(stamp):
            guard stamp.sameObject(as: evidence.room), stamp.matchesDirectory(room) else { return .changedOrUnknown }
        case .unknown:
            return .changedOrUnknown
        }
        let receiptState = childState(receipt, expected: evidence.receipt.stamp, parent: metadataDirectory,
                                      parentStamp: evidence.metadataDirectory, expectedParent: false)
        let linkState = childState(link, expected: evidence.link, parent: versionDirectory,
                                   parentStamp: evidence.versionDirectory, expectedParent: false)
        guard evidence.room.matchesDirectory(room), evidence.caskroom.matchesDirectory(caskroom),
              receiptState != .changedOrUnknown, linkState != .changedOrUnknown else { return .changedOrUnknown }
        if receiptState == .absent && linkState == .absent {
            // A remaining or newly installed version directory is itself
            // unresolved installation evidence even if the old link is gone.
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: room.path),
                  entries.allSatisfy({ $0.hasPrefix(".") }),
                  evidence.room.matchesDirectory(room) else { return .changedOrUnknown }
            return .absent
        }
        guard receiptState == .present, linkState == .present, hasOnlyReviewedInstallation(),
              Stamp.readMetadata(receipt) == evidence.receipt, Stamp.readMetadata(config) == evidence.config,
              Stamp.read(link, kind: S_IFLNK) == evidence.link,
              evidence.room.matchesDirectory(room) else { return .changedOrUnknown }
        return .present
    }

    /// An inaccessible/replaced parent is not proof that a child went away.
    private func childState(
        _ url: URL, expected: Stamp, parent: URL, parentStamp: Stamp, expectedParent: Bool
    ) -> CaskRemovalState {
        switch Stamp.probe(parent) {
        case .absent:
            return expectedParent ? .changedOrUnknown : .absent
        case let .present(stamp):
            guard stamp.sameObject(as: parentStamp), stamp.matchesDirectory(parent) else { return .changedOrUnknown }
        case .unknown:
            return .changedOrUnknown
        }
        let state: CaskRemovalState
        switch Stamp.probe(url) {
        case .absent: state = .absent
        case let .present(stamp): state = stamp == expected ? .present : .changedOrUnknown
        case .unknown: state = .changedOrUnknown
        }
        return parentStamp.matchesDirectory(parent) ? state : .changedOrUnknown
    }
}

fileprivate struct RemovalEvidence: Equatable, Sendable {
    let app, parent, brew, caskroom, room, versionDirectory, metadataDirectory, link: Stamp
    let receipt, config, appInfo: StampedData
    let executable: Stamp
}

fileprivate struct StampedData: Equatable, Sendable {
    let stamp: Stamp
    let data: Data
}

/// A replacement with the same path or version cannot inherit review evidence.
fileprivate struct Stamp: Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let bornSeconds, bornNanos: Int
    let mode: UInt16
    let owner, group: UInt32
    let size: Int64
    let modificationSeconds, modificationNanos, changeSeconds, changeNanos: Int

    init(_ metadata: stat) {
        device = metadata.st_dev
        inode = metadata.st_ino
        bornSeconds = metadata.st_birthtimespec.tv_sec
        bornNanos = metadata.st_birthtimespec.tv_nsec
        mode = metadata.st_mode
        owner = metadata.st_uid
        group = metadata.st_gid
        size = metadata.st_size
        modificationSeconds = metadata.st_mtimespec.tv_sec
        modificationNanos = metadata.st_mtimespec.tv_nsec
        changeSeconds = metadata.st_ctimespec.tv_sec
        changeNanos = metadata.st_ctimespec.tv_nsec
    }

    enum Probe {
        case absent, present(Stamp), unknown
    }

    static func probe(_ url: URL) -> Probe {
        guard url.isFileURL else { return .unknown }
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0 else { return errno == ENOENT ? .absent : .unknown }
        return .present(Stamp(metadata))
    }

    static func read(_ url: URL, kind: mode_t) -> Self? {
        guard case let .present(stamp) = probe(url), stamp.mode & S_IFMT == kind else { return nil }
        if kind != S_IFLNK && url.resolvingSymlinksInPath().path != url.path { return nil }
        return stamp
    }

    static func readMetadata(_ url: URL) -> StampedData? {
        guard let before = read(url, kind: S_IFREG),
              let data = CaskTarget.readFile(url),
              read(url, kind: S_IFREG) == before else { return nil }
        return StampedData(stamp: before, data: data)
    }

    func sameObject(as other: Self) -> Bool {
        device == other.device && inode == other.inode && bornSeconds == other.bornSeconds &&
            bornNanos == other.bornNanos && mode == other.mode && owner == other.owner && group == other.group
    }

    func matchesDirectory(_ url: URL) -> Bool {
        guard let current = Self.read(url, kind: S_IFDIR) else { return false }
        return sameObject(as: current)
    }
}
