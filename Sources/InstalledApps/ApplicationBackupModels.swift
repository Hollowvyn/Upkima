import Foundation

/// Location approval is stable while files are created inside the directory.
/// It binds the directory and its containing directory, permissions and owner.
package struct ApplicationBackupRoot: Codable, Equatable, Sendable {
    package let url: URL
    package let identity: ApplicationDataIdentity

    package var locationToken: String {
        [identity.file.token, identity.parent.token, String(identity.mode), String(identity.owner),
         String(identity.group), String(identity.parentMode), String(identity.parentOwner),
         String(identity.parentGroup)].joined(separator: "|")
    }
}

/// The reviewed source is recorded independently of any later installation.
/// Its critical metadata and executable must belong to the same exact copy.
package struct ApplicationBackupSource: Codable, Equatable, Sendable {
    package let originalURL: URL
    package var url: URL { originalURL }
    package let identity: ApplicationDataIdentity
    package let bundleID: String
    package let name: String
    package let version: String
    package let build: String
    package let source: InstallationSource
    package let location: ApplicationLocation
    package let executableURL: URL
    package let infoIdentity: ApplicationDataIdentity
    package let executableIdentity: ApplicationDataIdentity
    package let isUserControlledCopy: Bool
    package let fromStore: Bool
    package let hasUpdater: Bool
    package let helperBundleIDs: Set<String>
    package let signingTeam: String?
    package let signingIdentifier: String?
    package let isHistoricalBackup: Bool
    package let hasManagedClaims: Bool

    package init(application: InstalledApplication, identity: ApplicationDataIdentity) throws {
        guard application.metadataComplete, identity.isDirectory, identity.file == application.identity,
              ApplicationDataIdentity.read(at: application.url) == identity,
              let executable = application.executableURL,
              let components = ApplicationDataIdentity.physicalComponents(of: application.url),
              let executableComponents = ApplicationDataIdentity.physicalComponents(of: executable),
              executableComponents.starts(with: components), executableComponents.count > components.count,
              let info = ApplicationDataIdentity.read(at: application.url.appending(path: "Contents/Info.plist")),
              !info.isDirectory, let executableStamp = ApplicationDataIdentity.read(at: executable),
              !executableStamp.isDirectory else { throw ApplicationBackupError.changed }
        originalURL = application.url
        self.identity = identity
        bundleID = application.bundleID
        name = application.name
        version = application.version
        build = application.build
        source = application.source
        location = application.location
        executableURL = executable
        infoIdentity = info
        executableIdentity = executableStamp
        isUserControlledCopy = application.isUserControlledCopy
        fromStore = application.fromStore
        hasUpdater = application.hasUpdater
        helperBundleIDs = application.helperBundleIDs
        signingTeam = application.signingTeam
        signingIdentifier = application.signingIdentifier
        isHistoricalBackup = DuplicateApplicationReview.isHistoricalBackup(application)
        hasManagedClaims = Self.managedClaims(application)
    }

    package func matches(_ application: InstalledApplication) -> Bool {
        application.metadataComplete && application.url.path == originalURL.path &&
            application.identity == identity.file && application.bundleID == bundleID &&
            application.name == name && application.version == version && application.build == build &&
            application.source == source && application.location == location &&
            application.executableURL == executableURL && application.isUserControlledCopy == isUserControlledCopy &&
            application.fromStore == fromStore && application.hasUpdater == hasUpdater &&
            application.helperBundleIDs == helperBundleIDs && application.signingTeam == signingTeam &&
            application.signingIdentifier == signingIdentifier &&
            DuplicateApplicationReview.isHistoricalBackup(application) == isHistoricalBackup &&
            Self.managedClaims(application) == hasManagedClaims
    }

    private static func managedClaims(_ application: InstalledApplication) -> Bool {
        !application.homebrewLinks.isEmpty || application.fromStore || application.hasUpdater ||
            [.homebrew, .appStore, .vendorUpdater, .conflicting].contains(application.source)
    }

    package func isCurrent() -> Bool {
        ApplicationDataIdentity.read(at: originalURL) == identity &&
            ApplicationDataIdentity.read(at: originalURL.appending(path: "Contents/Info.plist")) == infoIdentity &&
            ApplicationDataIdentity.read(at: executableURL) == executableIdentity
    }
}

package struct ApplicationBackupManifest: Codable, Equatable, Sendable {
    package let schema: Int
    package let operationID: UUID
    package let source: ApplicationBackupSource
    package let createdAt: Date
    package let integrity: ApplicationArchiveIntegrity
    package let restoreInstructions: String

    init(operationID: UUID, source: ApplicationBackupSource, createdAt: Date,
         integrity: ApplicationArchiveIntegrity) {
        schema = 1
        self.operationID = operationID
        self.source = source
        self.createdAt = createdAt
        self.integrity = integrity
        restoreInstructions = "Verify the archive, preview restoration to the original installation path, and use Restore in Upkima. An existing application is never overwritten."
    }
}

package struct ApplicationBackupWorkspace: Codable, Equatable, Sendable {
    package let url: URL
    package let identity: ApplicationDataIdentity
}

package struct ApplicationBackupCreatePlan: Codable, Equatable, Sendable {
    package let id: UUID
    package let source: ApplicationBackupSource
    package let root: ApplicationBackupRoot
    package let workspaceURL: URL
    package let destinationURL: URL
}

package struct ApplicationBackupVerifiedCreate: Codable, Equatable, Sendable {
    package let plan: ApplicationBackupCreatePlan
    package let workspace: ApplicationBackupWorkspace
    package let archive: StagedApplicationArchive
    package let manifest: ApplicationBackupManifest
    package let manifestIdentity: ApplicationDataIdentity
    package let manifestSHA256: String
}

package enum ApplicationBackupVerificationStatus: String, Codable, Equatable, Sendable {
    case verified, unavailable, changed
}

package struct ApplicationBackupVerification: Codable, Equatable, Sendable {
    package let status: ApplicationBackupVerificationStatus
    package let checkedAt: Date
    package let reason: String?

    package init(status: ApplicationBackupVerificationStatus, checkedAt: Date = Date(), reason: String? = nil) {
        self.status = status
        self.checkedAt = checkedAt
        self.reason = reason
    }
}

package struct ApplicationBackupEntry: Identifiable, Codable, Equatable, Sendable {
    package var id: UUID { manifest.operationID }
    package let manifest: ApplicationBackupManifest
    package let root: ApplicationBackupRoot
    package let directoryURL: URL
    package let directoryIdentity: ApplicationDataIdentity
    package let archiveURL: URL
    package let archiveIdentity: ApplicationDataIdentity
    package let manifestURL: URL
    package let manifestIdentity: ApplicationDataIdentity
    package let manifestSHA256: String
    package internal(set) var lastVerification: ApplicationBackupVerification
    package internal(set) var removedAt: Date?
    package internal(set) var removalReceipt: ApplicationBackupRemovalReceipt?

    package var isRemoved: Bool { removedAt != nil }
    package var isVerified: Bool { !isRemoved && lastVerification.status == .verified }

    init(manifest: ApplicationBackupManifest, root: ApplicationBackupRoot,
         directoryURL: URL, directoryIdentity: ApplicationDataIdentity,
         archiveURL: URL, archiveIdentity: ApplicationDataIdentity, manifestURL: URL,
         manifestIdentity: ApplicationDataIdentity, manifestSHA256: String) {
        self.manifest = manifest
        self.root = root
        self.directoryURL = directoryURL
        self.directoryIdentity = directoryIdentity
        self.archiveURL = archiveURL
        self.archiveIdentity = archiveIdentity
        self.manifestURL = manifestURL
        self.manifestIdentity = manifestIdentity
        self.manifestSHA256 = manifestSHA256
        lastVerification = ApplicationBackupVerification(status: .verified)
    }
}

package struct ApplicationBackupRestorePlan: Codable, Equatable, Sendable {
    package let id: UUID
    package let entry: ApplicationBackupEntry
    package let destinationURL: URL
    package let destinationParentIdentity: ApplicationDataIdentity
    package let workspaceURL: URL
}

package struct ApplicationBackupVerifiedRestore: Codable, Equatable, Sendable {
    package let plan: ApplicationBackupRestorePlan
    package let workspace: ApplicationBackupWorkspace
    package let extracted: ExtractedApplicationArchive
}

package struct ApplicationBackupRestoreReceipt: Codable, Equatable, Sendable {
    package let planID: UUID
    package let entryID: UUID
    package let destinationURL: URL
    package let restoredIdentity: ApplicationDataIdentity
}

package struct ApplicationBackupRemovalPlan: Codable, Equatable, Sendable {
    package let id: UUID
    package let entry: ApplicationBackupEntry
    package let trashURL: URL
    package let trashDirectoryIdentity: ApplicationDataIdentity
}

package struct ApplicationBackupRemovalReceipt: Codable, Equatable, Sendable {
    package let planID: UUID
    package let entryID: UUID
    package let trashURL: URL
    package let trashedIdentity: ApplicationDataIdentity
}

/// A separately approved migration may Trash only the loose source bundle
/// represented by a verified archive. The archive itself remains available.
package struct ApplicationBackupLooseRemovalPlan: Codable, Equatable, Sendable {
    package let id: UUID
    package let entry: ApplicationBackupEntry
    package let trashURL: URL
    package let trashDirectoryIdentity: ApplicationDataIdentity
}

package struct ApplicationBackupLooseRemovalReceipt: Codable, Equatable, Sendable {
    package let planID: UUID
    package let entryID: UUID
    package let originalURL: URL
    package let trashURL: URL
    package let originalIdentity: ApplicationDataIdentity
    package let trashedIdentity: ApplicationDataIdentity
    package let trashDirectoryIdentity: ApplicationDataIdentity
}

package enum ApplicationBackupPlan: Codable, Equatable, Sendable {
    case create(ApplicationBackupCreatePlan)
    case restore(ApplicationBackupRestorePlan)
    case removal(ApplicationBackupRemovalPlan)
    case sourceRemoval(ApplicationBackupLooseRemovalPlan)

    package var id: UUID {
        switch self {
        case .create(let plan): plan.id
        case .restore(let plan): plan.id
        case .removal(let plan): plan.id
        case .sourceRemoval(let plan): plan.id
        }
    }

    package var kind: ApplicationBackupOperationKind {
        switch self {
        case .create: .create
        case .restore: .restore
        case .removal: .removal
        case .sourceRemoval: .sourceRemoval
        }
    }

    package var source: ApplicationBackupSource {
        switch self {
        case .create(let plan): plan.source
        case .restore(let plan): plan.entry.manifest.source
        case .removal(let plan): plan.entry.manifest.source
        case .sourceRemoval(let plan): plan.entry.manifest.source
        }
    }

    package var entryID: UUID {
        switch self {
        case .create(let plan): plan.id
        case .restore(let plan): plan.entry.id
        case .removal(let plan): plan.entry.id
        case .sourceRemoval(let plan): plan.entry.id
        }
    }
}

package enum ApplicationBackupStaging: Codable, Equatable, Sendable {
    case create(ApplicationBackupVerifiedCreate)
    case restore(ApplicationBackupVerifiedRestore)
}

package enum ApplicationBackupOperationKind: String, Codable, Equatable, Sendable {
    case create, restore, removal, sourceRemoval
}

package enum ApplicationBackupPendingPhase: String, Codable, Equatable, Sendable {
    case planned, verified, needsReview
}

package struct ApplicationBackupPending: Identifiable, Codable, Equatable, Sendable {
    package var id: UUID { plan.id }
    package let plan: ApplicationBackupPlan
    package let startedAt: Date
    package internal(set) var verified: ApplicationBackupStaging?
    package internal(set) var issue: String?

    package var affectedURL: URL {
        switch plan {
        case .create(let create): create.source.originalURL
        case .restore(let restore): restore.destinationURL
        case .removal(let removal): removal.entry.directoryURL
        case .sourceRemoval(let removal): removal.entry.manifest.source.originalURL
        }
    }

    package var bundleID: String { plan.source.bundleID }

    package var phase: ApplicationBackupPendingPhase {
        if issue != nil { return .needsReview }
        return verified == nil ? .planned : .verified
    }

    init(plan: ApplicationBackupPlan, startedAt: Date = Date()) {
        self.plan = plan
        self.startedAt = startedAt
    }
}

package enum ApplicationBackupOutcome: String, Codable, Equatable, Sendable {
    case committed, failed, acknowledgedUnresolved
}

package enum ApplicationBackupEffectReceipt: Codable, Equatable, Sendable {
    case created(ApplicationBackupEntry)
    case restored(ApplicationBackupRestoreReceipt)
    case removed(ApplicationBackupRemovalReceipt)
    case sourceRemoved(ApplicationBackupLooseRemovalReceipt)
}

package struct ApplicationBackupActivity: Identifiable, Codable, Equatable, Sendable {
    package var id: UUID { operation.id }
    package let operation: ApplicationBackupPending
    package let outcome: ApplicationBackupOutcome
    package let finishedAt: Date
    package let reason: String?
    package let receipt: ApplicationBackupEffectReceipt?

    package var kind: ApplicationBackupOperationKind { operation.plan.kind }
    package var source: ApplicationBackupSource { operation.plan.source }
    package var entryID: UUID { operation.plan.entryID }
    package var startedAt: Date { operation.startedAt }
}

package struct ApplicationBackupCatalog: Codable, Equatable, Sendable {
    package internal(set) var entries: [ApplicationBackupEntry] = []
    package internal(set) var history: [ApplicationBackupActivity] = []
    package internal(set) var pending: ApplicationBackupPending?
    /// Nil retains every archive. Retention is advisory and never moves files.
    package internal(set) var retentionCount: Int? = 3

    package init() {}

    package var retentionCandidateIDs: Set<UUID> {
        guard let count = retentionCount, count > 0 else { return [] }
        let groups = Dictionary(grouping: entries.filter(\.isVerified)) {
            Installation(path: $0.manifest.source.originalURL.path, bundleID: $0.manifest.source.bundleID.lowercased())
        }
        return Set(groups.values.flatMap { entries in
            entries.sorted { a, b in
                if a.manifest.createdAt == b.manifest.createdAt { return a.id.uuidString > b.id.uuidString }
                return a.manifest.createdAt > b.manifest.createdAt
            }.dropFirst(count).map(\.id)
        })
    }

    package var totalArchiveBytes: Int64? {
        var total: Int64 = 0
        for entry in entries where !entry.isRemoved {
            let (next, overflow) = total.addingReportingOverflow(entry.manifest.integrity.archiveBytes)
            guard !overflow, next >= 0 else { return nil }
            total = next
        }
        return total
    }

    private struct Installation: Hashable {
        let path: String
        let bundleID: String
    }
}

package enum ApplicationBackupError: LocalizedError, Equatable, Sendable {
    case changed, conflict, protected(String), unavailable(String), invalidRecord, busy, needsReview

    package var errorDescription: String? {
        switch self {
        case .changed: "The reviewed application, archive or directory changed. Review again."
        case .conflict: "An item already exists at the selected destination. Nothing was overwritten."
        case .protected(let reason): reason
        case .unavailable(let reason): reason
        case .invalidRecord: "The saved application backup record could not be verified."
        case .busy: "An application operation is already in progress."
        case .needsReview: "An interrupted application backup operation needs review."
        }
    }
}
