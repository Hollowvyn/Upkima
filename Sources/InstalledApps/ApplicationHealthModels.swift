import Foundation

package struct ApplicationHealthLibraryApproval: Identifiable, Equatable, Sendable {
    package let url: URL
    package let identity: ApplicationDataIdentity
    package var id: String { url.path }
}

package struct ApplicationHealthTrashApproval: Identifiable, Equatable, Sendable {
    package let url: URL
    package let identity: ApplicationDataIdentity
    package var id: String { url.path }
}

/// Health approvals are held by the current session only. Neither a stored
/// discovery location nor SmartDelete monitoring grants Health access.
package struct ApplicationHealthScope: Equatable, Sendable {
    package let library: ApplicationHealthLibraryApproval?
    package let trashRoots: [ApplicationHealthTrashApproval]

    package init(library: ApplicationHealthLibraryApproval? = nil, trashRoots: [ApplicationHealthTrashApproval] = []) {
        self.library = library
        self.trashRoots = trashRoots
    }
}

package struct ApplicationHealthHistoricalPath: Identifiable, Codable, Equatable, Sendable {
    package let id: UUID
    package let date: Date
    package let originalURL: URL
    package let trashURL: URL
    /// Only authenticated completed folder move receipts supply these exact
    /// identities. Older Activity path hints remain informational.
    package let fileIdentity: ApplicationFileIdentity?
    package let originalParentIdentity: ApplicationFileIdentity?
    package let trashRootIdentity: ApplicationFileIdentity?

    package init(id: UUID, date: Date, originalURL: URL, trashURL: URL,
                 fileIdentity: ApplicationFileIdentity? = nil, originalParentIdentity: ApplicationFileIdentity? = nil,
                 trashRootIdentity: ApplicationFileIdentity? = nil) {
        self.id = id
        self.date = date
        self.originalURL = originalURL
        self.trashURL = trashURL
        self.fileIdentity = fileIdentity
        self.originalParentIdentity = originalParentIdentity
        self.trashRootIdentity = trashRootIdentity
    }
}

package enum ApplicationHealthFindingKind: String, CaseIterable, Equatable, Sendable {
    case changedApplication, incompleteEvidence, scopeRequired, runningState, missingSupport, missingPreferences
    case activeTrashData, activeTrashDatabase, historicalSupport, installationOwnership, duplicateCopies, backupLaunch
    case historicalActivity, unverifiedTrashItem, restorationConflict, ambiguousRecovery
}

package enum ApplicationHealthSeverity: String, Equatable, Sendable {
    case information, attention, urgent

    package var title: String {
        switch self {
        case .information: "Information"
        case .attention: "Needs attention"
        case .urgent: "Urgent"
        }
    }
}

package struct ApplicationHealthFinding: Identifiable, Equatable, Sendable {
    package let id: String
    package let kind: ApplicationHealthFindingKind
    package let severity: ApplicationHealthSeverity
    package let title: String
    package let explanation: String
    package let evidence: [String]
    package let urls: [URL]
    package let guidance: String
    package let recoveryCandidateIDs: [UUID]
}

/// A candidate is a session-issued exact source and proposed destination.
/// Observed open files are evidence of use, not a snapshot of database bytes.
/// Recovery binds the current stable whole item after the app has quit.
package struct ApplicationHealthRecoveryCandidate: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let scanID: UUID
    package let target: InstalledApplication
    package let targetIdentity: ApplicationDataIdentity
    package let targetInfoIdentity: ApplicationDataIdentity
    package let targetExecutableIdentity: ApplicationDataIdentity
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
    package let openedPaths: [URL]

    package var requiresInferredDestinationConfirmation: Bool {
        if case .directApplicationOpenFiles = evidence { return true }
        return false
    }
}

package struct ApplicationHealthScan: Sendable {
    package let id: UUID
    package let application: InstalledApplication
    package let findings: [ApplicationHealthFinding]
    package let recoveryCandidates: [ApplicationHealthRecoveryCandidate]
    package let scope: ApplicationHealthScope
    package let complete: Bool
    package let unreadableLocations: [URL]
    package let discoveredAt: Date

    package init(id: UUID = UUID(), application: InstalledApplication, findings: [ApplicationHealthFinding] = [],
                 recoveryCandidates: [ApplicationHealthRecoveryCandidate] = [], scope: ApplicationHealthScope = .init(),
                 complete: Bool = true, unreadableLocations: [URL] = [], discoveredAt: Date = Date()) {
        self.id = id
        self.application = application
        self.findings = findings
        self.recoveryCandidates = recoveryCandidates
        self.scope = scope
        self.complete = complete
        self.unreadableLocations = unreadableLocations
        self.discoveredAt = discoveredAt
    }
}

package enum ApplicationHealthError: LocalizedError, Equatable, Sendable {
    case libraryUnavailable
    case trashUnavailable
    case scopeChanged
    case candidateChanged

    package var errorDescription: String? {
        switch self {
        case .libraryUnavailable: "Choose the configured user's accessible Library to inspect application data."
        case .trashUnavailable: "Choose the accessible Trash directory for its volume."
        case .scopeChanged: "Health access or the selected application changed. Scan again."
        case .candidateChanged: "The reviewed data, destination, or Health access changed. Scan again."
        }
    }
}
