import Foundation
import InstalledApps
import Observation

package enum AppCleanerMode: String, CaseIterable, Hashable, Sendable {
    case applications = "Applications"
    case dropZone = "Drop Zone"
    case leftovers = "Leftovers"
    case activity = "Activity"
}

package enum AppCleanerWork: Equatable, Sendable {
    case scanning, reviewing, confirming, removing, restoring, recovering

    var isMutation: Bool { self == .removing || self == .restoring || self == .recovering }
}

package struct AppCleanerConfirmation: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let reviewID: UUID
    package let selectedIDs: Set<String>
    package let managed: Bool
    package let message: String

    package init(reviewID: UUID, selectedIDs: Set<String>, managed: Bool, message: String) {
        id = UUID()
        self.reviewID = reviewID
        self.selectedIDs = selectedIDs
        self.managed = managed
        self.message = message
    }
}

/// UI state belongs to the session and survives closing its hosting window.
@MainActor @Observable
package final class AppCleanerViewModel {
    package var mode: AppCleanerMode = .applications
    package var search = ""
    package private(set) var apps: [InstalledApplication] = []
    package private(set) var selectedPath: String?
    package private(set) var droppedPaths: [String] = []
    package private(set) var dropWarnings: [String] = []
    package private(set) var review: ApplicationDataReview?
    package private(set) var reviewID: UUID?
    package private(set) var selectedIDs: Set<String> = []
    package private(set) var confirmation: AppCleanerConfirmation?
    package private(set) var preferences = ApplicationCleanerPreferences()
    package private(set) var protectedDirectories: [String] = []
    package private(set) var smartDeleteProposals: [SmartDeleteProposal] = []
    package private(set) var smartDeleteMonitoring = false
    package private(set) var smartDeleteWarning: String?
    package private(set) var smartDeleteReview: SmartDeleteProposal?
    package private(set) var history: [ApplicationCleanupActivity] = []
    package private(set) var pending: ApplicationCleanupActivity?
    package private(set) var work: AppCleanerWork?
    package private(set) var progress: String?
    package private(set) var warning: String?
    package private(set) var message: String?
    package private(set) var hasScanned = false
    @ObservationIgnored private var didLoadPreferences = false

    package init() {}

    package var isBusy: Bool { work != nil }
    package var isMutating: Bool { work?.isMutation == true }
    package var selectedApp: InstalledApplication? { apps.first { $0.id == selectedPath } }

    package func protectionReason(for app: InstalledApplication) -> String? {
        ApplicationCleanerProtection(userProtectedDirectories: protectedDirectories,
                                     lockedBundleIDs: preferences.protectedBundleIDs,
                                     lockedPaths: preferences.protectedPaths,
                                     protectRunningApplications: preferences.protectRunningApps)
            .protectionReason(for: app)
    }

    package func isPersonallyProtected(_ app: InstalledApplication) -> Bool {
        preferences.protectedPaths.contains(app.id) || (!app.bundleID.isEmpty &&
            preferences.protectedBundleIDs.contains { $0.caseInsensitiveCompare(app.bundleID) == .orderedSame })
    }

    package var visibleApps: [InstalledApplication] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return apps.filter { app in
            (preferences.showProtectedApps || protectionReason(for: app) == nil) &&
                (query.isEmpty || app.name.localizedCaseInsensitiveContains(query)
                    || app.id.localizedCaseInsensitiveContains(query) || app.bundleID.localizedCaseInsensitiveContains(query))
        }
    }

    package func replaceInventory(_ snapshot: InstalledAppsSnapshot) {
        hasScanned = true
        apps = snapshot.applications.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        warning = snapshot.incomplete ? "Some application locations could not be read. Review access and scan again." : nil
        if let review, case .uninstall = review.intent,
           !apps.contains(where: { review.target.matchesReviewedCopy($0) }) {
            cancelReview()
            message = "The reviewed application changed. Select a copy and review it again."
        }
        if let selectedPath, !apps.contains(where: { $0.id == selectedPath }) { self.selectedPath = nil }
        droppedPaths.removeAll { id in !apps.contains { $0.id == id } }
        if snapshot.incomplete { confirmation = nil }
        if !smartDeleteProposals.isEmpty {
            let current = snapshot.incomplete ? [] : smartDeleteProposals.filter { proposal in
                !snapshot.applications.contains { app in
                    app.identity == proposal.target.identity || app.id == proposal.target.id ||
                        app.bundleID.caseInsensitiveCompare(proposal.target.bundleID) == .orderedSame
                }
            }
            if current != smartDeleteProposals {
                replaceSmartDeleteProposals(current, monitoring: smartDeleteMonitoring, warning: smartDeleteWarning)
            }
        }
    }

    package func replaceSmartDeleteProposals(_ proposals: [SmartDeleteProposal], monitoring: Bool, warning: String?) {
        smartDeleteProposals = proposals
        smartDeleteMonitoring = monitoring
        smartDeleteWarning = warning
        if let reviewed = smartDeleteReview, !proposals.contains(reviewed), !isMutating {
            cancelReview()
            message = "The application or its Trash evidence changed. The pending cleanup review was withdrawn."
        }
    }

    package func loadRecord(_ record: ApplicationManagementRecord, protectedDirectories: [String]) {
        applyPreferences(record.preferences, protectedDirectories: protectedDirectories)
        history = record.history
        pending = record.pending
    }

    package func applyPreferences(_ next: ApplicationCleanerPreferences, protectedDirectories: [String]) {
        let protectionChanged = self.protectedDirectories != protectedDirectories ||
            preferences.protectedBundleIDs != next.protectedBundleIDs || preferences.protectedPaths != next.protectedPaths ||
            preferences.protectRunningApps != next.protectRunningApps
        let monitoringChanged = preferences.smartDeleteEnabled != next.smartDeleteEnabled ||
            preferences.approvedTrashRoots != next.approvedTrashRoots
        preferences = next
        if monitoringChanged {
            replaceSmartDeleteProposals([], monitoring: false, warning: nil)
        }
        self.protectedDirectories = protectedDirectories
        if !didLoadPreferences {
            didLoadPreferences = true
            mode = next.startupMode == .dropZone ? .dropZone : .applications
        }
        if protectionChanged, review != nil {
            cancelReview()
            message = "Application protection changed. Review the selected copy again."
        }
    }

    package func updateProtectedDirectories(_ paths: [String]) {
        applyPreferences(preferences, protectedDirectories: paths)
    }

    package func select(_ app: InstalledApplication) {
        guard !isBusy, apps.contains(where: { $0.matchesReviewedCopy(app) || $0.id == app.id }) else { return }
        selectedPath = app.id
    }

    package func queueDrops(_ acceptedPaths: [String], rejected: [String] = []) {
        var seen = Set<String>()
        let available = Set(apps.map(\.id))
        droppedPaths = acceptedPaths.filter { seen.insert($0).inserted && available.contains($0) }
        dropWarnings = rejected
        mode = .applications
        selectedPath = droppedPaths.first
    }

    package func dismissDropWarnings() { dropWarnings = [] }

    package func finishDroppedCopy(_ path: String) {
        droppedPaths.removeAll { $0 == path }
        if selectedPath == path { selectedPath = droppedPaths.first }
    }

    package func setReview(_ value: ApplicationDataReview, proposal: SmartDeleteProposal? = nil) {
        let previous = review
        let previousSelection = selectedIDs
        let previousByID = Dictionary(uniqueKeysWithValues: (previous?.candidates ?? []).map { ($0.id, $0) })
        let sameTarget = previous.map { $0.target.matchesReviewedCopy(value.target) } == true && smartDeleteReview == proposal
        review = value
        smartDeleteReview = proposal
        mode = proposal == nil ? .applications : .leftovers
        reviewID = UUID()
        if proposal == nil { selectedPath = value.target.id }
        confirmation = nil
        selectedIDs = Set(value.candidates.compactMap { candidate in
            guard candidate.canSelect else { return nil }
            if sameTarget, previousByID[candidate.id] == candidate {
                return previousSelection.contains(candidate.id) ? candidate.id : nil
            }
            return candidate.recommendedSelection ? candidate.id : nil
        })
        message = nil
    }

    package func cancelReview() {
        review = nil
        smartDeleteReview = nil
        reviewID = nil
        selectedIDs.removeAll()
        confirmation = nil
    }

    package func setSelected(_ candidate: ApplicationDataCandidate, _ selected: Bool) {
        guard !isBusy, candidate.canSelect, review?.candidates.contains(candidate) == true else { return }
        if selected { selectedIDs.insert(candidate.id) } else { selectedIDs.remove(candidate.id) }
        confirmation = nil
    }

    package func toggleCategory(_ category: ApplicationDataCategory) {
        let options = review?.candidates.filter { $0.category == category && $0.canSelect } ?? []
        let select = !options.allSatisfy { selectedIDs.contains($0.id) }
        for candidate in options { setSelected(candidate, select) }
    }

    package var selectedCandidates: [ApplicationDataCandidate] {
        let candidates = review?.candidates.filter { selectedIDs.contains($0.id) && $0.canSelect } ?? []
        return candidates.filter { item in
            !candidates.contains { parent in
                parent.id != item.id && parent.identity?.isDirectory == true && item.id.hasPrefix(parent.id + "/")
            }
        }
    }

    package var totalKnownBytes: Int64 {
        selectedCandidates.reduce(0) { sum, candidate in
            let (total, overflow) = sum.addingReportingOverflow(candidate.size ?? 0)
            return overflow ? Int64.max : total
        }
    }

    package var unknownSizeCount: Int { selectedCandidates.count { $0.size == nil } }

    package var managedRemoval: Bool {
        review?.candidates.contains { $0.category == .applicationBundle && $0.availability == .managedRemoval } == true
    }

    package var canSubmit: Bool {
        guard !isBusy, pending == nil, warning == nil, let review else { return false }
        switch review.intent {
        case .leftovers:
            guard let proposal = smartDeleteReview, smartDeleteProposals.contains(proposal) else { return false }
            return !selectedCandidates.isEmpty
        case .uninstall, .duplicate:
            return managedRemoval || selectedCandidates.contains { $0.category == .applicationBundle }
        }
    }

    package func setConfirmation(managed: Bool, message: String) {
        guard let reviewID else { return }
        confirmation = AppCleanerConfirmation(reviewID: reviewID, selectedIDs: Set(selectedCandidates.map(\.id)),
                                              managed: managed, message: message)
    }

    package func dismissConfirmation() { confirmation = nil }

    package func accepts(_ value: AppCleanerConfirmation) -> Bool {
        confirmation == value && reviewID == value.reviewID && Set(selectedCandidates.map(\.id)) == value.selectedIDs
    }

    package func begin(_ work: AppCleanerWork) -> Bool {
        guard self.work == nil else { return false }
        self.work = work
        progress = nil
        message = nil
        return true
    }

    package func updateProgress(_ text: String) { progress = text }

    package func end(message: String? = nil) {
        work = nil
        progress = nil
        if let message { self.message = message }
    }

    package func report(_ message: String) { self.message = message }
}
