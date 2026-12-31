import AppKit
import AppCleanerFeature
import AppUpdates
import InstalledApps
import LocalStore
import RuleApplication
import RuleCore

extension AppSession {
    func attachApplicationBackups(_ connection: Store, cleanupJournal: ApplicationCleanupJournal) {
        let journal = ApplicationBackupJournal(cleanup: cleanupJournal)
        let fixture = cleanerFixtureRoot
        let mutation = fixture.map { root in
            ApplicationBackupMutation(trashDirectory: { _ in root.appending(component: ".Trash") })
        } ?? ApplicationBackupMutation()
        let protection: ApplicationBackupService.ReadProtection = { [weak connection] in
            guard let connection else { throw StorageError("Local storage is unavailable.") }
            let preferences = try await cleanupJournal.record().preferences
            let configuration = try connection.read().configuration
            // The dedicated archive operation may remove an explicitly reviewed
            // archive from its managed root. Independent user locks still apply.
            return ApplicationCleanerProtection(userProtectedDirectories: configuration.protectedDirectoryPaths,
                                                lockedBundleIDs: preferences.protectedBundleIDs,
                                                lockedPaths: preferences.protectedPaths,
                                                protectRunningApplications: preferences.protectRunningApps)
        }
        backupJournal = journal
        backupService = ApplicationBackupService(inventory: installedApps, registry: applicationOperations,
                                                  cleanupJournal: cleanupJournal, journal: journal,
                                                  readProtection: protection, readRoots: { [weak connection] in
            guard let connection else { throw StorageError("Local storage is unavailable.") }
            return try await Self.backupRoots(connection, journal: journal, fixture: fixture)
        }, mutation: mutation)
        appCleaner.setBackupLocation(config.currentApplicationBackupLocation?.path)
    }

    /// The saved token authorizes one exact current root. Historical entries
    /// keep their recorded root identities and their paths remain protected.
    private nonisolated static func backupRoots(_ connection: Store, journal: ApplicationBackupJournal,
                                                fixture: URL?) async throws -> ApplicationBackupRootAccess {
        let configuration = try connection.read().configuration
        let protectedPaths = configuration.applicationBackupProtectedRoots
        let catalog = try await journal.catalog()
        var current: ApplicationBackupRoot?
        if let location = configuration.currentApplicationBackupLocation {
            let url = URL(fileURLWithPath: location.path, isDirectory: true)
            if isWithinBackupFixture(url, fixture: fixture), let root = try? ApplicationBackupMutation().approveRoot(url),
               root.locationToken == location.approvalToken, root.url.path == location.path {
                current = root
            }
        }
        var historical = catalog.entries.filter { !$0.isRemoved }.map(\.root)
        if let pending = catalog.pending {
            let root: ApplicationBackupRoot = switch pending.plan {
            case .create(let plan): plan.root
            case .restore(let plan): plan.entry.root
            case .removal(let plan): plan.entry.root
            case .sourceRemoval(let plan): plan.entry.root
            }
            historical.append(root)
        }
        historical = historical.filter { root in
            protectedPaths.contains(root.url.path) && isWithinBackupFixture(root.url, fixture: fixture)
        }
        return ApplicationBackupRootAccess(current: current, approved: historical + [current].compactMap { $0 },
                                           protectedPaths: protectedPaths)
    }

    private nonisolated static func isWithinBackupFixture(_ url: URL, fixture: URL?) -> Bool {
        guard let fixture else { return true }
        let root = fixture.resolvingSymlinksInPath().pathComponents
        let path = url.resolvingSymlinksInPath().pathComponents
        return path.starts(with: root)
    }

    func showBackups() {
        guard !busy, !hasPresentation else { return }
        router.cleaner()
        notice = nil
        appCleaner.mode = .backups
        refreshBackups()
    }

    func refreshBackups() {
        runBackupWork(.scanning, permitsPending: true) { _ in
            guard let connection = self.store, let journal = self.backupJournal else {
                throw StorageError("Local archive history is unavailable.")
            }
            let roots = try await Self.backupRoots(connection, journal: journal, fixture: self.cleanerFixtureRoot)
            self.appCleaner.setBackupLocationWarning(self.config.currentApplicationBackupLocation != nil && roots.current == nil
                ? "The configured location is unavailable or its identity changed. Choose the location again for future archives." : nil)
            return nil
        }
    }

    func chooseBackupLocation() {
        guard canChangeProtectedDirectories, !appCleaner.isBusy, !hasPresentation else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = cleanerFixtureRoot ?? URL.homeDirectory
        panel.prompt = "Use Selected Folder"
        panel.message = "Upkima uses a dedicated Upkima Backups/Applications directory inside the folder you select. Existing archives retain their original locations."
        if panel.runModal() == .OK, let parent = panel.url {
            setBackupLocation(parent: parent)
        }
    }

    func useDefaultBackupLocation() { setBackupLocation(parent: nil) }

    private func setBackupLocation(parent: URL?) {
        guard canChangeProtectedDirectories, !hasPresentation else { return }
        runBackupWork(.reviewing) { _ in
            _ = try await self.prepareBackupLocation(parent: parent)
            return "Future application archives will use the configured location."
        }
    }

    /// Create or reapprove the dedicated directory only after a user action.
    /// Commit its protection before passing any archive payload to the worker.
    private func prepareBackupLocation(parent: URL?) async throws -> ApplicationBackupRoot {
        guard canChangeProtectedDirectories, let connection = store else { throw ApplicationBackupError.busy }
        let fixture = cleanerFixtureRoot
        if let fixture { try await Self.prepareCleanerFixture(fixture) }
        if let parent, !Self.isWithinBackupFixture(parent, fixture: fixture) {
            throw ApplicationBackupError.protected("UpkimaDebug can create archives only in its disposable fixture directories.")
        }
        let library = fixture.map { $0.appending(path: "Home/Library") } ?? URL.homeDirectory.appending(component: "Library")
        let protectedDirectories = config.protectedDirectoryPaths
        let root = try await Task.detached(priority: .utility) {
            let mutation = ApplicationBackupMutation()
            if let parent { return try mutation.makeCustomRoot(parent: parent, userProtectedDirectories: protectedDirectories) }
            return try mutation.makeDefaultRoot(library: library, userProtectedDirectories: protectedDirectories)
        }.value
        try Task.checkCancellation()
        guard store === connection, canChangeProtectedDirectories,
              Self.isWithinBackupFixture(root.url, fixture: fixture) else { throw ApplicationBackupError.changed }
        var next = config
        next.setApplicationBackupLocation(ApplicationBackupLocation(path: root.url.path, approvalToken: root.locationToken))
        guard save(next) else { throw StorageError("Couldn’t save the protected archive location. Review the current folder rules and try again.") }
        appCleaner.setBackupLocationWarning(nil)
        return root
    }

    func beginBackupReview(_ app: InstalledApplication) {
        guard !busy, !hasPresentation, !appUpdates.isInstalling, appCleaner.canReviewBackup(app) else { return }
        router.cleaner()
        appCleaner.mode = .backups
        runBackupWork(.reviewing) { service in
            try await self.ensureBackupLocation()
            let review = try await service.reviewCreate(app)
            try self.presentBackupReview(.create(review))
            return nil
        }
    }

    func reviewBackupFromUpdate(_ app: InstalledApp) {
        guard !busy, !hasPresentation, !appUpdates.isBusy, !appCleaner.isBusy,
              !appCleaner.hasPendingApplicationOperation, let identity = app.copyIdentity else { return }
        router.cleaner()
        notice = nil
        appCleaner.mode = .backups
        runBackupWork(.reviewing) { service in
            let snapshot = try await self.installedApps.freshSnapshot()
            guard !snapshot.incomplete, let exact = snapshot.applications.first(where: {
                $0.id == app.id && $0.identity?.token == identity && $0.bundleID == app.bundleID &&
                    $0.version == app.version && $0.build == app.build
            }), self.appCleaner.canReviewBackup(exact) else {
                throw ApplicationBackupError.changed
            }
            self.appCleaner.replaceInventory(snapshot)
            try await self.ensureBackupLocation()
            let review = try await service.reviewCreate(exact)
            try self.presentBackupReview(.create(review))
            return nil
        }
    }

    private func ensureBackupLocation() async throws {
        if config.currentApplicationBackupLocation == nil {
            _ = try await prepareBackupLocation(parent: nil)
        }
        // A saved but unavailable/replaced root requires an explicit location
        // choice; the worker never silently reapproves the current path.
    }

    func beginBackupRestoreReview(_ id: UUID) {
        guard !hasPresentation, !appUpdates.isInstalling else { return }
        runBackupWork(.reviewing) { service in
            let review = try await service.reviewRestore(id)
            try self.presentBackupReview(.restore(review))
            return nil
        }
    }

    func beginBackupRemovalReview(_ id: UUID) {
        guard !hasPresentation, !appUpdates.isInstalling else { return }
        runBackupWork(.reviewing) { service in
            let review = try await service.reviewRemoval(id)
            try self.presentBackupReview(.remove(review))
            return nil
        }
    }

    func beginLooseBackupRemovalReview(_ id: UUID) {
        guard !hasPresentation, !appUpdates.isInstalling else { return }
        runBackupWork(.reviewing) { service in
            let review = try await service.reviewLooseSourceRemoval(id)
            try self.presentBackupReview(.removeLooseSource(review))
            return nil
        }
    }

    private func presentBackupReview(_ action: AppCleanerBackupReview.Action) throws {
        try Task.checkCancellation()
        guard destination == .appCleaner, appCleaner.mode == .backups, !hasPresentation,
              !appUpdates.isInstalling, !appCleaner.hasPendingApplicationOperation else {
            throw StorageError("The view or application state changed during archive review. Return to Backups and review again.")
        }
        appCleaner.setBackupReview(action)
    }

    func cancelBackupReview() {
        if appCleaner.backupReview != nil {
            appCleaner.dismissBackupReview()
            if router.pendingAppUpdates { showAppUpdates() }
        }
    }

    func performBackupReview(_ id: UUID) {
        guard appCleaner.acceptsBackupReview(id), let review = appCleaner.backupReview, !appUpdates.isInstalling else { return }
        let progress: ApplicationBackupService.Progress = { [weak self] value in
            await MainActor.run { self?.appCleaner.updateProgress(value.message) }
        }
        appCleaner.dismissBackupReview()
        switch review.action {
        case .create(let value):
            runBackupWork(.backingUp) { service in
                let entry = try await service.create(value, progress: progress)
                return "Verified archive created for \(entry.manifest.source.name)."
            }
        case .restore(let value):
            guard value.canRestore else { return }
            runBackupWork(.restoringArchive) { service in
                let receipt = try await service.restore(value, progress: progress)
                await self.reloadInventoryAfterBackupEffect()
                return "Restored the verified application to \(receipt.destinationURL.path)."
            }
        case .remove(let value):
            runBackupWork(.removingArchive) { service in
                _ = try await service.remove(value, progress: progress)
                return "Moved the selected archive and manifest to Trash."
            }
        case .removeLooseSource(let value):
            runBackupWork(.removingArchive) { service in
                _ = try await service.removeLooseSource(value, progress: progress)
                await self.reloadInventoryAfterBackupEffect()
                return "Moved the reviewed loose application to Trash. Its verified archive remains available."
            }
        }
    }

    func verifyBackup(_ id: UUID) {
        guard !hasPresentation, !appUpdates.isInstalling else { return }
        let progress: ApplicationBackupService.Progress = { [weak self] value in
            await MainActor.run { self?.appCleaner.updateProgress(value.message) }
        }
        runBackupWork(.verifyingArchive) { service in
            let entry = try await service.verify(id, progress: progress)
            return entry.isVerified ? "Archive verification passed." : entry.lastVerification.reason ?? "Archive needs review."
        }
    }

    func setBackupRetention(_ count: Int?) {
        runBackupWork(.reviewing) { service in
            _ = try await service.setRetention(count)
            return "Retention saved. Older archives remain available for individual review."
        }
    }

    func recoverBackups() {
        runBackupWork(.recovering, permitsPending: true) { service in
            let result = try await service.recover()
            if let pending = result.pending {
                return pending.issue ?? "The interrupted archive operation needs review."
            }
            await self.reloadInventoryAfterBackupEffect()
            return "Reviewed the interrupted archive operation. See Activity."
        }
    }

    func closeUnresolvedBackup(_ id: UUID) {
        guard !appCleaner.isBusy, appCleaner.backupCatalog?.pending?.id == id,
              confirm("Close unresolved archive operation?", "The exact recorded paths and uncertain result stay in Activity. Any remaining staging files are preserved for manual review.", "Close Without Further Changes") else { return }
        runBackupWork(.recovering, permitsPending: true) { service in
            _ = try await service.closeUnresolved(id)
            return "Closed the interrupted operation with its recorded evidence."
        }
    }

    private func reloadInventoryAfterBackupEffect() async {
        if let snapshot = await installedApps.cachedSnapshot() { appCleaner.replaceInventory(snapshot) }
        else if let snapshot = try? await installedApps.freshSnapshot() { appCleaner.replaceInventory(snapshot) }
        appCleaner.clearDuplicateInventory()
        appUpdateRuntime.inventoryDidChange()
    }

    private func runBackupWork(_ work: AppCleanerWork, permitsPending: Bool = false,
                               operation: @escaping @MainActor (ApplicationBackupService) async throws -> String?) {
        guard let service = backupService, permitsPending || !appCleaner.hasPendingApplicationOperation,
              appCleaner.begin(work) else { return }
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            var message: String?
            do { message = try await operation(service) }
            catch is CancellationError { message = "Archive operation cancelled. Check its recorded result before continuing." }
            catch { message = error.localizedDescription }
            guard backupService === service else { return }
            do { appCleaner.replaceBackupCatalog(try await service.catalog()) }
            catch { message = [message, "Couldn’t reload archive history. \(error.localizedDescription)"].compactMap { $0 }.joined(separator: "\n") }
            appCleaner.end(message: message)
            if work == .restoringArchive || work == .removingArchive || work == .recovering { refreshSmartDelete() }
            if router.pendingAppUpdates && !hasPresentation { showAppUpdates() }
        }
    }
}
