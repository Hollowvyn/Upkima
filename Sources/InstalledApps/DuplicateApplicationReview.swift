import DiskArbitration
import FileSafety
import Foundation

package enum DuplicateCopyRole: String, Codable, CaseIterable, Equatable, Sendable {
    case installed, possibleBackup, development, externalVolume, mountedDiskImage, networkVolume
    case trash, system, embedded, additionalLocation, unknown

    package var title: String {
        switch self {
        case .installed: "Installed application"
        case .possibleBackup: "Possible backup"
        case .development: "Development build"
        case .externalVolume: "External volume"
        case .mountedDiskImage: "Mounted disk image"
        case .networkVolume: "Network volume"
        case .trash: "Trash"
        case .system: "System application"
        case .embedded: "Embedded application"
        case .additionalLocation: "Additional location"
        case .unknown: "Unverified location"
        }
    }
}

package enum DuplicateEdition: String, Codable, CaseIterable, Equatable, Sendable {
    case stable, beta, canary, preview, development, unknown

    package var title: String {
        switch self {
        case .stable: "Stable"
        case .beta: "Beta"
        case .canary: "Canary"
        case .preview: "Preview"
        case .development: "Development edition"
        case .unknown: "Unknown edition"
        }
    }
}

package enum DuplicateGroupKind: String, Codable, Equatable, Sendable {
    case verifiedCopies, separateEditions, ambiguous

    package var title: String {
        switch self {
        case .verifiedCopies: "Corroborated copies"
        case .separateEditions: "Separate editions"
        case .ambiguous: "Potential duplicates"
        }
    }
}

package enum DuplicateIdentityEvidence: String, Codable, CaseIterable, Hashable, Sendable {
    case bundleIdentifier, signingTeam, signingIdentifier, executableName, displayFamily, appGroup, caskClaim

    package var title: String {
        switch self {
        case .bundleIdentifier: "Bundle identifier"
        case .signingTeam: "Signing team"
        case .signingIdentifier: "Signing identifier"
        case .executableName: "Executable name"
        case .displayFamily: "Application family"
        case .appGroup: "Shared app-group declaration"
        case .caskClaim: "Verified cask evidence"
        }
    }
}

package enum DuplicateVolumeKind: String, Codable, Equatable, Sendable {
    case internalVolume, externalVolume, diskImage, networkVolume, unknown
}

package struct DuplicateVolumeEvidence: Equatable, Sendable {
    package let kind: DuplicateVolumeKind
    package let mountURL: URL?
    package let readOnly: Bool?
    package let device: Int32?

    package static let internalWritable = Self(kind: .internalVolume, readOnly: false)

    package init(kind: DuplicateVolumeKind, mountURL: URL? = nil, readOnly: Bool? = nil, device: Int32? = nil) {
        self.kind = kind
        self.mountURL = mountURL
        self.readOnly = readOnly
        self.device = device
    }
}

enum DuplicateVolumeInspector {
    static func inspect(_ app: InstalledApplication) -> DuplicateVolumeEvidence {
        let device = app.identity?.device
        guard let values = try? app.url.resourceValues(forKeys: [
            .volumeURLKey, .volumeIsInternalKey, .volumeIsLocalKey, .volumeIsReadOnlyKey
        ]) else { return DuplicateVolumeEvidence(kind: .unknown, device: device) }
        let mount = values.volume
        let kind: DuplicateVolumeKind
        if values.volumeIsLocal == false {
            kind = .networkVolume
        } else if let mount, !["/", "/System/Volumes/Data"].contains(mount.path), diskImage(mount) {
            kind = .diskImage
        } else if values.volumeIsInternal == true && values.volumeIsLocal == true {
            kind = .internalVolume
        } else if values.volumeIsInternal == false && values.volumeIsLocal == true {
            kind = .externalVolume
        } else {
            kind = .unknown
        }
        return DuplicateVolumeEvidence(kind: kind, mountURL: mount, readOnly: values.volumeIsReadOnly, device: device)
    }

    /// Explicit disk description evidence only. A generic read-only or
    /// virtual volume is not enough to claim that it came from a disk image.
    private static func diskImage(_ mount: URL) -> Bool {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, mount as CFURL),
              let description = DADiskCopyDescription(disk) as? [String: Any] else { return false }
        let labels = [description[kDADiskDescriptionDeviceProtocolKey as String] as? String,
                      description[kDADiskDescriptionDeviceModelKey as String] as? String].compactMap { $0 }
        return labels.contains { $0.localizedCaseInsensitiveContains("disk image") }
    }
}

package struct DuplicateApplicationCopy: Identifiable, Equatable, Sendable {
    package var id: String { application.id }
    package let application: InstalledApplication
    package let role: DuplicateCopyRole
    package let edition: DuplicateEdition
    package let volume: DuplicateVolumeEvidence
    package let evidence: Set<DuplicateIdentityEvidence>
    package let roleReason: String
    package let protectionReason: String?
    package let isViableRetainedCopy: Bool

    package var canReviewRemoval: Bool { protectionReason == nil }
}

package struct DuplicateApplicationGroup: Identifiable, Equatable, Sendable {
    package let id: String
    package let name: String
    package let kind: DuplicateGroupKind
    package let copies: [DuplicateApplicationCopy]
    package let recommendedRetainedCopyID: String?
    package let recommendationReason: String
    package let complete: Bool
}

package struct DuplicateReviewSnapshot: Sendable {
    package let groups: [DuplicateApplicationGroup]
    package let incomplete: Bool
    package let unreadableRoots: [URL]
    package let discoveredAt: Date

    package init(groups: [DuplicateApplicationGroup], incomplete: Bool = false, unreadableRoots: [URL] = [],
                 discoveredAt: Date = Date()) {
        self.groups = groups
        self.incomplete = incomplete
        self.unreadableRoots = unreadableRoots
        self.discoveredAt = discoveredAt
    }
}

/// A duplicate decision binds one exact removable bundle and a distinct viable
/// retained copy. Its evidence is renewed before every effect, never inferred
/// from filename, marketing version ordering or an unchecked UI selection.
package struct DuplicateRemovalProof: Equatable, Sendable {
    package let groupID: String
    package let target: InstalledApplication
    package let retained: InstalledApplication
    package let targetRole: DuplicateCopyRole
    package let retainedRole: DuplicateCopyRole
    package let edition: DuplicateEdition
    package let evidence: Set<DuplicateIdentityEvidence>
    package let observedAt: Date
    package let groupCopies: [InstalledApplication]
    package let targetStamp: ApplicationDataIdentity
    package let retainedStamp: ApplicationDataIdentity
    package let targetExecutableStamp: ApplicationDataIdentity
    package let retainedExecutableStamp: ApplicationDataIdentity
    package let targetInfoStamp: ApplicationDataIdentity
    package let retainedInfoStamp: ApplicationDataIdentity
    let targetVolume: DuplicateVolumeEvidence
    let retainedVolume: DuplicateVolumeEvidence

    package func matchesReviewedProof(_ other: Self) -> Bool {
        groupID == other.groupID && target.matchesReviewedCopy(other.target) &&
            retained.matchesReviewedCopy(other.retained) && targetRole == other.targetRole &&
            retainedRole == other.retainedRole && edition == other.edition && evidence == other.evidence &&
            targetVolume == other.targetVolume && retainedVolume == other.retainedVolume &&
            targetStamp == other.targetStamp && retainedStamp == other.retainedStamp &&
            targetExecutableStamp == other.targetExecutableStamp && retainedExecutableStamp == other.retainedExecutableStamp &&
            targetInfoStamp == other.targetInfoStamp && retainedInfoStamp == other.retainedInfoStamp &&
            groupCopies.count == other.groupCopies.count &&
            zip(groupCopies, other.groupCopies).allSatisfy { pair in pair.0.matchesReviewedCopy(pair.1) }
    }
}

struct DuplicateApplicationReview: Sendable {
    let snapshot: InstalledAppsSnapshot
    let volumeEvidence: @Sendable (InstalledApplication) -> DuplicateVolumeEvidence

    private static let editions = ["stable", "beta", "canary", "preview", "nightly", "dev", "debug",
                                   "developer", "insider", "insiders", "alpha", "experimental", "rc"]

    func groups() -> DuplicateReviewSnapshot {
        let apps = snapshot.applications.filter { !$0.bundleID.isEmpty }
        let byID = Dictionary(grouping: apps) { $0.bundleID.lowercased() }
        var groups: [DuplicateApplicationGroup] = []
        var included = Set<String>()
        for (identifier, candidates) in byID where candidates.count > 1 {
            let members = distinctCopies(candidates)
            guard members.count > 1 else { continue }
            let editions = Set(members.map(Self.edition))
            let kind: DuplicateGroupKind
            if editions.count > 1 && !editions.contains(.unknown) {
                kind = .separateEditions
            } else if editions.count == 1 && !editions.contains(.unknown) && Self.corroboratedGroup(members) {
                kind = .verifiedCopies
            } else {
                kind = .ambiguous
            }
            groups.append(makeGroup(id: "copies:" + identifier, kind: kind, members: members))
            included.formUnion(members.map(\.id))
        }

        // Related edition identifiers are shown as possible independent
        // installations, never a basis for duplicate removal.
        let remaining = apps.filter { !included.contains($0.id) }
        let byFamily = Dictionary(grouping: remaining) { Self.familyIdentifier($0.bundleID) }
        for (identifier, candidates) in byFamily where candidates.count > 1 {
            let members = distinctCopies(candidates)
            guard Set(members.map { $0.bundleID.lowercased() }).count > 1,
                  members.contains(where: { ![DuplicateEdition.stable, .unknown].contains(Self.edition($0)) }),
                  Self.relatedEditionFamily(members) else { continue }
            groups.append(makeGroup(id: "editions:" + identifier, kind: .separateEditions, members: members))
        }
        let ordered = groups.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        return DuplicateReviewSnapshot(groups: ordered, incomplete: snapshot.incomplete,
                                       unreadableRoots: snapshot.unreadableRoots, discoveredAt: snapshot.discoveredAt)
    }

    func proof(groupID: String, targetID: String, retainedID: String) -> DuplicateRemovalProof? {
        guard targetID != retainedID,
              groupID.hasPrefix("copies:"),
              let group = copiesGroup(identifier: String(groupID.dropFirst("copies:".count))),
              group.complete, group.kind == .verifiedCopies,
              let target = group.copies.first(where: { $0.id == targetID }),
              let retained = group.copies.first(where: { $0.id == retainedID }),
              target.canReviewRemoval, retained.isViableRetainedCopy,
              let targetIdentity = target.application.identity, let retainedIdentity = retained.application.identity,
              targetIdentity != retainedIdentity,
              target.edition == retained.edition,
              Self.corroborated(target.application, retained.application),
              let targetStamps = Self.exactStamps(target.application),
              let retainedStamps = Self.exactStamps(retained.application) else { return nil }
        return DuplicateRemovalProof(groupID: group.id, target: target.application, retained: retained.application,
            targetRole: target.role, retainedRole: retained.role, edition: target.edition,
            evidence: Self.evidence(target.application, retained.application), observedAt: snapshot.discoveredAt,
            groupCopies: group.copies.map(\.application).sorted { $0.id < $1.id },
            targetStamp: targetStamps.root, retainedStamp: retainedStamps.root,
            targetExecutableStamp: targetStamps.executable, retainedExecutableStamp: retainedStamps.executable,
            targetInfoStamp: targetStamps.info, retainedInfoStamp: retainedStamps.info,
            targetVolume: target.volume, retainedVolume: retained.volume)
    }

    private func copiesGroup(identifier: String) -> DuplicateApplicationGroup? {
        let members = distinctCopies(snapshot.applications.filter { $0.bundleID.lowercased() == identifier })
        guard members.count > 1 else { return nil }
        let editions = Set(members.map(Self.edition))
        guard editions.count == 1, !editions.contains(.unknown), Self.corroboratedGroup(members) else { return nil }
        return makeGroup(id: "copies:" + identifier, kind: .verifiedCopies, members: members)
    }

    private func distinctCopies(_ candidates: [InstalledApplication]) -> [InstalledApplication] {
        var paths = Set<String>()
        var identities = Set<ApplicationFileIdentity>()
        return candidates.sorted { $0.id < $1.id }.filter { app in
            guard paths.insert(app.id).inserted else { return false }
            if let identity = app.identity { return identities.insert(identity).inserted }
            return true
        }
    }

    private func makeGroup(id: String, kind: DuplicateGroupKind,
                           members: [InstalledApplication]) -> DuplicateApplicationGroup {
        let complete = !snapshot.incomplete && members.allSatisfy { $0.identity != nil && $0.metadataComplete }
        var copies: [DuplicateApplicationCopy] = []
        // Use a stable comparison member for the displayed evidence. The
        // reviewed target/retained pair receives its own independent evidence.
        // This keeps large approved directories from creating a quadratic scan.
        for (index, app) in members.enumerated() {
            let volume = volumeEvidence(app)
            let (role, roleReason) = Self.role(app, volume: volume)
            let reference = index == 0 ? members[1] : members[0]
            let evidence = Self.evidence(app, reference)
            let exact = complete && (role == .installed || (role == .additionalLocation && app.location == .approvedDrop)) &&
                Self.exactStamps(app) != nil
            let viable = exact && role == .installed && Self.viable(app, volume: volume)
            let reason = protection(app, kind: kind, complete: complete, role: role, volume: volume, exact: exact)
            copies.append(DuplicateApplicationCopy(application: app, role: role, edition: Self.edition(app), volume: volume,
                                                       evidence: evidence, roleReason: roleReason,
                                                       protectionReason: reason, isViableRetainedCopy: viable))
        }
        // Even an eligible bundle cannot be proposed if no distinct viable
        // installed copy in this group's edition could be retained.
        let viableCount = copies.filter(\.isViableRetainedCopy).count
        copies = copies.map { copy in
            guard copy.canReviewRemoval, viableCount <= (copy.isViableRetainedCopy ? 1 : 0) else { return copy }
            return DuplicateApplicationCopy(application: copy.application, role: copy.role, edition: copy.edition,
                volume: copy.volume, evidence: copy.evidence, roleReason: copy.roleReason,
                protectionReason: "No other verified installed copy can be retained.", isViableRetainedCopy: copy.isViableRetainedCopy)
        }
        let (recommended, reason) = recommendation(copies, kind: kind, complete: complete)
        let name = recommended.flatMap { id in copies.first { $0.id == id }?.application.name }
            ?? members.first.map { ApplicationDataDiscovery.familyName($0.name) } ?? id
        return DuplicateApplicationGroup(id: id, name: name, kind: kind, copies: copies,
                                         recommendedRetainedCopyID: recommended, recommendationReason: reason, complete: complete)
    }

    private func protection(_ app: InstalledApplication, kind: DuplicateGroupKind, complete: Bool,
                            role: DuplicateCopyRole, volume: DuplicateVolumeEvidence, exact: Bool) -> String? {
        guard complete else { return "The application inventory is incomplete. Review discovery access and scan again." }
        guard kind == .verifiedCopies else { return "These copies may be independent editions or their identity evidence is ambiguous." }
        guard role == .installed || (role == .additionalLocation && app.location == .approvedDrop) else {
            return "This copy is in a backup, development, system, external or otherwise unverified location."
        }
        guard volume.kind == .internalVolume, volume.readOnly == false else {
            return "The copy's writable internal volume could not be verified."
        }
        guard exact else { return "This copy's bundle, Info.plist or executable could not be verified in place." }
        guard app.source == .manual, app.isUserControlledCopy, app.homebrewLinks.isEmpty, !app.fromStore, !app.hasUpdater,
              app.hasExecutable, app.metadataComplete else {
            return "This copy needs its supported managed or vendor removal method, or its ownership is uncertain."
        }
        guard !app.running, !snapshot.runningApplications.contains(where: { fact in
            if let bundle = fact.bundleID, app.helperBundleIDs.contains(where: { $0.caseInsensitiveCompare(bundle) == .orderedSame }) { return true }
            if let bundle = fact.bundleID, fact.url == nil, bundle.caseInsensitiveCompare(app.bundleID) == .orderedSame { return true }
            return [fact.url, fact.executableURL].compactMap { $0 }.contains {
                ApplicationPathProtection.userProtectionReason(for: $0.path, userProtectedDirectories: [app.url.path]) != nil
            }
        }) else { return "This application copy or a related helper is running. Close it and review again." }
        if let reason = ApplicationCleanerProtection.intrinsicReason(for: app) { return reason }
        return nil
    }

    private func recommendation(_ copies: [DuplicateApplicationCopy], kind: DuplicateGroupKind,
                                complete: Bool) -> (String?, String) {
        guard complete else { return (nil, "Finish a complete application scan before choosing a copy to keep.") }
        guard kind == .verifiedCopies else { return (nil, "Review the identity and edition evidence. Independent editions can be legitimate.") }
        let viable = copies.filter(\.isViableRetainedCopy)
        let running = copies.filter { $0.application.running }
        if running.count == 1, running[0].isViableRetainedCopy {
            return (running[0].id, "This verified installed copy is currently running.")
        }
        if !running.isEmpty {
            return (nil, "A different or multiple copies are running. Review their locations before choosing one to keep.")
        }
        let managed = viable.filter {
            $0.application.source == .homebrew || $0.application.source == .appStore
        }
        if managed.count == 1 {
            return (managed[0].id, "This installed copy has the single verified Homebrew or App Store installation source.")
        }
        if viable.count == 1 {
            return (viable[0].id, "This is the only verified conventional installed copy in the group.")
        }
        return (nil, viable.isEmpty ? "No verified installed copy can be recommended." :
            "Several verified copies remain. Choose the installation you actively use.")
    }

    private static func exactStamps(_ app: InstalledApplication) -> (root: ApplicationDataIdentity, executable: ApplicationDataIdentity, info: ApplicationDataIdentity)? {
        guard let root = ApplicationDataIdentity.read(at: app.url), root.isDirectory, root.file == app.identity,
              let executable = app.executableURL, executable.path.hasPrefix(app.url.path + "/"),
              let binary = ApplicationDataIdentity.read(at: executable), !binary.isDirectory,
              FileManager.default.isExecutableFile(atPath: executable.path),
              let info = ApplicationDataIdentity.read(at: app.url.appendingPathComponent("Contents/Info.plist")),
              !info.isDirectory, ApplicationDataIdentity.read(at: app.url) == root else { return nil }
        return (root, binary, info)
    }

    private static func viable(_ app: InstalledApplication, volume: DuplicateVolumeEvidence) -> Bool {
        guard app.identity != nil, app.metadataComplete, app.hasExecutable,
              volume.kind == .internalVolume, volume.readOnly == false else { return false }
        switch app.source {
        case .manual: return app.isUserControlledCopy && app.homebrewLinks.isEmpty
        case .homebrew: return app.homebrewLinks.count == 1 && app.homebrewLinks.first?.verified == true
        case .appStore: return app.fromStore && app.homebrewLinks.isEmpty
        case .vendorUpdater: return app.homebrewLinks.isEmpty
        case .unknown, .conflicting: return false
        }
    }

    private static func role(_ app: InstalledApplication, volume: DuplicateVolumeEvidence) -> (DuplicateCopyRole, String) {
        let components = app.url.pathComponents.map { $0.lowercased() }
        let parent = app.url.deletingLastPathComponent()
        let parentKind = ApplicationPathProtection.kind(of: parent.path)
        if app.location == .system || parentKind == .systemManaged {
            return (.system, "This copy is in a system-managed application location.")
        }
        if parentKind == .applicationBundle || parentKind == .applicationComponent || components.dropLast().contains(where: {
            let kind = ApplicationPathProtection.kind(of: $0)
            return kind == .applicationBundle || kind == .applicationComponent
        }) {
            return (.embedded, "This bundle is embedded inside another application.")
        }
        if components.contains(where: { [".trash", ".trashes"].contains($0) }) {
            return (.trash, "The exact copy is located in Trash.")
        }
        switch volume.kind {
        case .diskImage: return (.mountedDiskImage, "The volume has explicit disk-image device evidence.")
        case .networkVolume: return (.networkVolume, "The application is on a non-local volume.")
        case .externalVolume: return (.externalVolume, "The volume is on a non-internal local device.")
        case .unknown: return (.unknown, "The application's volume could not be verified.")
        case .internalVolume: break
        }
        if let historical = backupOrDevelopmentRole(app) { return historical }
        if parentKind != nil {
            return (.unknown, "This copy is inside a protected directory.")
        }
        if app.location == .applicationRoot {
            return (.installed, "A conventional application directory contains this exact copy.")
        }
        if app.location == .additional || app.location == .approvedDrop || app.location == .runningOutsideRoots {
            return (.additionalLocation, "This copy is outside the conventional application directories.")
        }
        return (.unknown, "The application's installation location could not be verified.")
    }

    /// The ordinary Cleaner must also protect historically or development
    /// located copies, without doing duplicate-oriented volume probes.
    static func backupOrDevelopmentReason(_ app: InstalledApplication) -> String? {
        backupOrDevelopmentRole(app)?.1
    }

    static func isHistoricalBackup(_ app: InstalledApplication) -> Bool {
        backupOrDevelopmentRole(app)?.0 == .possibleBackup
    }

    private static func backupOrDevelopmentRole(_ app: InstalledApplication) -> (DuplicateCopyRole, String)? {
        let components = app.url.pathComponents.map { $0.lowercased() }
        let parent = app.url.deletingLastPathComponent()
        let parentKind = ApplicationPathProtection.kind(of: parent.path)
        let folderWords = Set(components.dropLast().flatMap {
            $0.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        })
        let backup = !folderWords.isDisjoint(with: ["backup", "backups", "archive", "archives", "historical", "archived"])
        if backup || parentKind == .applicationBackup || parentKind == .deviceBackup ||
            (app.location != .applicationRoot && folderWords.contains("maintenance")) {
            return (.possibleBackup, "The directory path suggests an archived or historical application copy.")
        }
        if components.contains("deriveddata") || components.contains(where: { $0.hasSuffix(".xcarchive") }) ||
            (components.contains("build") && components.contains("products")) ||
            app.bundleID.lowercased().hasSuffix(".debug") || parentKind == .repository ||
            (app.location != .runningOutsideRoots && ApplicationPathProtection.repositoryReason(in: parent.path) != nil) {
            return (.development, "The path or application metadata suggests a development build or repository.")
        }
        return nil
    }

    private static func displayFamily(_ name: String) -> String {
        var parts = name.split(whereSeparator: { $0 == " " || $0 == "-" }).map(String.init)
        if parts.last?.lowercased() == "edition", parts.count > 2,
           let modifier = parts.dropLast().last?.lowercased(), editions.contains(modifier) {
            parts.removeLast()
        }
        while parts.count > 1, let last = parts.last,
              editions.contains(last.lowercased()) || last.allSatisfy(\.isNumber) { parts.removeLast() }
        return parts.joined(separator: " ")
    }

    private static func familyIdentifier(_ identifier: String) -> String {
        var parts = identifier.lowercased().split(separator: ".").map(String.init)
        while parts.count > 2, let last = parts.last, editions.contains(last) { parts.removeLast() }
        if let last = parts.last {
            for marker in ["canary", "preview", "insiders", "insider", "beta", "nightly", "developeredition"] {
                if last.hasSuffix(marker), last.count > marker.count + 2 {
                    parts[parts.count - 1] = String(last.dropLast(marker.count))
                    break
                }
            }
        }
        return parts.joined(separator: ".")
    }

    private static func edition(_ app: InstalledApplication) -> DuplicateEdition {
        let labels = [app.bundleID, app.name, app.url.deletingPathExtension().lastPathComponent, app.version]
        let tokens = Set(labels.flatMap { $0.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) })
        let identifier = app.bundleID.lowercased()
        if tokens.contains("canary") || identifier.hasSuffix("canary") { return .canary }
        if !tokens.isDisjoint(with: ["beta", "alpha"]) || identifier.hasSuffix("beta") { return .beta }
        if !tokens.isDisjoint(with: ["preview", "nightly", "insider", "insiders", "rc", "experimental"]) ||
            identifier.hasSuffix("preview") || identifier.hasSuffix("insiders") { return .preview }
        if !tokens.isDisjoint(with: ["developer", "development", "dev", "debug"]) ||
            identifier.hasSuffix("developeredition") { return .development }
        let parts = app.version.split(separator: ".", omittingEmptySubsequences: false)
        if !parts.isEmpty && parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) { return .stable }
        return .unknown
    }

    private static func evidence(_ a: InstalledApplication, _ b: InstalledApplication) -> Set<DuplicateIdentityEvidence> {
        var evidence = Set<DuplicateIdentityEvidence>()
        if !a.bundleID.isEmpty && a.bundleID.caseInsensitiveCompare(b.bundleID) == .orderedSame { evidence.insert(.bundleIdentifier) }
        if let team = a.signingTeam, !team.isEmpty, team == b.signingTeam { evidence.insert(.signingTeam) }
        if let identifier = a.signingIdentifier, !identifier.isEmpty, identifier == b.signingIdentifier { evidence.insert(.signingIdentifier) }
        if let name = a.executableURL?.lastPathComponent, !name.isEmpty,
           let other = b.executableURL?.lastPathComponent, name.caseInsensitiveCompare(other) == .orderedSame {
            evidence.insert(.executableName)
        }
        let family = displayFamily(a.name)
        if !family.isEmpty && family.caseInsensitiveCompare(displayFamily(b.name)) == .orderedSame {
            evidence.insert(.displayFamily)
        }
        if !a.appGroups.isDisjoint(with: b.appGroups) { evidence.insert(.appGroup) }
        if a.homebrewLinks.contains(where: { first in
            first.verified && b.homebrewLinks.contains { $0.verified && $0.brew == first.brew && $0.token == first.token }
        }) { evidence.insert(.caskClaim) }
        return evidence
    }

    private static func corroborated(_ a: InstalledApplication, _ b: InstalledApplication) -> Bool {
        guard let first = a.identity, let second = b.identity, first != second, a.url.path != b.url.path else { return false }
        if a.signingTeam != b.signingTeam || a.signingIdentifier != b.signingIdentifier { return false }
        let evidence = evidence(a, b)
        guard evidence.contains(.bundleIdentifier) else { return false }
        return evidence.contains(.signingTeam) || evidence.contains(.signingIdentifier) ||
            (evidence.contains(.executableName) && evidence.contains(.displayFamily))
    }

    private static func corroboratedGroup(_ copies: [InstalledApplication]) -> Bool {
        guard let first = copies.first else { return false }
        // Corroboration requires common signing fields or a common executable
        // and display family; those equalities are transitive across the group.
        return copies.dropFirst().allSatisfy { corroborated(first, $0) }
    }

    private static func relatedEditionFamily(_ copies: [InstalledApplication]) -> Bool {
        guard let first = copies.first else { return false }
        return copies.dropFirst().allSatisfy { other in
            let evidence = evidence(first, other)
            return evidence.contains(.displayFamily) &&
                (evidence.contains(.signingTeam) || evidence.contains(.executableName) ||
                 ApplicationDataDiscovery.vendorNamespace(first.bundleID).map {
                     $0 == ApplicationDataDiscovery.vendorNamespace(other.bundleID)
                 } == true)
        }
    }
}
