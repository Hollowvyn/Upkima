import AppKit
import AppCleanerFeature
import InstalledApps
import LocalStore
import RuleApplication
import RuleCore

extension AppSession {
    func attachApplicationHealth(_ connection: Store, cleanupJournal: ApplicationCleanupJournal,
                                 protection: @escaping ApplicationHealthService.ReadProtection) {
        let journal = ApplicationHealthRecoveryJournal(cleanup: cleanupJournal)
        let fixture = cleanerFixtureRoot
        let resolver: @Sendable (URL) throws -> URL
        if let fixture { resolver = { _ in fixture.appending(component: ".Trash") } }
        else { resolver = ApplicationTrashMutation.systemTrash }
        let inspector = ApplicationHealthInspector(inventory: installedApps, readHistory: {
            try await cleanupJournal.record().history
        }, readHistoricalPaths: { [weak connection] in
            guard let connection else { throw StorageError("Local history is unavailable.") }
            return try connection.read().history.compactMap { Self.healthHistoricalPath($0) }
        }, trashResolver: resolver)
        let quit: ApplicationHealthService.QuitApplication?
        #if DEBUG
        if let processes = healthFixtureProcesses {
            quit = { app in await processes.quit(app) }
        } else if fixture != nil {
            quit = { _ in false }
        } else {
            quit = nil
        }
        #else
        quit = nil
        #endif
        healthService = ApplicationHealthService(inventory: installedApps, registry: applicationOperations,
            cleanupJournal: cleanupJournal, journal: journal, inspector: inspector, readProtection: protection,
            mutation: ApplicationHealthRecoveryMutation(trashDirectory: resolver), quitApplication: quit)
        appCleaner.clearHealthSession()
    }

    /// Adapt authenticated completed regular-file Trash receipts without
    /// probing the Trash or granting a new folder permission.
    private nonisolated static func healthHistoricalPath(_ activity: Activity) -> ApplicationHealthHistoricalPath? {
        guard activity.trashed == true, activity.canUndo, let receipt = activity.receipt, receipt.isExternal,
              let result = receipt.result, Engine.validDirectoryPath(receipt.rootPath), Engine.validDirectoryPath(receipt.folder),
              safeHealthPathComponent(receipt.source), safeHealthPathComponent(receipt.target),
              receipt.rootID.inode == receipt.rootStamp.inode, receipt.destinationID.inode == receipt.destinationStamp.inode else { return nil }
        let original = URL(fileURLWithPath: receipt.rootPath, isDirectory: true).appending(component: receipt.source)
        let trash = URL(fileURLWithPath: receipt.folder, isDirectory: true).appending(component: receipt.target)
        return ApplicationHealthHistoricalPath(id: activity.id, date: activity.date, originalURL: original, trashURL: trash,
            fileIdentity: ApplicationFileIdentity(device: result.identity.device, inode: result.identity.inode,
                birthSeconds: result.birth.seconds, birthNanoseconds: result.birth.nanoseconds),
            originalParentIdentity: ApplicationFileIdentity(device: receipt.rootID.device, inode: receipt.rootID.inode,
                birthSeconds: receipt.rootStamp.seconds, birthNanoseconds: receipt.rootStamp.nanos),
            trashRootIdentity: ApplicationFileIdentity(device: receipt.destinationID.device, inode: receipt.destinationID.inode,
                birthSeconds: receipt.destinationStamp.seconds, birthNanoseconds: receipt.destinationStamp.nanos))
    }

    private nonisolated static func safeHealthPathComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.utf8.contains(0)
    }

    func showAppHealth() {
        guard !busy, !hasPresentation else { return }
        router.cleaner()
        notice = nil
        appCleaner.mode = .health
        if appCleaner.healthScan == nil { refreshHealth() }
    }

    func inspectHealth(_ app: InstalledApplication) {
        guard !busy, !hasPresentation, !appCleaner.isBusy else { return }
        router.cleaner()
        notice = nil
        appCleaner.selectHealthTarget(app)
        refreshHealth()
    }

    func changeHealthApplication() {
        guard !appCleaner.isBusy, !hasPresentation else { return }
        appCleaner.selectHealthTarget(nil)
        if !appCleaner.hasScanned { refreshAppCleaner() }
    }

    func refreshHealth() {
        guard let target = appCleaner.healthTarget else {
            refreshAppCleaner()
            return
        }
        runHealthWork(.diagnosingHealth, permitsPending: true) { service in
            let scan = try await service.scan(target, selectedTrashItems: self.appCleaner.selectedHealthTrashItems)
            self.appCleaner.replaceHealthScan(scan)
            return nil
        }
    }

    func chooseHealthLibrary() {
        guard !appCleaner.isBusy, !hasPresentation, appCleaner.healthTarget != nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = cleanerFixtureRoot.map { $0.appending(path: "Home/Library") } ?? URL.homeDirectory.appending(component: "Library")
        panel.prompt = "Approve Library"
        panel.message = "Approve your exact Library for this App Health session. Only known paths for the selected application are checked."
        if panel.runModal() == .OK, let url = panel.url { approveHealthLibrary(url) }
    }

    func approveHealthLibrary(_ url: URL) {
        runHealthWork(.diagnosingHealth, permitsPending: true) { service in
            let scope = try await service.approveLibrary(url)
            self.appCleaner.replaceHealthScope(scope)
            try await self.scanCurrentHealthTarget(service)
            return nil
        }
    }

    func revokeHealthLibrary() {
        runHealthWork(.diagnosingHealth, permitsPending: true) { service in
            let scope = await service.revokeLibrary()
            self.appCleaner.replaceHealthScope(scope)
            try await self.scanCurrentHealthTarget(service)
            return nil
        }
    }

    func chooseHealthTrash() {
        guard !appCleaner.isBusy, !hasPresentation, appCleaner.healthTarget != nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.directoryURL = cleanerFixtureRoot.map { $0.appending(component: ".Trash") } ?? URL.homeDirectory.appending(component: ".Trash")
        panel.prompt = "Approve Trash Location"
        panel.message = "Approve the exact Trash folder for this App Health session. Upkima checks paths reported by the selected application's processes and explicitly selected items."
        if panel.runModal() == .OK { approveHealthTrash(panel.urls) }
    }

    func approveHealthTrash(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        runHealthWork(.diagnosingHealth, permitsPending: true) { service in
            var errors: [String] = []
            for url in urls {
                do { _ = try await service.approveTrashRoot(url) }
                catch { errors.append(url.lastPathComponent + ": " + error.localizedDescription) }
            }
            self.appCleaner.replaceHealthScope(await service.approvals())
            try await self.scanCurrentHealthTarget(service)
            return errors.isEmpty ? nil : errors.joined(separator: " · ")
        }
    }

    func revokeHealthTrash(_ url: URL) {
        runHealthWork(.diagnosingHealth, permitsPending: true) { service in
            let scope = await service.revokeTrashRoot(url)
            self.appCleaner.replaceHealthScope(scope)
            try await self.scanCurrentHealthTarget(service)
            return nil
        }
    }

    func chooseHealthItems() {
        guard !appCleaner.isBusy, !hasPresentation, let root = appCleaner.healthScope?.trashRoots.first else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.directoryURL = root.url
        panel.prompt = "Inspect Selected Items"
        panel.message = "Choose exact items inside an approved Trash location for this selected application. Uncertain ownership remains informational."
        if panel.runModal() == .OK {
            appCleaner.selectHealthTrashItems(panel.urls)
            refreshHealth()
        }
    }

    func clearHealthItems() {
        appCleaner.selectHealthTrashItems([])
        refreshHealth()
    }

    private func scanCurrentHealthTarget(_ service: ApplicationHealthService) async throws {
        if let target = appCleaner.healthTarget {
            appCleaner.replaceHealthScan(try await service.scan(target, selectedTrashItems: appCleaner.selectedHealthTrashItems))
        }
    }

    func beginHealthRecoveryReview(_ candidate: ApplicationHealthRecoveryCandidate) {
        guard !hasPresentation, !appUpdates.isInstalling,
              appCleaner.healthScan?.recoveryCandidates.contains(candidate) == true else { return }
        runHealthWork(.reviewingHealth) { service in
            let review = try await service.reviewRecovery(candidate)
            try self.presentHealthReview(review)
            return nil
        }
    }

    private func presentHealthReview(_ review: ApplicationHealthRecoveryReview) throws {
        try Task.checkCancellation()
        guard destination == .appCleaner, appCleaner.mode == .health, !hasPresentation,
              !appUpdates.isInstalling, !appCleaner.hasPendingApplicationOperation else {
            throw StorageError("The view or application state changed during health review. Open App Health and review again.")
        }
        appCleaner.setHealthReview(review)
    }

    func cancelHealthReview() {
        if appCleaner.healthReview != nil {
            appCleaner.dismissHealthReview()
            if router.pendingAppUpdates { showAppUpdates() }
        }
    }

    func quitAndReviewHealth(_ id: UUID) {
        guard appCleaner.acceptsHealthReview(id), let review = appCleaner.healthReview?.value, review.canQuit,
              !appUpdates.isInstalling else { return }
        appCleaner.dismissHealthReview()
        let progress = healthProgress()
        runHealthWork(.quittingForHealth) { service in
            let updated = try await service.quitAndReview(review, progress: progress)
            try self.presentHealthReview(updated)
            return nil
        }
    }

    func performHealthRecovery(_ id: UUID, confirmed: Bool) {
        guard appCleaner.acceptsHealthReview(id), confirmed, let review = appCleaner.healthReview?.value, review.canRestore,
              !appUpdates.isInstalling else { return }
        appCleaner.dismissHealthReview()
        let progress = healthProgress()
        runHealthWork(.restoringHealthData) { service in
            let activity = try await service.restore(review, confirmedOriginalLocation: confirmed, progress: progress)
            if activity.outcome == .restored {
                self.appCleaner.selectHealthTarget(review.candidate.target)
                self.appCleaner.mode = .activity
                return "Restored the reviewed application data to " + activity.plan.destinationURL.path + "."
            }
            return activity.reason ?? "Review the recovery result in Activity."
        }
    }

    func recoverHealth() {
        runHealthWork(.recovering, permitsPending: true) { service in
            let result = try await service.recover()
            return result.pending?.issue ?? "Reviewed the interrupted application data recovery. See Activity."
        }
    }

    func closeUnresolvedHealth(_ id: UUID) {
        guard !appCleaner.isBusy, appCleaner.healthCatalog?.pending?.id == id,
              confirm("Close unresolved application recovery?", "The exact recorded paths and uncertain result remain in Activity. Closing the record makes no further file changes.", "Close Without Further Changes") else { return }
        runHealthWork(.recovering, permitsPending: true) { service in
            _ = try await service.closeUnresolved(id)
            return "Closed the interrupted recovery with its recorded evidence."
        }
    }

    private func healthProgress() -> ApplicationHealthService.Progress {
        { [weak self] value in await MainActor.run { self?.appCleaner.updateProgress(value.message) } }
    }

    private func runHealthWork(_ work: AppCleanerWork, permitsPending: Bool = false,
                               operation: @escaping @MainActor (ApplicationHealthService) async throws -> String?) {
        guard let service = healthService, permitsPending || !appCleaner.hasPendingApplicationOperation,
              appCleaner.begin(work) else { return }
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            var message: String?
            do { message = try await operation(service) }
            catch is CancellationError { message = "Health check cancelled. Review any recorded recovery result before continuing." }
            catch { message = error.localizedDescription }
            guard healthService === service else { return }
            do {
                if let cleanerService { try await loadCleanerRecord(cleanerService) }
                else { appCleaner.replaceHealthCatalog(try await service.catalog()) }
            } catch { message = [message, "Couldn’t reload application Activity. " + error.localizedDescription].compactMap { $0 }.joined(separator: "\n") }
            appCleaner.end(message: message)
            if work == .restoringHealthData || work == .recovering { refreshSmartDelete() }
            if router.pendingAppUpdates && !hasPresentation { showAppUpdates() }
        }
    }
}
