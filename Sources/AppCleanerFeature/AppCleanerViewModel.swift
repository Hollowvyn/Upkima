import Foundation
import InstalledApps
import Observation

package enum AppCleanerMode: String, CaseIterable, Hashable, Sendable {
    case applications = "Applications"
    case dropZone = "Drop Zone"
    case leftovers = "Leftovers"
    case components = "Widgets & Plug-ins"
    case duplicates = "Duplicates"
    case backups = "Archives"
    case health = "App Health"
    case activity = "Activity"
}

package enum ComponentFilter: String, CaseIterable, Hashable, Sendable {
    case all = "All"
    case widgets = "Widgets"
    case plugIns = "Plug-ins"
}

package struct DuplicateRetentionSelection: Identifiable, Sendable {
    package let id = UUID()
    package let group: DuplicateApplicationGroup
    package let target: DuplicateApplicationCopy
    package var choices: [DuplicateApplicationCopy] {
        group.copies.filter { $0.application.id != target.application.id && $0.isViableRetainedCopy }
    }
}

package enum DuplicateSizeDisplay: Equatable, Sendable {
    case loading, bytes(Int64), unknown
}

package enum AppCleanerWork: Equatable, Sendable {
    case scanning, reviewing, confirming, removing, restoring, recovering
    case restoringArchive, removingArchive, verifyingArchive
    case diagnosingHealth, reviewingHealth, quittingForHealth, restoringHealthData

    var isMutation: Bool {
        switch self {
        case .removing, .restoring, .recovering, .restoringArchive, .removingArchive, .verifyingArchive, .quittingForHealth, .restoringHealthData: true
        default: false
        }
    }

    var canCancelArchiveWork: Bool { self == .restoringArchive || self == .verifyingArchive }
    var canCancelHealthWork: Bool { self == .diagnosingHealth || self == .reviewingHealth || self == .restoringHealthData }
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
    package var duplicateSearch = ""
    package var componentSearch = ""
    package var healthSearch = ""
    package var componentFilter: ComponentFilter = .all
    package private(set) var apps: [InstalledApplication] = []
    package private(set) var selectedPath: String?
    package private(set) var droppedPaths: [String] = []
    package private(set) var dropWarnings: [String] = []
    package private(set) var review: ApplicationDataReview?
    package private(set) var duplicateGroups: [DuplicateApplicationGroup] = []
    package private(set) var duplicateWarning: String?
    package private(set) var duplicateUnreadableRoots: [URL] = []
    package private(set) var duplicateSizes: [String: DuplicateSizeDisplay] = [:]
    package private(set) var duplicateRetention: DuplicateRetentionSelection?
    package private(set) var hasScannedDuplicates = false
    package private(set) var components: [InstalledComponent] = []
    package private(set) var componentDirectories: [InstalledComponentDirectory] = []
    package private(set) var componentReview: ComponentCleanupReview?
    package private(set) var selectedComponentPath: String?
    package private(set) var componentUnreadableRoots: [URL] = []
    package private(set) var componentWarning: String?
    package private(set) var hasScannedComponents = false
    package private(set) var reviewID: UUID?
    package private(set) var selectedIDs: Set<String> = []
    package private(set) var confirmation: AppCleanerConfirmation?
    package private(set) var preferences = ApplicationCleanerPreferences()
    package private(set) var protectedDirectories: [String] = []
    package private(set) var smartDeleteProposals: [SmartDeleteProposal] = []
    package private(set) var smartDeleteMonitoring = false
    package private(set) var smartDeleteWarning: String?
    package private(set) var smartDeleteReview: SmartDeleteProposal?
    package private(set) var backupCatalog: ApplicationBackupCatalog?
    package private(set) var backupReview: AppCleanerBackupReview?
    package private(set) var healthTarget: InstalledApplication?
    package private(set) var healthScope: ApplicationHealthScope?
    package private(set) var healthScan: ApplicationHealthScan?
    package private(set) var selectedHealthTrashItems: [URL] = []
    package private(set) var ignoredHealthFindings: Set<String> = []
    package private(set) var healthReview: AppCleanerHealthReview?
    package private(set) var healthCatalog: ApplicationHealthCatalog?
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
    package var hasPendingApplicationOperation: Bool { pending != nil || backupCatalog?.pending != nil || healthCatalog?.pending != nil }
    package var archiveSectionAvailable: Bool {
        backupCatalog?.pending != nil || backupCatalog?.entries.contains { !$0.isRemoved } == true
    }
    package var availableModes: [AppCleanerMode] {
        AppCleanerMode.allCases.filter { $0 != .backups || archiveSectionAvailable }
    }
    package var isArchiveWorkCancellable: Bool { work?.canCancelArchiveWork == true }
    package var isHealthWorkCancellable: Bool { work?.canCancelHealthWork == true }
    package var selectedApp: InstalledApplication? { apps.first { $0.id == selectedPath } }
    package var selectedComponent: InstalledComponent? { components.first { $0.id == selectedComponentPath } }

    package var visibleDuplicateGroups: [DuplicateApplicationGroup] {
        let query = duplicateSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        return duplicateGroups.filter { group in
            query.isEmpty || group.name.localizedCaseInsensitiveContains(query) || group.copies.contains { copy in
                copy.application.name.localizedCaseInsensitiveContains(query) || copy.application.id.localizedCaseInsensitiveContains(query) ||
                    copy.application.bundleID.localizedCaseInsensitiveContains(query) || copy.role.title.localizedCaseInsensitiveContains(query) ||
                    copy.edition.title.localizedCaseInsensitiveContains(query)
            }
        }
    }

    package func replaceDuplicates(_ snapshot: DuplicateReviewSnapshot) {
        hasScannedDuplicates = true
        duplicateGroups = snapshot.groups
        duplicateUnreadableRoots = snapshot.unreadableRoots
        duplicateWarning = snapshot.incomplete ? "Some discovery locations could not be verified. Duplicate removal requires a complete review." : nil
        duplicateSizes = [:]
        duplicateRetention = nil
        if let proof = review?.duplicateProof {
            let group = snapshot.groups.first { $0.id == proof.groupID }
            let targetPresent = group?.copies.contains { proof.target.matchesReviewedCopy($0.application) && $0.canReviewRemoval } == true
            let retainedPresent = group?.copies.contains { proof.retained.matchesReviewedCopy($0.application) && $0.isViableRetainedCopy } == true
            if snapshot.incomplete || !targetPresent || !retainedPresent {
                cancelReview()
                message = "The selected or retained copy changed. Review the duplicate group again."
            }
        }
    }

    package func clearDuplicateInventory() {
        duplicateGroups = []
        duplicateWarning = nil
        duplicateUnreadableRoots = []
        duplicateSizes = [:]
        duplicateRetention = nil
        hasScannedDuplicates = false
        if review?.intent == .duplicate { cancelReview() }
    }

    package func chooseDuplicateRetention(groupID: String, targetID: String) {
        guard duplicateWarning == nil, !isBusy, pending == nil,
              let group = duplicateGroups.first(where: { $0.id == groupID && $0.complete }),
              let target = group.copies.first(where: { $0.application.id == targetID && $0.canReviewRemoval }),
              protectionReason(for: target.application) == nil else { return }
        let decision = DuplicateRetentionSelection(group: group, target: target)
        if !decision.choices.isEmpty { duplicateRetention = decision }
    }

    package func cancelDuplicateRetention() { duplicateRetention = nil }

    package func beginDuplicateSize(_ app: InstalledApplication) -> Bool {
        guard duplicateGroups.contains(where: { $0.copies.contains(where: { app.matchesReviewedCopy($0.application) }) }) else { return false }
        if let estimate = duplicateSizes[app.id] {
            switch estimate {
            case .bytes, .loading: return false
            case .unknown: break
            }
        }
        cancelDuplicateSize()
        duplicateSizes[app.id] = .loading
        return true
    }

    package func finishDuplicateSize(_ app: InstalledApplication, bytes: Int64?) {
        guard duplicateSizes[app.id] == .loading,
              duplicateGroups.contains(where: { $0.copies.contains(where: { app.matchesReviewedCopy($0.application) }) }) else { return }
        duplicateSizes[app.id] = bytes.map(DuplicateSizeDisplay.bytes) ?? .unknown
    }

    package func cancelDuplicateSize() {
        duplicateSizes = duplicateSizes.filter { $0.value != .loading }
    }

    package func componentProtectionReason(_ component: InstalledComponent) -> String? {
        if preferences.protectedPaths.contains(component.id) || preferences.protectedBundleIDs.contains(where: {
            $0.caseInsensitiveCompare(component.bundleID) == .orderedSame
        }) { return "Personally protected" }
        return component.protectionReason
    }

    package var visibleComponents: [InstalledComponent] {
        let query = componentSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        return components.filter { component in
            let matchesKind = componentFilter == .all || (componentFilter == .widgets && component.kind == .widget) ||
                (componentFilter == .plugIns && component.kind == .plugIn)
            return matchesKind && (preferences.showProtectedApps || componentProtectionReason(component) == nil) &&
                (query.isEmpty || component.name.localizedCaseInsensitiveContains(query) ||
                    component.id.localizedCaseInsensitiveContains(query) || component.bundleID.localizedCaseInsensitiveContains(query) ||
                    component.host?.name.localizedCaseInsensitiveContains(query) == true)
        }
    }

    package func setComponentDirectories(_ directories: [InstalledComponentDirectory]) { componentDirectories = directories }

    package func replaceComponents(_ snapshot: InstalledComponentsSnapshot, directories: [InstalledComponentDirectory]) {
        hasScannedComponents = true
        componentDirectories = directories
        components = snapshot.components.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        componentUnreadableRoots = snapshot.unreadableRoots
        componentWarning = snapshot.incomplete ? "Some widget or plug-in locations could not be read. Scan again before removing a component." : nil
        if let selectedComponentPath, !components.contains(where: { $0.id == selectedComponentPath }) { self.selectedComponentPath = nil }
        if let review = componentReview, !snapshot.components.contains(where: { review.target.matchesReviewedCopy($0) }) || snapshot.incomplete {
            cancelReview()
            message = "The reviewed component or its inventory changed. Review it again."
        }
    }

    package func selectComponent(_ component: InstalledComponent) {
        guard !isBusy, components.contains(where: { $0.id == component.id }) else { return }
        selectedComponentPath = component.id
    }

    package func setComponentReview(_ value: ComponentCleanupReview) {
        let keepSelection = componentReview.map { $0.target.matchesReviewedCopy(value.target) && $0.candidate == value.candidate } == true
        let selected = keepSelection ? selectedIDs.contains(value.candidate.id) : value.canRemove
        cancelReview()
        componentReview = value
        selectedComponentPath = value.target.id
        mode = .components
        reviewID = UUID()
        if value.canRemove && selected { selectedIDs = [value.candidate.id] }
        message = nil
    }

    package func clearComponentInventory() {
        components = []
        selectedComponentPath = nil
        componentWarning = nil
        componentUnreadableRoots = []
        hasScannedComponents = false
        if componentReview != nil { cancelReview() }
    }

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
        replaceBackupCatalog(record.backups)
        replaceHealthCatalog(record.health)
    }

    package func replaceBackupCatalog(_ catalog: ApplicationBackupCatalog?) {
        backupCatalog = catalog
        if catalog?.pending != nil && !isMutating { backupReview = nil }
        if mode == .backups && !archiveSectionAvailable {
            mode = catalog?.history.isEmpty == false ? .activity : .applications
        }
    }

    package func setBackupReview(_ action: AppCleanerBackupReview.Action) {
        guard archiveSectionAvailable, !hasPendingApplicationOperation else { return }
        backupReview = AppCleanerBackupReview(action: action)
        confirmation = nil
        duplicateRetention = nil
        mode = .backups
    }

    package func dismissBackupReview() { backupReview = nil }

    package func acceptsBackupReview(_ id: UUID) -> Bool {
        !isBusy && !hasPendingApplicationOperation && backupReview?.id == id
    }

    package func selectHealthTarget(_ app: InstalledApplication?) {
        healthTarget = app
        healthScan = nil
        healthReview = nil
        selectedHealthTrashItems = []
        ignoredHealthFindings = []
        mode = .health
    }

    package func replaceHealthScope(_ scope: ApplicationHealthScope) {
        healthScope = scope
        healthScan = nil
        healthReview = nil
        selectedHealthTrashItems = []
        ignoredHealthFindings = []
    }

    package func selectHealthTrashItems(_ paths: [URL]) { selectedHealthTrashItems = paths }

    package func replaceHealthScan(_ scan: ApplicationHealthScan) {
        healthTarget = scan.application
        healthScope = scan.scope
        healthScan = scan
        ignoredHealthFindings = []
    }

    package func ignoreHealthFinding(_ id: String) { ignoredHealthFindings.insert(id) }

    package func setHealthReview(_ value: ApplicationHealthRecoveryReview) {
        guard !hasPendingApplicationOperation else { return }
        healthReview = AppCleanerHealthReview(value: value)
        mode = .health
    }

    package func dismissHealthReview() { healthReview = nil }

    package func acceptsHealthReview(_ id: UUID) -> Bool {
        !isBusy && !hasPendingApplicationOperation && healthReview?.id == id
    }

    package func replaceHealthCatalog(_ catalog: ApplicationHealthCatalog?) {
        healthCatalog = catalog
        if catalog?.pending != nil && !isMutating {
            healthReview = nil
            backupReview = nil
            confirmation = nil
            duplicateRetention = nil
        }
    }

    package func clearHealthSession() {
        healthTarget = nil
        healthScope = nil
        healthScan = nil
        healthReview = nil
        selectedHealthTrashItems = []
        ignoredHealthFindings = []
    }

    package func applyPreferences(_ next: ApplicationCleanerPreferences, protectedDirectories: [String]) {
        let protectionChanged = self.protectedDirectories != protectedDirectories ||
            preferences.protectedBundleIDs != next.protectedBundleIDs || preferences.protectedPaths != next.protectedPaths ||
            preferences.protectRunningApps != next.protectRunningApps
        let discoveryChanged = preferences.additionalDiscoveryRoots != next.additionalDiscoveryRoots ||
            preferences.additionalDiscoveryApprovals != next.additionalDiscoveryApprovals
        let componentRootsChanged = preferences.approvedComponentRoots != next.approvedComponentRoots
        let monitoringChanged = preferences.smartDeleteEnabled != next.smartDeleteEnabled ||
            preferences.approvedTrashRoots != next.approvedTrashRoots
        preferences = next
        if discoveryChanged {
            clearDuplicateInventory()
            apps = []
            hasScanned = false
            warning = nil
            if review != nil { cancelReview() }
        }
        if componentRootsChanged { clearComponentInventory() }
        if monitoringChanged {
            replaceSmartDeleteProposals([], monitoring: false, warning: nil)
        }
        self.protectedDirectories = protectedDirectories
        if !didLoadPreferences {
            didLoadPreferences = true
            mode = next.startupMode == .dropZone ? .dropZone : .applications
        }
        if protectionChanged { duplicateRetention = nil }
        if protectionChanged, review != nil || componentReview != nil {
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
        let sameTarget = previous.map { $0.target.matchesReviewedCopy(value.target) && $0.intent == value.intent } == true && smartDeleteReview == proposal
        review = value
        componentReview = nil
        smartDeleteReview = proposal
        if value.intent == .duplicate { mode = .duplicates }
        else { mode = proposal == nil ? .applications : .leftovers }
        reviewID = UUID()
        if proposal == nil { selectedPath = value.target.id }
        confirmation = nil
        if value.intent == .duplicate {
            selectedIDs = []
        } else {
            selectedIDs = Set(value.candidates.compactMap { candidate in
                guard candidate.canSelect else { return nil }
                if sameTarget, previousByID[candidate.id] == candidate {
                    return previousSelection.contains(candidate.id) ? candidate.id : nil
                }
                return candidate.recommendedSelection ? candidate.id : nil
            })
        }
        message = nil
    }

    package func cancelReview() {
        review = nil
        componentReview = nil
        smartDeleteReview = nil
        reviewID = nil
        selectedIDs.removeAll()
        confirmation = nil
    }

    package func setSelected(_ candidate: ApplicationDataCandidate, _ selected: Bool) {
        guard !isBusy, candidate.canSelect, review?.candidates.contains(candidate) == true || componentReview?.candidate == candidate else { return }
        if selected { selectedIDs.insert(candidate.id) } else { selectedIDs.remove(candidate.id) }
        confirmation = nil
    }

    package func toggleCategory(_ category: ApplicationDataCategory) {
        let options = review?.candidates.filter { $0.category == category && $0.canSelect } ?? []
        let select = !options.allSatisfy { selectedIDs.contains($0.id) }
        for candidate in options { setSelected(candidate, select) }
    }

    package var selectedCandidates: [ApplicationDataCandidate] {
        if let review = componentReview {
            return review.canRemove && selectedIDs.contains(review.candidate.id) ? [review.candidate] : []
        }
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

    package var estimatedDuplicateBundleSize: Int64? {
        guard let review, review.intent == .duplicate, case .bytes(let bytes) = duplicateSizes[review.target.id] else { return nil }
        return bytes
    }

    package var managedRemoval: Bool {
        review?.candidates.contains { $0.category == .applicationBundle && $0.availability == .managedRemoval } == true
    }

    package var canSubmit: Bool {
        guard !isBusy, !hasPendingApplicationOperation else { return false }
        if let component = componentReview { return componentWarning == nil && component.canRemove && selectedIDs == [component.candidate.id] }
        guard warning == nil, let review else { return false }
        switch review.intent {
        case .leftovers:
            guard let proposal = smartDeleteReview, smartDeleteProposals.contains(proposal) else { return false }
            return !selectedCandidates.isEmpty
        case .duplicate:
            return duplicateWarning == nil && review.duplicateProof != nil &&
                selectedCandidates.count == 1 && selectedCandidates.first?.category == .applicationBundle
        case .uninstall:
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
        !hasPendingApplicationOperation && confirmation == value && reviewID == value.reviewID && Set(selectedCandidates.map(\.id)) == value.selectedIDs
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
