import AppKit
import AppCleanerFeature
import InstalledApps

extension AppSession {
    func showAppComponents() {
        guard !busy, !hasPresentation else { return }
        router.cleaner()
        notice = nil
        appCleaner.mode = .components
        if appCleaner.componentReview == nil { refreshComponents() }
    }

    func refreshComponents() {
        guard let service = cleanerService, appCleaner.begin(.scanning) else { return }
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            do {
                if let fixture = cleanerFixtureRoot { try await Self.prepareCleanerFixture(fixture) }
                let directories = await installedApps.componentDirectories()
                guard cleanerService === service else { return }
                appCleaner.setComponentDirectories(directories)
                let snapshot = try await service.refreshComponents()
                guard cleanerService === service else { return }
                appCleaner.replaceComponents(snapshot, directories: directories)
                try await loadCleanerRecord(service)
                appCleaner.end()
            } catch {
                guard cleanerService === service else { return }
                appCleaner.clearComponentInventory()
                appCleaner.end(message: error.localizedDescription)
            }
        }
    }

    func beginComponentReview(_ component: InstalledComponent) {
        guard let service = cleanerService, appCleaner.components.contains(where: { $0.id == component.id }),
              appCleaner.begin(.reviewing) else { return }
        cleanerManagedReview = nil
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            do {
                let review = try await service.reviewComponent(component)
                guard cleanerService === service else { return }
                appCleaner.setComponentReview(review)
                appCleaner.end()
            } catch {
                guard cleanerService === service else { return }
                appCleaner.cancelReview()
                appCleaner.end(message: error.localizedDescription)
            }
        }
    }

    func prepareComponentRemoval() {
        guard appCleaner.canSubmit, let review = appCleaner.componentReview else { return }
        appCleaner.setConfirmation(managed: false, message:
            "Move the verified standalone component at \(review.target.id) to macOS Trash. Upkima checks its current identity, location and protection before moving it. Other application files are retained.")
    }

    func performComponentRemoval(_ confirmation: AppCleanerConfirmation) {
        guard appCleaner.accepts(confirmation), let service = cleanerService, let review = appCleaner.componentReview,
              appCleaner.begin(.removing) else { return }
        appCleaner.dismissConfirmation()
        cleanerTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await service.executeComponent(review) { progress in
                    await MainActor.run { [weak self] in self?.appCleaner.updateProgress("Processed \(progress.completed) of \(progress.total) selected items…") }
                }
                guard cleanerService === service else { return }
                try await loadCleanerRecord(service)
                appCleaner.cancelReview()
                await reloadComponents(service)
                appCleaner.mode = .activity
                appCleaner.end(message: result.reason ?? "Component operation finished. See Activity.")
            } catch {
                guard cleanerService === service else { return }
                try? await loadCleanerRecord(service)
                appCleaner.cancelReview()
                await reloadComponents(service)
                appCleaner.mode = .activity
                appCleaner.end(message: error.localizedDescription)
            }
        }
    }

    func reloadComponents(_ service: ApplicationCleanerService) async {
        let snapshot = try? await service.refreshComponents()
        guard cleanerService === service else { return }
        guard let snapshot else { appCleaner.clearComponentInventory(); return }
        let directories = await installedApps.componentDirectories()
        guard cleanerService === service else { return }
        appCleaner.replaceComponents(snapshot, directories: directories)
    }

    func setComponentRoots(_ roots: [URL]) {
        let directories = appCleaner.componentDirectories
        guard roots.allSatisfy({ root in directories.contains { $0.url == root } }) else {
            appCleaner.report("Choose only the listed widget and plug-in directories.")
            return
        }
        var next = appCleaner.preferences
        next.approvedComponentRoots = directories.filter { roots.contains($0.url) }.map(\.url)
        saveCleanerPreferences(next)
    }

    func setComponentProtection(_ component: InstalledComponent, value: Bool) {
        var next = appCleaner.preferences
        if value { next.protectedPaths.insert(component.id) }
        else { next.protectedPaths.remove(component.id) }
        saveCleanerPreferences(next)
    }
}
