import AppKit
import AppCleanerFeature
import InstalledApps
import LocalStore

extension AppSession {
    func attachSmartDelete(journal: ApplicationCleanupJournal,
                           protection: @escaping @Sendable () async throws -> ApplicationCleanerProtection) async {
        let generation = UUID()
        smartDeleteGeneration = generation
        smartDeleteRevision = 0
        let fixture = cleanerFixtureRoot
        let monitor = SmartDeleteMonitor(inventory: installedApps, registry: applicationOperations, journal: journal,
                                         readProtection: protection, trashDirectory: Self.smartDeleteTrashResolver(fixture)) { [weak self] state in
            await MainActor.run { [weak self] in
                guard let self, self.smartDeleteGeneration == generation, state.revision > self.smartDeleteRevision else { return }
                self.smartDeleteRevision = state.revision
                let preferences = self.appCleaner.preferences
                guard preferences.smartDeleteEnabled else {
                    self.appCleaner.replaceSmartDeleteProposals([], monitoring: false, warning: nil)
                    return
                }
                let approved = preferences.approvedTrashRoots
                let proposals = state.proposals.filter { proposal in
                    approved.contains { SmartDeleteTrashRoot.sameLocation($0, proposal.trash.root) }
                }
                self.appCleaner.replaceSmartDeleteProposals(proposals, monitoring: state.monitoring && !approved.isEmpty, warning: state.warning)
            }
        }
        smartDeleteMonitor = monitor
        await configureSmartDelete(appCleaner.preferences)
    }

    nonisolated private static func smartDeleteTrashResolver(_ fixture: URL?) -> @Sendable (URL) throws -> URL {
        if let fixture {
            return { _ in fixture.appending(component: ".Trash") }
        }
        return ApplicationTrashMutation.systemTrash
    }

    func configureSmartDelete(_ preferences: ApplicationCleanerPreferences) async {
        guard let monitor = smartDeleteMonitor else { return }
        var roots = preferences.approvedTrashRoots
        if let fixture = cleanerFixtureRoot {
            let allowed = fixture.appending(component: ".Trash")
            roots = roots.filter { SmartDeleteTrashRoot.sameLocation($0, allowed) }
            if preferences.smartDeleteEnabled && !roots.isEmpty {
                do { try await Self.prepareCleanerFixture(fixture) }
                catch {
                    await monitor.configure(enabled: false, approvedTrashRoots: [])
                    appCleaner.replaceSmartDeleteProposals([], monitoring: false, warning: error.localizedDescription)
                    return
                }
            }
        }
        await monitor.configure(enabled: preferences.smartDeleteEnabled, approvedTrashRoots: roots)
    }

    func stopSmartDelete() async {
        await detachSmartDelete()?.stop()
    }

    func cancelSmartDeleteForTermination() {
        let monitor = detachSmartDelete()
        Task { await monitor?.stop() }
    }

    private func detachSmartDelete() -> SmartDeleteMonitor? {
        let monitor = smartDeleteMonitor
        smartDeleteGeneration = UUID()
        smartDeleteMonitor = nil
        smartDeleteRevision = 0
        appCleaner.replaceSmartDeleteProposals([], monitoring: false, warning: nil)
        return monitor
    }

    func showSmartDelete() {
        guard !busy, !hasPresentation else { return }
        showAppCleaner()
        appCleaner.mode = .leftovers
    }

    func refreshSmartDelete() {
        guard smartDeleteMonitor != nil, appCleaner.preferences.smartDeleteEnabled else { return }
        Task { [weak self] in
            guard let self else { return }
            await configureSmartDelete(appCleaner.preferences)
        }
    }

    func ignoreSmartDeleteProposal(_ id: UUID) {
        guard !appCleaner.isBusy, let monitor = smartDeleteMonitor else { return }
        if appCleaner.smartDeleteReview?.id == id { appCleaner.cancelReview() }
        Task { await monitor.dismiss(id) }
    }

    func beginSmartDeleteReview(_ proposal: SmartDeleteProposal, library: URL? = nil) {
        guard let service = cleanerService, appCleaner.smartDeleteProposals.contains(proposal),
              appCleaner.begin(.reviewing) else { return }
        cleanerManagedReview = nil
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            do {
                let review = try await service.reviewSmartDelete(proposal, authorizedLibrary: library)
                guard cleanerService === service else { return }
                guard appCleaner.smartDeleteProposals.contains(proposal) else {
                    appCleaner.end(message: "The leftover proposal was withdrawn. Scan again to verify the application.")
                    return
                }
                if let snapshot = await service.cachedInventory() { appCleaner.replaceInventory(snapshot) }
                guard appCleaner.smartDeleteProposals.contains(proposal) else {
                    appCleaner.end(message: "The leftover proposal was withdrawn. Scan again to verify the application.")
                    return
                }
                appCleaner.setReview(review, proposal: proposal)
                appCleaner.end()
            } catch {
                guard cleanerService === service else { return }
                appCleaner.cancelReview()
                appCleaner.end(message: error.localizedDescription)
                refreshSmartDelete()
            }
        }
    }

    func chooseSmartDeleteTrash() {
        guard !appCleaner.isBusy else { return }
        let fixture = cleanerFixtureRoot
        Task { [weak self] in
            guard let self else { return }
            do {
                if let fixture { try await Self.prepareCleanerFixture(fixture) }
                guard !appCleaner.isBusy else { return }
                await presentSmartDeleteTrashPicker(fixture)
            } catch { tell(error.localizedDescription, error: true) }
        }
    }

    private func presentSmartDeleteTrashPicker(_ fixture: URL?) async {
        let resolver = Self.smartDeleteTrashResolver(fixture)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = try? resolver(URL.homeDirectory)
        panel.prompt = "Allow Monitoring"
        panel.message = "Choose an accessible macOS Trash directory to monitor for moved application bundles. Only matching app metadata is inspected."
        guard panel.runModal() == .OK, let selected = panel.url else { return }
        do {
            let approved = try await Task.detached(priority: .utility) {
                try SmartDeleteTrashRoot.approve(selected, resolver: resolver)
            }.value
            var preferences = appCleaner.preferences
            if !preferences.approvedTrashRoots.contains(where: { SmartDeleteTrashRoot.sameLocation($0, approved.url) }) {
                preferences.approvedTrashRoots.append(approved.url)
                saveCleanerPreferences(preferences)
            }
        } catch { tell(error.localizedDescription, error: true) }
    }
}
