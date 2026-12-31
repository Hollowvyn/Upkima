import AppKit
import Foundation
import InstalledApps
import SharedUI
import SwiftUI

package struct AppCleanerBackupReview: Identifiable, Sendable {
    package enum Action: Sendable {
        case create(ApplicationBackupCreateReview)
        case restore(ApplicationBackupRestoreReview)
        case remove(ApplicationBackupRemovalReview)
        case removeLooseSource(ApplicationBackupLooseRemovalReview)
    }

    package let id = UUID()
    package let action: Action
}

@MainActor
extension AppCleanerViewModel {
    package func canReviewBackup(_ app: InstalledApplication) -> Bool {
        app.metadataComplete && app.identity != nil && app.hasExecutable && !app.bundleID.isEmpty &&
            app.location != .system && app.location != .runningOutsideRoots &&
            !["local.folderrules.app", "local.folderrules.debug.app"].contains(app.bundleID.lowercased())
    }

    func matchingBackups(for app: InstalledApplication) -> [ApplicationBackupEntry] {
        (backupCatalog?.entries ?? []).filter { entry in
            let source = entry.manifest.source
            return !entry.isRemoved && source.originalURL.path == app.id && source.bundleID == app.bundleID &&
                source.version == app.version && source.build == app.build
        }.sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }
}

@MainActor
struct ApplicationBackupsView: View {
    let model: AppCleanerViewModel
    let send: (AppCleanerAction) -> Void

    private var entries: [ApplicationBackupEntry] {
        (model.backupCatalog?.entries ?? []).filter { !$0.isRemoved }.sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }

    private var disabled: Bool { model.isBusy || model.hasPendingApplicationOperation }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            locationControls
            retentionControls
            if let pending = model.backupCatalog?.pending {
                pendingView(pending)
            }
            Divider()
            if entries.isEmpty {
                EmptyPane(symbol: "archivebox", title: "No application backups", message: "Create a verified archive of an application before an upgrade or from a historical copy in Duplicates. Application data stays separate.") {
                    Button("Choose an Application") {
                        model.mode = .applications
                        if !model.hasScanned { send(.refresh) }
                    }.disabled(model.isBusy)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(entries) { entry in
                            archiveRow(entry)
                            Divider()
                        }
                    }
                }
            }
            HStack {
                if let bytes = model.backupCatalog?.totalArchiveBytes {
                    Text("\(entries.count) archives · \(archiveSize(bytes)) recorded").font(.callout).foregroundStyle(.secondary)
                } else if model.backupCatalog != nil {
                    Text("\(entries.count) archives · Size unknown").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("View Activity") { model.mode = .activity }
            }
        }
    }

    private var locationControls: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Archive location").font(.callout.weight(.medium))
                Spacer()
                Menu("Location…") {
                    Button("Use Default Location") { send(.useDefaultBackupLocation) }
                    Button("Choose Custom Location…") { send(.chooseBackupLocation) }
                    if let path = model.backupLocationPath {
                        Button("Show in Finder") { send(.reveal(URL(fileURLWithPath: path))) }
                    }
                }.fixedSize().disabled(disabled)
            }
            Text(model.backupLocationPath ?? "Default: ~/Library/Backups/Upkima/Applications")
                .font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
            if let warning = model.backupLocationWarning { Text(warning).font(.caption).foregroundStyle(.orange) }
            Text("Changing the location affects future archives. Existing archives retain their recorded locations.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var retentionControls: some View {
        let catalog = model.backupCatalog ?? ApplicationBackupCatalog()
        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Retention").font(.callout.weight(.medium))
                Text("Older verified archives are marked for review. Removal always needs confirmation.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Menu(catalog.retentionCount.map { "Keep \($0) per installation" } ?? "Keep all") {
                ForEach([1, 3, 5, 10], id: \.self) { count in
                    Button("Keep \(count)") { send(.setBackupRetention(count)) }
                }
                Button("Keep All") { send(.setBackupRetention(nil)) }
            }.fixedSize().disabled(disabled)
        }
    }

    private func archiveRow(_ entry: ApplicationBackupEntry) -> some View {
        let source = entry.manifest.source
        let obsolete = model.backupCatalog?.retentionCandidateIDs.contains(entry.id) == true
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "archivebox").font(.title2).foregroundStyle(Color.pine).frame(width: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(source.name) \(source.version)").fontWeight(.medium)
                    Text(source.originalURL.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(source.originalURL.path)
                    Text(sourceName(source.source) + (source.build.isEmpty ? "" : " · Build \(source.build)"))
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Created \(entry.manifest.createdAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                    if obsolete { Label("Older than retention preference", systemImage: "clock").font(.caption).foregroundStyle(.orange) }
                }
                Spacer(minLength: 5)
                VStack(alignment: .trailing, spacing: 5) {
                    Text(archiveSize(entry.manifest.integrity.archiveBytes)).font(.callout).monospacedDigit()
                    Text(verificationTitle(entry.lastVerification.status)).font(.caption)
                        .foregroundStyle(entry.isVerified ? Color.pine : .orange)
                    Button("Preview Restore…") { send(.reviewBackupRestore(entry.id)) }.disabled(disabled)
                }
            }
            DisclosureGroup("Archive details") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.archiveURL.path).textSelection(.enabled)
                    Text(source.bundleID).textSelection(.enabled)
                    Text("SHA-256 \(entry.manifest.integrity.archiveSHA256)").font(.caption.monospaced()).textSelection(.enabled)
                    Text("Last checked \(entry.lastVerification.checkedAt.formatted(date: .abbreviated, time: .shortened))")
                    if let reason = entry.lastVerification.reason { Text(reason).foregroundStyle(.orange) }
                    Text(entry.manifest.restoreInstructions)
                }.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.font(.caption)
            HStack {
                Button("Verify") { send(.verifyBackup(entry.id)) }.disabled(disabled)
                Button("Show in Finder") { send(.reveal(entry.archiveURL)) }
                if canReviewLooseSource(entry) {
                    Button("Review Loose Copy Removal…") { send(.reviewLooseBackupSourceRemoval(entry.id)) }.disabled(disabled)
                }
                Spacer()
                Button("Remove…") { send(.reviewBackupRemoval(entry.id)) }.disabled(disabled)
            }
        }.padding(.vertical, 7).contextMenu {
            Button("Show in Finder") { send(.reveal(entry.archiveURL)) }
            Button("Verify Integrity") { send(.verifyBackup(entry.id)) }.disabled(disabled)
            Button("Preview Restoration…") { send(.reviewBackupRestore(entry.id)) }.disabled(disabled)
            Button("Review Archive Removal…") { send(.reviewBackupRemoval(entry.id)) }.disabled(disabled)
            if canReviewLooseSource(entry) {
                Button("Review Loose Copy Removal…") { send(.reviewLooseBackupSourceRemoval(entry.id)) }.disabled(disabled)
            }
        }
    }

    private func canReviewLooseSource(_ entry: ApplicationBackupEntry) -> Bool {
        let source = entry.manifest.source
        return entry.isVerified && source.location == .additional && source.isHistoricalBackup && !source.hasManagedClaims &&
            model.backupCatalog?.history.contains(where: { $0.entryID == entry.id && $0.kind == .sourceRemoval && $0.outcome == .committed }) != true
    }

    private func pendingView(_ pending: ApplicationBackupPending) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(backupOperationTitle(pending.plan.kind) + " · Interrupted", systemImage: "exclamationmark.triangle")
                .font(.callout.weight(.medium)).foregroundStyle(.orange)
            BackupPlanPaths(plan: pending.plan)
            if let issue = pending.issue { Text(issue).font(.callout).fixedSize(horizontal: false, vertical: true) }
            if pending.phase == .needsReview {
                Button("Close Without Further Changes…") { send(.closeUnresolvedBackup(pending.id)) }.disabled(model.isBusy)
            }
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Color.rail, in: .rect(cornerRadius: 7))
    }
}

@MainActor
struct BackupAvailabilityView: View {
    let model: AppCleanerViewModel
    let application: InstalledApplication
    let send: (AppCleanerAction) -> Void

    var body: some View {
        let matching = model.matchingBackups(for: application)
        HStack(spacing: 8) {
            Image(systemName: "archivebox").foregroundStyle(.secondary)
            if let verified = matching.first(where: \.isVerified) {
                Text("Matching archive · Last verified \(verified.lastVerification.checkedAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption).foregroundStyle(.secondary)
                Button("View Backups") { model.mode = .backups }
            } else if !matching.isEmpty {
                Text("Matching archive needs verification").font(.caption).foregroundStyle(.secondary)
                Button("View Backups") { model.mode = .backups }
            } else {
                Text("No verified archive recorded for this version").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 5)
            Button("Create Backup…") { send(.reviewBackupCreate(application)) }.disabled(model.isBusy || model.hasPendingApplicationOperation)
        }
    }
}

@MainActor
struct ApplicationBackupReviewView: View {
    let model: AppCleanerViewModel
    let review: AppCleanerBackupReview
    let send: (AppCleanerAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch review.action {
            case .create(let value):
                Text("Create verified application archive?").font(.title2.weight(.semibold))
                sourceSummary(value.source)
                path("Archive location", value.destination)
                Text(value.warning).fixedSize(horizontal: false, vertical: true)
                Text("The original application remains in place. Only the bundle is archived. Related preferences, databases and user documents are excluded.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                footer("Create Verified Backup", enabled: true)
            case .restore(let value):
                Text("Preview application restoration").font(.title2.weight(.semibold))
                sourceSummary(value.entry.manifest.source)
                path("Archive", value.entry.archiveURL)
                path("Original installation destination", value.destination)
                Text(value.warning).fixedSize(horizontal: false, vertical: true)
                if let reason = value.protectionReason {
                    Label(reason, systemImage: "lock.fill").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                footer("Restore Application", enabled: value.canRestore)
            case .remove(let value):
                Text("Move reviewed archive to Trash?").font(.title2.weight(.semibold))
                sourceSummary(value.entry.manifest.source)
                path("Archive and manifest", value.entry.directoryURL)
                path("Trash destination", value.trashURL)
                Text(value.warning).fixedSize(horizontal: false, vertical: true)
                footer("Move Archive to Trash", enabled: true)
            case .removeLooseSource(let value):
                Text("Move the reviewed loose backup copy to Trash?").font(.title2.weight(.semibold))
                sourceSummary(value.entry.manifest.source)
                path("Verified archive to keep", value.entry.archiveURL)
                path("Loose application to move", value.sourceURL)
                path("Trash destination", value.trashURL)
                Text(value.warning).fixedSize(horizontal: false, vertical: true)
                footer("Move Loose Copy to Trash", enabled: true)
            }
        }.padding(24).frame(width: 520).background(Color(nsColor: .windowBackgroundColor))
    }

    private func sourceSummary(_ source: ApplicationBackupSource) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(source.name) \(source.version)").font(.headline)
            Text(sourceName(source.source) + (source.build.isEmpty ? "" : " · Build \(source.build)"))
                .font(.callout).foregroundStyle(.secondary)
            Text(source.originalURL.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private func path(_ title: String, _ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout.weight(.medium))
            Text(url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func footer(_ title: String, enabled: Bool) -> some View {
        HStack {
            Spacer()
            Button("Cancel") { send(.cancelBackupReview) }.keyboardShortcut(.cancelAction)
            Button(title) { send(.confirmBackupReview(review.id)) }.keyboardShortcut(.defaultAction).disabled(!enabled || model.isBusy)
        }
    }
}

@MainActor
struct BackupActivityRows: View {
    let model: AppCleanerViewModel
    let send: (AppCleanerAction) -> Void

    var body: some View {
        if let catalog = model.backupCatalog, !catalog.history.isEmpty || catalog.pending != nil {
            Text("Application archives").font(.headline)
            if let pending = catalog.pending {
                VStack(alignment: .leading, spacing: 5) {
                    Label(backupOperationTitle(pending.plan.kind), systemImage: "exclamationmark.triangle")
                    BackupPlanPaths(plan: pending.plan)
                    if let issue = pending.issue { Text(issue).font(.callout) }
                    Button("Review in Backups") { model.mode = .backups }
                }
                Divider()
            }
            ForEach(catalog.history.sorted { $0.finishedAt > $1.finishedAt }) { activity in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(activity.source.name + " · " + backupOperationTitle(activity.kind)).font(.callout.weight(.medium))
                        Spacer()
                        Text(backupOutcomeTitle(activity.outcome)).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(activity.finishedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    BackupPlanPaths(plan: activity.operation.plan)
                    if let reason = activity.reason { Text(reason).font(.callout).foregroundStyle(.secondary) }
                    if let receipt = activity.receipt {
                        let url: URL = switch receipt {
                        case .created(let entry): entry.archiveURL
                        case .restored(let result): result.destinationURL
                        case .removed(let result): result.trashURL
                        case .sourceRemoved(let result): result.trashURL
                        }
                        Button("Show Result in Finder") { send(.reveal(url)) }.font(.caption)
                    }
                }
                Divider()
            }
        }
    }
}

private struct BackupPlanPaths: View {
    let plan: ApplicationBackupPlan

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(plan.source.originalURL.path)
            switch plan {
            case .create(let value):
                Text("Archive: \(value.destinationURL.path)")
                Text("Staging: \(value.workspaceURL.path)")
            case .restore(let value):
                Text("Archive: \(value.entry.archiveURL.path)")
                Text("Restore to: \(value.destinationURL.path)")
                Text("Staging: \(value.workspaceURL.path)")
            case .removal(let value):
                Text("Archive: \(value.entry.directoryURL.path)")
                Text("Trash: \(value.trashURL.path)")
            case .sourceRemoval(let value):
                Text("Verified archive: \(value.entry.archiveURL.path)")
                Text("Loose application Trash: \(value.trashURL.path)")
            }
        }.font(.caption).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}

private func archiveSize(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

private func verificationTitle(_ status: ApplicationBackupVerificationStatus) -> String {
    switch status {
    case .verified: "Verified on last check"
    case .unavailable: "Unavailable"
    case .changed: "Changed · Needs review"
    }
}

private func backupOperationTitle(_ kind: ApplicationBackupOperationKind) -> String {
    switch kind {
    case .create: "Create archive"
    case .restore: "Restore archive"
    case .removal: "Remove archive"
    case .sourceRemoval: "Move archived loose copy to Trash"
    }
}

private func backupOutcomeTitle(_ outcome: ApplicationBackupOutcome) -> String {
    switch outcome {
    case .committed: "Completed"
    case .failed: "Failed"
    case .acknowledgedUnresolved: "Closed unresolved"
    }
}
