#if DEBUG
import Foundation
import InstalledApps
import LocalStore
import RuleApplication
import RuleCore

extension AppSession {
    /// Seeds an authentic v2.7-style archive and journal entry for the
    /// keyboard workflow that verifies existing archive recovery. This is
    /// available only in an isolated test session and has no app command.
    func seedLegacyArchiveFixture(_ app: InstalledApplication) async throws -> ApplicationBackupEntry {
        guard testing, let fixture = cleanerFixtureRoot, let journal = backupJournal, let connection = store,
              !appCleaner.isBusy, !hasPresentation, !busy else { throw ApplicationBackupError.busy }
        try await Self.prepareCleanerFixture(fixture)
        let applications = fixture.appending(component: "Applications").resolvingSymlinksInPath().pathComponents
        let selected = app.url.resolvingSymlinksInPath().pathComponents
        guard selected.starts(with: applications), selected.count > applications.count,
              app.location == .applicationRoot, let current = try await installedApps.revalidate(app),
              let identity = ApplicationDataIdentity.read(at: current.url), identity.file == current.identity,
              testing, store === connection, backupJournal === journal else { throw ApplicationBackupError.changed }
        let source = try ApplicationBackupSource(application: current, identity: identity)
        guard let ticket = await applicationOperations.reserve(kind: .backup, url: current.url, bundleID: current.bundleID,
                                                                 copyIdentity: identity.file.token) else {
            throw ApplicationBackupError.busy
        }
        do {
            let entry = try await seedLegacyArchiveFixture(source: source, fixture: fixture, journal: journal, connection: connection)
            await applicationOperations.release(ticket)
            return entry
        } catch {
            await applicationOperations.release(ticket)
            throw error
        }
    }

    private func seedLegacyArchiveFixture(source: ApplicationBackupSource, fixture: URL,
                                          journal: ApplicationBackupJournal, connection: Store) async throws -> ApplicationBackupEntry {
        let currentCatalog = try await journal.catalog()
        guard currentCatalog.pending == nil, testing, store === connection, backupJournal === journal else {
            throw ApplicationBackupError.busy
        }
        let mutation = ApplicationBackupMutation(trashDirectory: { _ in fixture.appending(component: ".Trash") })
        let protected = config.protectedDirectoryPaths
        let library = fixture.appending(path: "Home/Library")
        let root = try await Task.detached(priority: .utility) {
            try mutation.makeDefaultRoot(library: library, userProtectedDirectories: protected)
        }.value
        let expected = library.appending(path: "Backups/Upkima/Applications")
        guard testing, store === connection, backupJournal === journal,
              SmartDeleteTrashRoot.sameLocation(root.url, expected), source.isCurrent() else {
            throw ApplicationBackupError.changed
        }
        // Write the legacy location and its protection before publishing the
        // archive, exactly as the previous version did.
        var previousConfiguration = config
        previousConfiguration.setApplicationBackupLocation(ApplicationBackupLocation(path: root.url.path, approvalToken: root.locationToken))
        guard save(previousConfiguration) else { throw StorageError("Couldn’t save the legacy archive fixture location.") }
        let plan = try mutation.prepareCreate(source: source, root: root, userProtectedDirectories: protected)
        try await journal.beginCreate(plan)
        do {
            let workspace = try mutation.makeCreateWorkspace(plan, userProtectedDirectories: protected)
            let archive = try await ApplicationArchiveCodec().create(source: source.originalURL, identity: source.identity,
                workspace: workspace.url, workspaceIdentity: workspace.identity)
            let verified = try mutation.verifyCreateStage(plan, workspace: workspace, archive: archive)
            try await journal.markCreateVerified(verified)
            guard testing, store === connection, backupJournal === journal, source.isCurrent(),
                  config.applicationBackupProtectedRoots.contains(root.url.path) else { throw ApplicationBackupError.changed }
            let entry = try mutation.publishCreate(verified, userProtectedDirectories: protected)
            _ = try await journal.commitCreate(entry, operationID: plan.id)
            appCleaner.replaceBackupCatalog(try await journal.catalog())
            return entry
        } catch {
            // Preserve a failed synthetic stage for the same explicit legacy
            // recovery flow. Never clear a prepared operation or source app.
            try? await journal.markNeedsReview(plan.id, reason: error.localizedDescription)
            if let catalog = try? await journal.catalog() { appCleaner.replaceBackupCatalog(catalog) }
            throw error
        }
    }
}
#endif
