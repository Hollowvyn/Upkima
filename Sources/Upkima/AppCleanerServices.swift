import AppKit
import AppCleanerFeature
import InstalledApps
import LocalStore
import RuleApplication
import UniformTypeIdentifiers

/// The shell supplies local storage and macOS presentation to the Cleaner.
/// Its worker and selections remain alive independently of the app window.
extension AppSession {
    func attachAppCleaner(_ connection: Store) async {
        // A reopened store replaces the idle service. A pending operation is
        // authenticated and reconciled before the user can start another.
        await stopSmartDelete()
        cleanerTask?.cancel()
        appCleaner.end()
        appCleaner.dismissBackupReview()
        appCleaner.dismissHealthReview()
        cleanerManagedReview = nil
        let journal = ApplicationCleanupJournal(read: { [weak connection] in
            guard let connection else { throw StorageError("Local storage is unavailable.") }
            return try connection.loadApplicationManagement()
        }, write: { [weak connection] expected, replacement in
            guard let connection else { throw StorageError("Local storage is unavailable.") }
            try connection.saveApplicationManagement(replacement, replacing: expected)
        })
        let protection: @Sendable () async throws -> ApplicationCleanerProtection = { [weak connection] in
            guard let connection else { throw StorageError("Local storage is unavailable.") }
            let preferences = try await journal.record().preferences
            let config = try connection.read().configuration
            return ApplicationCleanerProtection(userProtectedDirectories: config.effectiveProtectedDirectoryPaths,
                                                lockedBundleIDs: preferences.protectedBundleIDs,
                                                lockedPaths: preferences.protectedPaths,
                                                protectRunningApplications: preferences.protectRunningApps)
        }
        let service: ApplicationCleanerService
        if let fixture = cleanerFixtureRoot {
            service = ApplicationCleanerService(inventory: installedApps, registry: applicationOperations,
                                                journal: journal, readProtection: protection,
                                                trash: ApplicationTrashMutation(trashDirectory: { _ in fixture.appending(component: ".Trash") }),
                                                quitApplication: { _ in false },
                                                inspectOpenFiles: { _, _ in ApplicationOpenFileEvidence(paths: [], status: .unavailable) },
                                                allowManagedRemoval: false)
        } else {
            service = ApplicationCleanerService(inventory: installedApps, registry: applicationOperations,
                                                journal: journal, readProtection: protection)
        }
        cleanerJournal = journal
        cleanerService = service
        attachApplicationBackups(connection, cleanupJournal: journal)
        attachApplicationHealth(connection, cleanupJournal: journal, protection: protection)
        do {
            let record = try await journal.record()
            appCleaner.loadRecord(record, protectedDirectories: config.effectiveProtectedDirectoryPaths)
            // Legacy path-only records are hints until the user approves the exact directory again.
            await installedApps.applyDiscoveryApprovals(record.preferences.additionalDiscoveryApprovals ?? [],
                                                        unapprovedHints: record.preferences.additionalDiscoveryRoots)
            await attachSmartDelete(journal: journal, protection: protection)
            if record.pending != nil { recoverAppCleaner(service) }
            else if record.backups?.pending != nil { recoverBackups() }
            else if record.health?.pending != nil { recoverHealth() }
        } catch {
            appCleaner.report("Couldn’t verify Cleaner activity. \(error.localizedDescription)")
        }
    }

    private func recoverAppCleaner(_ service: ApplicationCleanerService) {
        guard appCleaner.begin(.recovering) else { return }
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await service.recover()
                try await loadCleanerRecord(service)
                appCleaner.end(message: "Reviewed the interrupted application operation. See Activity.")
            } catch {
                try? await loadCleanerRecord(service)
                appCleaner.end(message: error.localizedDescription)
            }
            if destination == .appCleaner && !appCleaner.hasScanned { refreshAppCleaner() }
        }
    }

    func cleanerIcon(_ url: URL) -> NSImage? {
        guard !testing, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    func refreshAppCleaner() {
        guard let service = cleanerService, appCleaner.begin(.scanning) else { return }
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            do {
                if let fixture = cleanerFixtureRoot { try await Self.prepareCleanerFixture(fixture) }
                let snapshot = try await service.refresh()
                guard cleanerService === service else { return }
                appCleaner.replaceInventory(snapshot)
                try await loadCleanerRecord(service)
                appCleaner.end()
            } catch { appCleaner.end(message: error.localizedDescription) }
        }
    }

    func sendCleanerAction(_ action: AppCleanerAction) {
        switch action {
        case .refresh: refreshAppCleaner()
        case .select(let app): appCleaner.select(app)
        case .review(let app): beginCleanerReview(app)
        case .chooseRelatedFiles: chooseCleanerLibrary()
        case .quitAndReview: quitAndReviewCleanerApp()
        case .drop(let urls): reviewDroppedApplications(urls)
        case .chooseApplications: chooseCleanerApplications()
        case .reviewLeftovers(let proposal): beginSmartDeleteReview(proposal)
        case .ignoreLeftovers(let id): ignoreSmartDeleteProposal(id)
        case .refreshLeftovers: refreshSmartDelete()
        case .refreshComponents: refreshComponents()
        case .selectComponent(let component): appCleaner.selectComponent(component)
        case .reviewComponent(let component): beginComponentReview(component)
        case .setComponentRoots(let roots): setComponentRoots(roots)
        case .setComponentProtection(let component, let value): setComponentProtection(component, value: value)
        case .refreshDuplicates: refreshDuplicates()
        case .chooseDuplicateRetention(let groupID, let targetID): appCleaner.chooseDuplicateRetention(groupID: groupID, targetID: targetID)
        case .cancelDuplicateRetention:
            if appCleaner.duplicateRetention != nil {
                appCleaner.cancelDuplicateRetention()
                if router.pendingAppUpdates { showAppUpdates() }
            }
        case .reviewDuplicate(let groupID, let targetID, let retainedID): beginDuplicateReview(groupID: groupID, targetID: targetID, retainedID: retainedID)
        case .chooseDiscoveryRoots: chooseDiscoveryRoots()
        case .reapproveDiscoveryRoot(let url): approveDiscoveryRoots([url])
        case .removeDiscoveryRoot(let url): removeDiscoveryRoot(url)
        case .estimateDuplicateSize(let app): estimateDuplicateSize(app)
        case .cancelDuplicateSize: cancelDuplicateSize()
        case .refreshBackups: refreshBackups()
        case .reviewBackupRestore(let id): beginBackupRestoreReview(id)
        case .reviewBackupRemoval(let id): beginBackupRemovalReview(id)
        case .verifyBackup(let id): verifyBackup(id)
        case .confirmBackupReview(let id): performBackupReview(id)
        case .cancelBackupReview: cancelBackupReview()
        case .recoverBackup: recoverBackups()
        case .closeUnresolvedBackup(let id): closeUnresolvedBackup(id)
        case .inspectHealth(let app): inspectHealth(app)
        case .changeHealthApplication: changeHealthApplication()
        case .refreshHealth: refreshHealth()
        case .chooseHealthLibrary: chooseHealthLibrary()
        case .revokeHealthLibrary: revokeHealthLibrary()
        case .chooseHealthTrash: chooseHealthTrash()
        case .revokeHealthTrash(let root): revokeHealthTrash(root)
        case .chooseHealthItems: chooseHealthItems()
        case .clearHealthItems: clearHealthItems()
        case .ignoreHealthFinding(let id): appCleaner.ignoreHealthFinding(id)
        case .reviewHealthRecovery(let candidate): beginHealthRecoveryReview(candidate)
        case .quitAndReviewHealth(let id): quitAndReviewHealth(id)
        case .confirmHealthRecovery(let id, let confirmed): performHealthRecovery(id, confirmed: confirmed)
        case .cancelHealthReview: cancelHealthReview()
        case .recoverHealth: recoverHealth()
        case .closeUnresolvedHealth(let id): closeUnresolvedHealth(id)
        case .reveal(let url):
            if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            else { NSWorkspace.shared.activateFileViewerSelecting([url.deletingLastPathComponent()]) }
        case .setProtection(let app, let value): setPersonalAppProtection(app, value: value)
        case .cancelReview: appCleaner.cancelReview(); cleanerManagedReview = nil
        case .skipDropped(let path):
            appCleaner.cancelReview()
            appCleaner.finishDroppedCopy(path)
            if let next = appCleaner.selectedApp { beginCleanerReview(next) }
        case .prepareRemoval:
            if appCleaner.mode == .components { prepareComponentRemoval() } else { prepareCleanerRemoval() }
        case .confirmRemoval(let confirmation):
            if appCleaner.componentReview != nil { performComponentRemoval(confirmation) } else { performCleanerRemoval(confirmation) }
        case .cancelConfirmation:
            appCleaner.dismissConfirmation()
            if !appCleaner.isMutating { cleanerManagedReview = nil }
            if router.pendingAppUpdates { showAppUpdates() }
        case .stopOperation: cleanerTask?.cancel()
        case .restore(let activityID, let candidateID): restoreCleanerItem(activityID: activityID, candidateID: candidateID)
        case .checkRecovery: if let service = cleanerService { recoverAppCleaner(service) }
        case .archiveUnresolved(let activityID): closeUnresolvedCleanerOperation(activityID)
        case .showSettings: showSettings()
        }
    }

    func beginCleanerReview(_ app: InstalledApplication, library: URL? = nil) {
        if let fixture = cleanerFixtureRoot, let library,
           !library.resolvingSymlinksInPath().path.hasPrefix(fixture.resolvingSymlinksInPath().path + "/") {
            appCleaner.report("UpkimaDebug can review related files only in its disposable fixture Library.")
            return
        }
        guard let service = cleanerService, appCleaner.begin(.reviewing) else { return }
        cleanerManagedReview = nil
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            do {
                let review = try await service.review(app, authorizedLibrary: library)
                guard cleanerService === service else { return }
                appCleaner.setReview(review)
                appCleaner.end()
            } catch {
                appCleaner.cancelReview()
                appCleaner.end(message: error.localizedDescription)
            }
        }
    }

    private func chooseCleanerLibrary() {
        guard !appCleaner.isBusy, let review = appCleaner.review, review.intent != .duplicate else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Review Related Files"
        panel.message = "Choose this home’s Library to review known support paths for \(review.target.name). Backup and other users’ Libraries cannot be approved."
        panel.directoryURL = cleanerFixtureRoot.map { $0.appending(path: "Home/Library") } ?? URL.homeDirectory.appending(component: "Library")
        if panel.runModal() == .OK, let url = panel.url {
            if let proposal = appCleaner.smartDeleteReview { beginSmartDeleteReview(proposal, library: url) }
            else { beginCleanerReview(review.target, library: url) }
        }
    }

    private func quitAndReviewCleanerApp() {
        guard let service = cleanerService, let review = appCleaner.review, !appCleaner.preferences.protectRunningApps,
              confirm("Quit \(review.target.name)?", "Save your work first. Upkima will request a normal quit and check again before reviewing removal.", "Quit & Review"),
              appCleaner.begin(.reviewing) else { return }
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            do {
                let refreshed = try await service.quitAndReview(review)
                guard cleanerService === service else { return }
                appCleaner.setReview(refreshed)
                appCleaner.end()
            } catch { appCleaner.end(message: error.localizedDescription) }
        }
    }

    private func chooseCleanerApplications() {
        guard !appCleaner.isBusy else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = cleanerFixtureRoot.map { $0.appending(component: "Applications") } ?? URL(fileURLWithPath: "/Applications")
        panel.prompt = "Review Applications"
        if panel.runModal() == .OK { reviewDroppedApplications(panel.urls) }
    }

    private func reviewDroppedApplications(_ urls: [URL]) {
        guard let service = cleanerService, appCleaner.begin(.scanning) else { return }
        guard !urls.isEmpty else { appCleaner.end(message: "No local applications were provided."); return }
        // Debug builds use only generated fixtures. A drop cannot grant them
        // access to or permission to remove applications on the host Mac.
        let approved = urls.filter { url in
            guard let fixture = cleanerFixtureRoot else { return true }
            return url.resolvingSymlinksInPath().path.hasPrefix(fixture.resolvingSymlinksInPath().path + "/")
        }
        guard !approved.isEmpty else { appCleaner.end(message: "UpkimaDebug reviews only its disposable application fixtures."); return }
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            do {
                if let fixture = cleanerFixtureRoot { try await Self.prepareCleanerFixture(fixture) }
                let result = try await service.resolveDroppedApplications(approved)
                guard cleanerService === service else { return }
                if let snapshot = result.snapshot { appCleaner.replaceInventory(snapshot) }
                let accepted = result.accepted.map(\.id)
                let rejected = result.rejected.map { "\($0.url.lastPathComponent): \($0.reason)" }
                let ignored = urls.count - approved.count
                var messages = rejected
                if ignored > 0 { messages.append("\(ignored) item(s) outside the debug fixture were ignored.") }
                appCleaner.queueDrops(accepted, rejected: messages)
                appCleaner.end()
                // A drop opens the first read-only review. Each distinct copy
                // is queued once, and every subsequent removal needs approval.
                if let app = appCleaner.selectedApp { beginCleanerReview(app) }
            } catch { appCleaner.end(message: error.localizedDescription) }
        }
    }

    private func prepareCleanerRemoval() {
        guard appCleaner.canSubmit, let service = cleanerService, let review = appCleaner.review else { return }
        let selected = appCleaner.selectedCandidates.count
        if let proof = review.duplicateProof {
            appCleaner.setConfirmation(managed: false, message: "Move the selected copy at \(proof.target.id) to Trash. Upkima will recheck that \(proof.retained.id) remains installed and verify the exact target before moving it. Associated data is protected.")
            return
        }
        if !appCleaner.managedRemoval {
            let text = "Move \(selected) reviewed item(s) for \(review.target.name) to macOS Trash. " +
                "Upkima checks their current identities and protects related applications before each move. You can cancel without changing files."
            appCleaner.setConfirmation(managed: false, message: text)
            return
        }
        guard appCleaner.begin(.confirming) else { return }
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            do {
                let managed = try await service.reviewManagedRemoval(review)
                guard cleanerService === service else { return }
                cleanerManagedReview = managed
                appCleaner.end()
                appCleaner.setConfirmation(managed: true, message: managed.summary + "\n\nHomebrew removal may be irreversible. Only separately selected related files are reviewed for Trash afterward.")
            } catch {
                cleanerManagedReview = nil
                appCleaner.end(message: error.localizedDescription)
            }
        }
    }

    private func performCleanerRemoval(_ confirmation: AppCleanerConfirmation) {
        guard appCleaner.accepts(confirmation), let service = cleanerService, let review = appCleaner.review,
              !confirmation.managed || cleanerManagedReview != nil, appCleaner.begin(.removing) else { return }
        let managed = confirmation.managed ? cleanerManagedReview : nil
        let proposal = appCleaner.smartDeleteReview
        cleanerManagedReview = nil
        appCleaner.dismissConfirmation()
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await service.execute(review, selectedIDs: confirmation.selectedIDs, managedRemoval: managed) { progress in
                    await MainActor.run { [weak self] in
                        self?.appCleaner.updateProgress("Processed \(progress.completed) of \(progress.total) selected items…")
                    }
                }
                try await loadCleanerRecord(service)
                appCleaner.cancelReview()
                appCleaner.finishDroppedCopy(review.target.id)
                if let proposal { await smartDeleteMonitor?.dismiss(proposal.id) }
                appCleaner.mode = .activity
                if let snapshot = await service.cachedInventory() { appCleaner.replaceInventory(snapshot) }
                if review.intent == .duplicate { await reloadDuplicates() }
                appCleaner.end(message: result.reason ?? "Application operation finished. Review the individual results in Activity.")
                // Invalidate any stale update offers, even if another check was in flight.
                appUpdateRuntime.inventoryDidChange()
                refreshSmartDelete()
            } catch {
                try? await loadCleanerRecord(service)
                appCleaner.cancelReview()
                appCleaner.mode = .activity
                if let snapshot = await service.cachedInventory() { appCleaner.replaceInventory(snapshot) }
                if review.intent == .duplicate { await reloadDuplicates() }
                appCleaner.end(message: error.localizedDescription)
                appUpdateRuntime.inventoryDidChange()
                refreshSmartDelete()
            }
        }
    }

    private func restoreCleanerItem(activityID: UUID, candidateID: String) {
        guard let service = cleanerService, !appCleaner.isBusy,
              confirm("Restore reviewed item?", "Upkima verifies its identity and original location. Existing files are never replaced.", "Restore"),
              appCleaner.begin(.restoring) else { return }
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await service.undo(activityID: activityID, candidateID: candidateID)
                try await loadCleanerRecord(service)
                if let snapshot = await service.cachedInventory() { appCleaner.replaceInventory(snapshot) }
                if result.target.component != nil { await reloadComponents(service) }
                appCleaner.end(message: result.reason ?? "Restore finished. See Activity.")
                appUpdateRuntime.inventoryDidChange()
            } catch { try? await loadCleanerRecord(service); appCleaner.end(message: error.localizedDescription) }
        }
    }

    private func closeUnresolvedCleanerOperation(_ id: UUID) {
        guard let service = cleanerService, appCleaner.pending?.id == id, appCleaner.pending?.status == .needsReview,
              !appCleaner.isBusy,
              confirm("Close unresolved application operation?", "Keep the uncertain result and available receipts in Activity. Upkima will make no further changes for this operation.", "Close Without Cleanup"),
              appCleaner.begin(.recovering) else { return }
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            do {
                let archived = try await service.archiveUnresolved(activityID: id)
                try await loadCleanerRecord(service)
                appCleaner.end(message: archived.reason ?? "Closed without further cleanup. Review the recorded result in Activity.")
                appUpdateRuntime.inventoryDidChange()
            } catch { appCleaner.end(message: error.localizedDescription) }
        }
    }

    func saveCleanerPreferences(_ preferences: ApplicationCleanerPreferences) {
        guard let journal = cleanerJournal, appCleaner.begin(.reviewing) else { return }
        let previous = appCleaner.preferences
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await journal.updatePreferences(preferences)
                let current = try await journal.record()
                guard cleanerJournal === journal else { return }
                appCleaner.loadRecord(current, protectedDirectories: config.effectiveProtectedDirectoryPaths)
                let next = current.preferences
                let changedProtection = previous.protectedBundleIDs != next.protectedBundleIDs ||
                    previous.protectedPaths != next.protectedPaths || previous.protectRunningApps != next.protectRunningApps
                let changedDiscovery = previous.additionalDiscoveryApprovals != next.additionalDiscoveryApprovals ||
                    previous.additionalDiscoveryRoots != next.additionalDiscoveryRoots
                if changedDiscovery {
                    cancelDuplicateSize()
                    await installedApps.applyDiscoveryApprovals(next.additionalDiscoveryApprovals ?? [], unapprovedHints: next.additionalDiscoveryRoots)
                    appUpdateRuntime.inventoryDidChange()
                }
                if previous.smartDeleteEnabled != next.smartDeleteEnabled || previous.approvedTrashRoots != next.approvedTrashRoots || changedProtection || changedDiscovery {
                    await configureSmartDelete(next)
                }
                appCleaner.end()
                if appCleaner.mode == .components, previous.approvedComponentRoots != next.approvedComponentRoots || changedProtection || changedDiscovery {
                    refreshComponents()
                } else if appCleaner.mode == .duplicates, changedDiscovery || changedProtection {
                    refreshDuplicates()
                } else if appCleaner.mode == .applications, changedDiscovery {
                    refreshAppCleaner()
                }
            } catch { appCleaner.end(message: error.localizedDescription); tell(error.localizedDescription, error: true) }
        }
    }

    private func setPersonalAppProtection(_ app: InstalledApplication, value: Bool) {
        var next = appCleaner.preferences
        if app.bundleID.isEmpty {
            if value { next.protectedPaths.insert(app.id) } else { next.protectedPaths.remove(app.id) }
        } else if value {
            next.protectedBundleIDs.insert(app.bundleID.lowercased())
        } else {
            next.protectedBundleIDs = next.protectedBundleIDs.filter { $0.caseInsensitiveCompare(app.bundleID) != .orderedSame }
            next.protectedPaths.remove(app.id)
        }
        saveCleanerPreferences(next)
    }

    func loadCleanerRecord(_ service: ApplicationCleanerService) async throws {
        let record = try await service.record()
        guard cleanerService === service else { return }
        appCleaner.loadRecord(record, protectedDirectories: config.effectiveProtectedDirectoryPaths)
    }

    nonisolated static func prepareCleanerFixture(_ root: URL) async throws {
        let files = FileManager.default
        let marker = root.appending(component: ".created")
        if files.fileExists(atPath: root.path) {
            guard ApplicationDataIdentity.read(at: root)?.isDirectory == true,
                  let created = ApplicationDataIdentity.read(at: marker), !created.isDirectory else {
                throw StorageError("The disposable Cleaner fixture could not be verified. Choose a fresh Debug data directory.")
            }
            return
        }
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        let applications = root.appending(component: "Applications")
        let library = root.appending(path: "Home/Library")
        try files.createDirectory(at: applications, withIntermediateDirectories: true)
        try files.createDirectory(at: root.appending(component: ".Trash"), withIntermediateDirectories: true)
        let fixtures = [("Sample Notes", "org.fixture.notes", "1.0"),
                        ("Old Launcher", "com.fixture.launcher", "5.0"),
                        ("New Launcher", "com.fixture.launcher", "6.0")]
        var createdSupport = Set<String>()
        for (name, identifier, version) in fixtures {
            let contents = applications.appending(path: "\(name).app/Contents")
            let executable = contents.appending(path: "MacOS/Sample")
            try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            let metadata = ["CFBundleIdentifier": identifier, "CFBundleName": name, "CFBundleShortVersionString": version,
                            "CFBundleVersion": "1", "CFBundleExecutable": "Sample"]
            try PropertyListEncoder().encode(metadata).write(to: contents.appending(component: "Info.plist"), options: .withoutOverwriting)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable, options: .withoutOverwriting)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
            guard createdSupport.insert(identifier).inserted else { continue }
            let support = library.appending(path: "Application Support/\(identifier)")
            try files.createDirectory(at: support, withIntermediateDirectories: true)
            try Data("Synthetic application history".utf8).write(to: support.appending(component: "History.db"), options: .withoutOverwriting)
            let preferences = library.appending(component: "Preferences")
            try files.createDirectory(at: preferences, withIntermediateDirectories: true)
            try Data("Synthetic preferences".utf8).write(to: preferences.appending(component: identifier + ".plist"), options: .withoutOverwriting)
        }
        try Data().write(to: marker, options: .withoutOverwriting)
    }
}
