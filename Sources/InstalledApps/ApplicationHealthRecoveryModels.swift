import Foundation

package enum ApplicationHealthRecoveryKind: String, Codable, Equatable, Sendable {
    case applicationSupportDirectory, preferencesFile

    package var title: String {
        switch self {
        case .applicationSupportDirectory: "Application Support"
        case .preferencesFile: "Preferences"
        }
    }

    var isDirectory: Bool { self == .applicationSupportDirectory }

    var parentName: String {
        switch self {
        case .applicationSupportDirectory: "Application Support"
        case .preferencesFile: "Preferences"
        }
    }

    func leaf(bundleID: String) -> String {
        isDirectory ? bundleID : bundleID + ".plist"
    }
}

/// A known Activity receipt establishes its original location. Direct open
/// files show use of an exact bundle-ID item; the original destination still
/// requires the user's explicit confirmation.
package enum ApplicationHealthRecoveryEvidence: Codable, Equatable, Sendable {
    case applicationActivity(activityID: UUID, candidateID: String, receipt: ApplicationTrashReceipt)
    case folderActivity(receipt: ApplicationHealthHistoricalPath)
    case directApplicationOpenFiles(processIDs: [Int32], paths: [URL])

    package var requiresInferredDestinationConfirmation: Bool {
        if case .directApplicationOpenFiles = self { return true }
        return false
    }
}

package struct ApplicationHealthRecoveryTarget: Codable, Equatable, Sendable {
    package let url: URL
    package let identity: ApplicationFileIdentity
    package let bundleIdentity: ApplicationDataIdentity
    package let infoIdentity: ApplicationDataIdentity
    package let executableIdentity: ApplicationDataIdentity
    package let bundleID: String
    package let name: String
    package let version: String
    package let build: String
    package let source: InstallationSource
    package let location: ApplicationLocation
    package let executableURL: URL
    package let helperBundleIDs: Set<String>
    package let signingTeam: String?
    package let signingIdentifier: String?

    init(_ app: InstalledApplication, bundleIdentity: ApplicationDataIdentity,
         infoIdentity: ApplicationDataIdentity, executableIdentity: ApplicationDataIdentity) throws {
        guard let identity = app.identity, let executable = app.executableURL,
              app.metadataComplete, ApplicationDataDiscovery.validIdentifier(app.bundleID),
              bundleIdentity.isDirectory, bundleIdentity.file == identity,
              !infoIdentity.isDirectory, !executableIdentity.isDirectory else {
            throw ApplicationHealthRecoveryError.changed
        }
        url = app.url
        self.identity = identity
        self.bundleIdentity = bundleIdentity
        self.infoIdentity = infoIdentity
        self.executableIdentity = executableIdentity
        bundleID = app.bundleID
        name = app.name
        version = app.version
        build = app.build
        source = app.source
        location = app.location
        executableURL = executable
        helperBundleIDs = app.helperBundleIDs
        signingTeam = app.signingTeam
        signingIdentifier = app.signingIdentifier
    }

    package func matches(_ app: InstalledApplication) -> Bool {
        app.metadataComplete && app.url.path == url.path && app.identity == identity &&
            app.bundleID == bundleID && app.name == name && app.version == version && app.build == build &&
            app.source == source && app.location == location && app.executableURL == executableURL &&
            app.helperBundleIDs == helperBundleIDs && app.signingTeam == signingTeam &&
            app.signingIdentifier == signingIdentifier
    }
}

/// Immutable exact endpoints and a freshly captured, post-quit source
/// identity. A directory fingerprint covers the whole directory's metadata;
/// no file contents are read and no database files are moved individually.
package struct ApplicationHealthRecoveryPlan: Identifiable, Codable, Equatable, Sendable {
    package let id: UUID
    package let candidateID: UUID
    package let scanID: UUID
    package let target: ApplicationHealthRecoveryTarget
    package let kind: ApplicationHealthRecoveryKind
    package let sourceURL: URL
    package let sourceIdentity: ApplicationDataIdentity
    package let trashRoot: URL
    package let trashRootIdentity: ApplicationDataIdentity
    package let destinationURL: URL
    package let destinationParentIdentity: ApplicationDataIdentity
    package let library: URL
    package let libraryIdentity: ApplicationDataIdentity
    package let evidence: ApplicationHealthRecoveryEvidence
    package let observedAt: Date
    package let directoryFingerprint: String?

    package var requiresInferredDestinationConfirmation: Bool { evidence.requiresInferredDestinationConfirmation }

    func withSource(_ identity: ApplicationDataIdentity, fingerprint: String?) -> Self {
        Self(id: id, candidateID: candidateID, scanID: scanID, target: target, kind: kind, sourceURL: sourceURL, sourceIdentity: identity,
             trashRoot: trashRoot, trashRootIdentity: trashRootIdentity, destinationURL: destinationURL,
             destinationParentIdentity: destinationParentIdentity, library: library, libraryIdentity: libraryIdentity,
             evidence: evidence, observedAt: observedAt, directoryFingerprint: fingerprint)
    }
}

package struct ApplicationHealthRecoveryReceipt: Codable, Equatable, Sendable {
    package let planID: UUID
    package let sourceURL: URL
    package let destinationURL: URL
    package let sourceIdentity: ApplicationDataIdentity
    package let restoredIdentity: ApplicationDataIdentity
    package let directoryFingerprint: String?
}

package enum ApplicationHealthRecoveryPhase: String, Codable, Equatable, Sendable {
    case prepared, needsReview
}

package struct ApplicationHealthRecoveryPending: Identifiable, Codable, Equatable, Sendable {
    package var id: UUID { plan.id }
    package let plan: ApplicationHealthRecoveryPlan
    package let confirmedOriginalLocation: Bool
    package let startedAt: Date
    package internal(set) var issue: String?

    package var phase: ApplicationHealthRecoveryPhase { issue == nil ? .prepared : .needsReview }
}

package enum ApplicationHealthRecoveryOutcome: String, Codable, Equatable, Sendable {
    case restored, failed, acknowledgedUnresolved
}

package struct ApplicationHealthRecoveryActivity: Identifiable, Codable, Equatable, Sendable {
    package var id: UUID { plan.id }
    package let plan: ApplicationHealthRecoveryPlan
    package let confirmedOriginalLocation: Bool
    package let startedAt: Date
    package let finishedAt: Date
    package let outcome: ApplicationHealthRecoveryOutcome
    package let reason: String?
    package let receipt: ApplicationHealthRecoveryReceipt?
}

package struct ApplicationHealthCatalog: Codable, Equatable, Sendable {
    package internal(set) var pending: ApplicationHealthRecoveryPending?
    package internal(set) var history: [ApplicationHealthRecoveryActivity] = []

    package init() {}
}

package enum ApplicationHealthRecoveryError: LocalizedError, Equatable, Sendable {
    case changed, conflict, protected(String), unavailable(String), confirmationRequired, invalidRecord, busy, needsReview

    package var errorDescription: String? {
        switch self {
        case .changed: "The reviewed application, Trash item or original destination changed. Scan again."
        case .conflict: "The original destination already contains an item. Nothing was overwritten."
        case .protected(let reason): reason
        case .unavailable(let reason): reason
        case .confirmationRequired: "Confirm the exact original application data location before restoring."
        case .invalidRecord: "The saved application recovery record could not be verified."
        case .busy: "Another application operation is still in progress."
        case .needsReview: "An interrupted application recovery needs review."
        }
    }
}
