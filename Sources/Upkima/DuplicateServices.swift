import AppKit
import AppCleanerFeature
import InstalledApps

extension AppSession {
    func showDuplicates() {
        guard !busy, !hasPresentation else { return }
        router.cleaner()
        notice = nil
        appCleaner.mode = .duplicates
        if appCleaner.review?.intent != .duplicate { refreshDuplicates() }
    }

    func refreshDuplicates() {
        guard let service = cleanerService, appCleaner.begin(.scanning) else { return }
        cancelDuplicateSize()
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            do {
                if let fixture = cleanerFixtureRoot { try await Self.prepareCleanerFixture(fixture) }
                let snapshot = try await service.duplicateGroups()
                guard cleanerService === service else { return }
                appCleaner.replaceDuplicates(snapshot)
                if let apps = await installedApps.cachedSnapshot() { appCleaner.replaceInventory(apps) }
                try await loadCleanerRecord(service)
                appCleaner.end()
            } catch {
                guard cleanerService === service else { return }
                appCleaner.clearDuplicateInventory()
                appCleaner.end(message: error.localizedDescription)
            }
        }
    }

    func reloadDuplicates() async {
        cancelDuplicateSize()
        guard let service = cleanerService else { return }
        let snapshot = try? await service.duplicateGroups()
        guard cleanerService === service else { return }
        if let snapshot { appCleaner.replaceDuplicates(snapshot) }
        else { appCleaner.clearDuplicateInventory() }
    }

    func beginDuplicateReview(groupID: String, targetID: String, retainedID: String) {
        guard let service = cleanerService, let selection = appCleaner.duplicateRetention,
              selection.group.id == groupID, selection.target.application.id == targetID,
              selection.choices.contains(where: { $0.application.id == retainedID }), appCleaner.begin(.reviewing) else { return }
        appCleaner.cancelDuplicateRetention()
        cleanerManagedReview = nil
        cancelDuplicateSize()
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            do {
                let review = try await service.reviewDuplicate(groupID: groupID, targetID: targetID, retainedID: retainedID)
                guard cleanerService === service else { return }
                appCleaner.setReview(review)
                appCleaner.end()
            } catch {
                guard cleanerService === service else { return }
                appCleaner.cancelReview()
                appCleaner.end(message: error.localizedDescription)
            }
        }
    }

    func chooseDiscoveryRoots() {
        guard !appCleaner.isBusy, !appCleaner.hasPendingApplicationOperation else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = cleanerFixtureRoot ?? URL(fileURLWithPath: "/Applications")
        panel.prompt = "Approve Selected Folders"
        panel.message = "Choose specific folders containing application copies. Upkima includes application metadata in its shared local inventory. SmartDelete does not continuously watch these additional folders."
        if panel.runModal() == .OK { approveDiscoveryRoots(panel.urls) }
    }

    func approveDiscoveryRoots(_ urls: [URL]) {
        guard !urls.isEmpty, !appCleaner.hasPendingApplicationOperation, appCleaner.begin(.reviewing) else { return }
        let inventory = installedApps
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            var accepted: [ApplicationDiscoveryRootApproval] = []
            var rejected: [String] = []
            for url in urls {
                do { accepted.append(try await inventory.approveDiscoveryRoot(url)) }
                catch { rejected.append("\(url.lastPathComponent): \(error.localizedDescription)") }
            }
            var next = appCleaner.preferences
            var approvals = next.additionalDiscoveryApprovals ?? []
            for proof in accepted {
                approvals.removeAll { SmartDeleteTrashRoot.sameLocation($0.url, proof.url) }
                approvals.append(proof)
                next.additionalDiscoveryRoots.removeAll { hint in
                    SmartDeleteTrashRoot.sameLocation(hint, proof.url)
                }
            }
            next.additionalDiscoveryApprovals = approvals
            appCleaner.end()
            if !accepted.isEmpty { saveCleanerPreferences(next) }
            if !rejected.isEmpty { appCleaner.report(rejected.joined(separator: " · ")) }
        }
    }

    func removeDiscoveryRoot(_ url: URL) {
        var next = appCleaner.preferences
        next.additionalDiscoveryApprovals = (next.additionalDiscoveryApprovals ?? []).filter { !SmartDeleteTrashRoot.sameLocation($0.url, url) }
        next.additionalDiscoveryRoots.removeAll { SmartDeleteTrashRoot.sameLocation($0, url) }
        saveCleanerPreferences(next)
    }

    func estimateDuplicateSize(_ app: InstalledApplication) {
        cancelDuplicateSize()
        guard appCleaner.beginDuplicateSize(app) else { return }
        let generation = UUID()
        duplicateSizeGeneration = generation
        duplicateSizeTask = Task { [weak self] in
            do {
                guard let self else { return }
                let permitted = await installedApps.mayEstimateBundleSize(app)
                let bytes = permitted ? try await ApplicationBundleSize.estimate(app) : nil
                guard duplicateSizeGeneration == generation, !Task.isCancelled else { return }
                let stillPermitted = await installedApps.mayEstimateBundleSize(app)
                guard duplicateSizeGeneration == generation, !Task.isCancelled else { return }
                appCleaner.finishDuplicateSize(app, bytes: stillPermitted ? bytes : nil)
                duplicateSizeTask = nil
            } catch {
                guard let self, duplicateSizeGeneration == generation, !Task.isCancelled else { return }
                appCleaner.finishDuplicateSize(app, bytes: nil)
                duplicateSizeTask = nil
            }
        }
    }

    func cancelDuplicateSize() {
        duplicateSizeGeneration = UUID()
        duplicateSizeTask?.cancel()
        duplicateSizeTask = nil
        appCleaner.cancelDuplicateSize()
    }
}
