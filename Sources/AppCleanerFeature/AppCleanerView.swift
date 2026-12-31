import AppKit
import InstalledApps
import SharedUI
import SwiftUI
import UniformTypeIdentifiers

package enum AppCleanerAction {
    case refresh, select(InstalledApplication), review(InstalledApplication), chooseRelatedFiles, quitAndReview
    case drop([URL]), chooseApplications, reveal(URL), setProtection(InstalledApplication, Bool)
    case reviewLeftovers(SmartDeleteProposal), ignoreLeftovers(UUID), refreshLeftovers
    case refreshComponents, selectComponent(InstalledComponent), reviewComponent(InstalledComponent)
    case setComponentRoots([URL]), setComponentProtection(InstalledComponent, Bool)
    case refreshDuplicates, chooseDuplicateRetention(groupID: String, targetID: String), cancelDuplicateRetention
    case reviewDuplicate(groupID: String, targetID: String, retainedID: String)
    case chooseDiscoveryRoots, reapproveDiscoveryRoot(URL), removeDiscoveryRoot(URL)
    case estimateDuplicateSize(InstalledApplication), cancelDuplicateSize
    case refreshBackups, reviewBackupRestore(UUID), reviewBackupRemoval(UUID)
    case verifyBackup(UUID), confirmBackupReview(UUID), cancelBackupReview
    case recoverBackup, closeUnresolvedBackup(UUID)
    case inspectHealth(InstalledApplication), changeHealthApplication, refreshHealth
    case chooseHealthLibrary, revokeHealthLibrary, chooseHealthTrash, revokeHealthTrash(URL), chooseHealthItems, clearHealthItems
    case ignoreHealthFinding(String), reviewHealthRecovery(ApplicationHealthRecoveryCandidate), quitAndReviewHealth(UUID)
    case confirmHealthRecovery(UUID, Bool), cancelHealthReview, recoverHealth, closeUnresolvedHealth(UUID)
    case cancelReview, skipDropped(String), prepareRemoval, confirmRemoval(AppCleanerConfirmation), cancelConfirmation, stopOperation
    case restore(UUID, String), checkRecovery, archiveUnresolved(UUID), showSettings
}

@MainActor
package struct AppCleanerView: View {
    let model: AppCleanerViewModel
    let icon: (URL) -> NSImage?
    let send: (AppCleanerAction) -> Void
    @FocusState private var searching: Bool
    @State private var dropTargeted = false

    package init(model: AppCleanerViewModel, icon: @escaping (URL) -> NSImage?,
                 send: @escaping (AppCleanerAction) -> Void) {
        self.model = model
        self.icon = icon
        self.send = send
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            tabs
            Divider()
            if let warning = model.warning, model.mode != .components && model.mode != .duplicates && model.mode != .backups && model.mode != .health {
                Banner(notice: Notice(text: warning, error: true))
            }
            if let message = model.message {
                Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !model.dropWarnings.isEmpty {
                HStack(alignment: .top) {
                    Text(model.dropWarnings.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Dismiss") { model.dismissDropWarnings() }
                }
            }
            if let pending = model.pending {
                Banner(notice: Notice(text: "An application operation needs recovery. Review its recorded results in Activity.", error: true))
                HStack {
                    Button("Check Again") { send(.checkRecovery) }.disabled(model.isBusy)
                    if pending.status == .needsReview {
                        Button("Close Without Further Cleanup…") { send(.archiveUnresolved(pending.id)) }.disabled(model.isBusy)
                    }
                    Spacer()
                    Button("View Activity") { model.mode = .activity }
                }
            }
            if model.backupCatalog?.pending != nil {
                Banner(notice: Notice(text: "An archive operation needs recovery. Review its recorded paths and results in Archives.", error: true))
                HStack {
                    Button("Check Archive Recovery") { send(.recoverBackup) }.disabled(model.isBusy)
                    Spacer()
                    Button("View Archives") { model.mode = .backups }
                }
            }
            if model.healthCatalog?.pending != nil {
                Banner(notice: Notice(text: "An application data recovery needs review. Its exact recorded paths are available in App Health.", error: true))
                HStack {
                    Button("Check Recovery") { send(.recoverHealth) }.disabled(model.isBusy)
                    Spacer()
                    Button("View App Health") { model.mode = .health }
                }
            }
            switch model.mode {
            case .applications:
                if let review = model.review, model.smartDeleteReview == nil, review.intent != .duplicate {
                    CleanerReviewView(model: model, review: review, send: send)
                } else {
                    applicationList
                }
            case .dropZone: dropZone
            case .leftovers:
                if let review = model.review, model.smartDeleteReview != nil {
                    CleanerReviewView(model: model, review: review, send: send)
                } else {
                    SmartDeleteView(model: model, send: send)
                }
            case .components:
                if let review = model.componentReview { ComponentReviewView(model: model, review: review, send: send) }
                else { ComponentsView(model: model, icon: icon, send: send) }
            case .duplicates:
                if let review = model.review, review.intent == .duplicate {
                    CleanerReviewView(model: model, review: review, send: send)
                } else {
                    DuplicatesView(model: model, icon: icon, send: send)
                }
            case .backups: ApplicationBackupsView(model: model, send: send)
            case .health: ApplicationHealthView(model: model, icon: icon, send: send)
            case .activity: CleanerActivityView(model: model, send: send)
            }
            if model.isBusy {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(model.progress ?? "Checking application information…").font(.callout)
                    Spacer()
                    if model.work == .removing { Button("Stop After Current") { send(.stopOperation) } }
                    if model.isArchiveWorkCancellable || model.isHealthWorkCancellable { Button("Cancel") { send(.stopOperation) } }
                }
            }
        }.padding(.horizontal, 28).padding(.top, 42).padding(.bottom, 18)
            .sheet(item: Binding(get: { model.confirmation }, set: { if $0 == nil { send(.cancelConfirmation) } })) { confirmation in
                confirmationView(confirmation)
            }
            .sheet(item: Binding(get: { model.backupReview }, set: { if $0 == nil { send(.cancelBackupReview) } })) { review in
                ApplicationBackupReviewView(model: model, review: review, send: send)
            }
            .sheet(item: Binding(get: { model.healthReview }, set: { if $0 == nil { send(.cancelHealthReview) } })) { review in
                ApplicationHealthRecoveryView(model: model, review: review, send: send)
            }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("App Cleaner").font(.system(size: 23, weight: .semibold))
                Text(subtitle)
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Settings…") { send(.showSettings) }.disabled(model.isMutating)
            if model.mode == .leftovers {
                Button("Check Again") { send(.refreshLeftovers) }
                    .disabled(model.isBusy || !model.preferences.smartDeleteEnabled || model.preferences.approvedTrashRoots.isEmpty)
                    .help("Check pending removals (⌘R)")
            } else if model.mode == .components {
                Button("Scan Again") { send(.refreshComponents) }.disabled(model.isBusy).help("Scan authorized component locations (⌘R)")
            } else if model.mode == .duplicates {
                Button("Scan Again") { send(.refreshDuplicates) }.disabled(model.isBusy).help("Scan exact installed copies (⌘R)")
            } else if model.mode == .backups {
                Button("Refresh History") { send(.refreshBackups) }.disabled(model.isBusy).help("Reload local archive history (⌘R)")
            } else if model.mode == .health {
                Button(model.healthTarget == nil ? "Scan Applications" : "Scan Again") { send(.refreshHealth) }
                    .disabled(model.isBusy).help("Run local application diagnostics (⌘R)")
            } else {
                Button("Scan Again") { send(.refresh) }.disabled(model.isBusy).help("Scan installed applications (⌘R)")
            }
        }
    }

    private var subtitle: String {
        switch model.mode {
        case .components: model.hasScannedComponents ? "\(model.components.count) components found" : "Review widgets and plug-ins on this Mac"
        case .backups: "Existing application archives"
        case .health: "Targeted local diagnostics and recovery"
        case .duplicates: model.hasScannedDuplicates ? "\(model.duplicateGroups.count) groups found" : "Compare installed and historical application copies"
        default: model.hasScanned ? "\(model.apps.count) copies found · Local inventory" : "Review apps and related files on this Mac"
        }
    }

    private var tabs: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 19) {
                    ForEach(model.availableModes, id: \.self) { mode in
                        Button { activate(mode) } label: {
                            Text(title(for: mode)).fontWeight(.medium)
                                .foregroundStyle(model.mode == mode ? Color.pine : .secondary)
                                .frame(height: 32).contentShape(.rect)
                                .overlay(alignment: .bottom) {
                                    if model.mode == mode { Capsule().fill(Color.pine).frame(height: 2) }
                                }
                        }.buttonStyle(.plain).accessibilityAddTraits(model.mode == mode ? .isSelected : [])
                            .disabled(mode == .components && model.isBusy && !model.hasScannedComponents)
                    }
                }.fixedSize(horizontal: true, vertical: false)
                Menu {
                    ForEach(model.availableModes, id: \.self) { mode in
                        Button { activate(mode) } label: {
                            if model.mode == mode { Label(title(for: mode), systemImage: "checkmark") }
                            else { Text(title(for: mode)) }
                        }.disabled(mode == .components && model.isBusy && !model.hasScannedComponents)
                    }
                } label: {
                    Text(title(for: model.mode))
                }.accessibilityLabel("App Cleaner section")
            }
            let componentSearch = model.mode == .components && model.componentReview == nil
            let duplicateSearch = model.mode == .duplicates && model.review?.intent != .duplicate
            let appSearch = model.mode == .applications && (model.review == nil || model.smartDeleteReview != nil || model.review?.intent == .duplicate)
            if appSearch || componentSearch || duplicateSearch {
                HStack {
                    if componentSearch {
                        Picker("Component type", selection: Binding(get: { model.componentFilter }, set: { model.componentFilter = $0 })) {
                            ForEach(ComponentFilter.allCases, id: \.self) { filter in Text(filter.rawValue).tag(filter) }
                        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 240)
                    }
                    Spacer()
                    HStack(spacing: 6) {
                        Button { searching = true } label: {
                            Label(componentSearch ? "Search components" : (duplicateSearch ? "Search duplicate copies" : "Search applications"), systemImage: "magnifyingglass").labelStyle(.iconOnly)
                        }.buttonStyle(.plain).keyboardShortcut("f", modifiers: .command)
                        TextField(componentSearch ? "Search components" : (duplicateSearch ? "Search copies" : "Search apps"), text: Binding(
                            get: { if componentSearch { model.componentSearch } else if duplicateSearch { model.duplicateSearch } else { model.search } },
                            set: { if componentSearch { model.componentSearch = $0 } else if duplicateSearch { model.duplicateSearch = $0 } else { model.search = $0 } }))
                            .textFieldStyle(.plain).focused($searching)
                            .onExitCommand {
                                if componentSearch { model.componentSearch = "" } else if duplicateSearch { model.duplicateSearch = "" } else { model.search = "" }
                                searching = false
                            }
                    }.padding(6).frame(maxWidth: 220)
                        .background(Color.rail, in: .rect(cornerRadius: 7))
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func title(for mode: AppCleanerMode) -> String {
        mode == .leftovers && !model.smartDeleteProposals.isEmpty ? "Leftovers (\(model.smartDeleteProposals.count))" : mode.rawValue
    }

    private func activate(_ mode: AppCleanerMode) {
        model.mode = mode
        if mode == .components, model.componentReview == nil, !model.isBusy { send(.refreshComponents) }
        if mode == .duplicates, model.review?.intent != .duplicate, !model.isBusy { send(.refreshDuplicates) }
        if mode == .backups, !model.isBusy { send(.refreshBackups) }
        if mode == .health, model.healthScan == nil, !model.isBusy { send(.refreshHealth) }
    }

    @ViewBuilder private var applicationList: some View {
        let visibleApps = model.visibleApps
        if visibleApps.isEmpty {
            if !model.search.isEmpty {
                EmptyPane(symbol: "magnifyingglass", title: "No matching applications", message: "Try another name or path.") {
                    Button("Clear Search") { model.search = "" }
                }
            } else {
                EmptyPane(symbol: "app.dashed", title: model.isBusy ? "Scanning applications…" : "No applications to show",
                          message: "Upkima checks installed applications using local metadata.") {
                    Button("Choose Applications…") { send(.chooseApplications) }.disabled(model.isBusy)
                }
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let system = visibleApps.filter { $0.location == .system }
                    let installed = visibleApps.filter { $0.location == .applicationRoot }
                    let shared = installed.filter { $0.id.hasPrefix("/Applications/") }
                    let personal = installed.filter { !$0.id.hasPrefix("/Applications/") }
                    let other = visibleApps.filter { $0.location != .system && $0.location != .applicationRoot }
                    if !shared.isEmpty { appGroup("System-wide applications", apps: shared) }
                    if !personal.isEmpty { appGroup("Personal applications", apps: personal) }
                    if !other.isEmpty { appGroup("Other selected or running copies", apps: other) }
                    if !system.isEmpty { appGroup("macOS applications", apps: system) }
                }
            }
            HStack(spacing: 12) {
                if !model.droppedPaths.isEmpty { Text("\(model.droppedPaths.count) dropped copies to review").font(.callout).foregroundStyle(.secondary) }
                Spacer()
                Button("Review Selected…") {
                    if let app = model.selectedApp { send(.review(app)) }
                }.buttonStyle(ActionStyle()).keyboardShortcut(.return, modifiers: .command)
                    .disabled(model.isBusy || !visibleApps.contains { $0.id == model.selectedPath })
            }
        }
    }

    private func appGroup(_ title: String, apps: [InstalledApplication]) -> some View {
        Section {
            ForEach(apps) { app in
                VStack(alignment: .leading, spacing: 0) {
                    applicationRow(app)
                    Divider()
                }
            }
        } header: {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.vertical, 8)
        }
    }

    private func applicationRow(_ app: InstalledApplication) -> some View {
        let reason = model.protectionReason(for: app)
        let selected = model.selectedPath == app.id
        return Button { send(.select(app)) } label: {
            HStack(spacing: 11) {
                if let image = icon(app.url) {
                    Image(nsImage: image).resizable().scaledToFit().frame(width: 34, height: 34)
                } else {
                    Image(systemName: "app").font(.system(size: 28)).foregroundStyle(.secondary).frame(width: 34)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).fontWeight(.medium).lineLimit(1)
                    Text(app.id).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(app.id)
                    if let reason { Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(app.version.isEmpty ? "Unknown version" : app.version).font(.callout).monospacedDigit()
                    Text(sourceName(app.source) + (app.running ? " · Running" : "")).font(.caption).foregroundStyle(.secondary)
                }
                if reason != nil { Image(systemName: "lock.fill").foregroundStyle(.secondary).accessibilityLabel("Protected") }
            }.padding(.vertical, 9).padding(.horizontal, 8)
                .background(selected ? Color.pine.opacity(0.12) : .clear, in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityLabel("\(app.name), \(app.version), \(app.id)")
            .contextMenu {
                Button("Review Removal…") { send(.review(app)) }.disabled(model.isBusy)
                Button("Inspect Application Health…") { send(.inspectHealth(app)) }.disabled(model.isBusy)
                Button("Show in Finder") { send(.reveal(app.url)) }
                Button(model.isPersonallyProtected(app) ? "Remove Personal Protection" : "Protect Application") {
                    send(.setProtection(app, !model.isPersonallyProtected(app)))
                }.disabled(model.isBusy)
            }
    }

    private var dropZone: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "tray.and.arrow.down").font(.system(size: 56, weight: .light)).foregroundStyle(Color.pine)
            Text("Drop applications here").font(.title2.weight(.semibold))
            Text("Review each exact copy and its associated files before choosing what to remove.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Choose Applications…") { send(.chooseApplications) }.buttonStyle(ActionStyle()).disabled(model.isBusy)
            Spacer()
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(20)
            .background(dropTargeted ? Color.pine.opacity(0.12) : Color.rail.opacity(0.5), in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(dropTargeted ? Color.pine : Color.hairline, style: StrokeStyle(lineWidth: 2, dash: [7, 5])))
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted, perform: acceptDrop)
    }

    private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !model.isBusy, !providers.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                let url: URL? = await withCheckedContinuation { continuation in
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                        if let url = item as? URL { continuation.resume(returning: url) }
                        else if let data = item as? Data { continuation.resume(returning: URL(dataRepresentation: data, relativeTo: nil)) }
                        else { continuation.resume(returning: nil) }
                    }
                }
                if let url { urls.append(url) }
            }
            send(.drop(urls))
        }
        return true
    }

    private func confirmationView(_ value: AppCleanerConfirmation) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(value.managed ? "Confirm Homebrew uninstall" : "Move reviewed items to Trash?")
                .font(.title2.weight(.semibold))
            Text(value.message).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { send(.cancelConfirmation) }.keyboardShortcut(.cancelAction)
                Button(value.managed ? "Uninstall" : "Move to Trash", role: .destructive) {
                    send(.confirmRemoval(value))
                }.keyboardShortcut(.return, modifiers: .command)
            }
        }.padding(24).frame(width: 440)
    }
}

private struct CleanerReviewView: View {
    let model: AppCleanerViewModel
    let review: ApplicationDataReview
    let send: (AppCleanerAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Button { send(.cancelReview) } label: { Label("Back to review list", systemImage: "chevron.left").labelStyle(.iconOnly) }
                    .disabled(model.isBusy)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Review \(review.target.name)").font(.headline)
                    Text(review.target.id).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    Text("\(sourceName(review.target.source)) · \(review.target.version)" + (review.target.running ? " · Running" : ""))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if model.droppedPaths.contains(review.target.id) {
                    Button("Skip Dropped App") { send(.skipDropped(review.target.id)) }.disabled(model.isBusy)
                }
                if review.intent != .duplicate {
                    Button(review.authorizedLibrary == nil ? "Include Related Files…" : "Change Library…") {
                        send(.chooseRelatedFiles)
                    }.disabled(model.isBusy)
                }
            }
            if model.smartDeleteReview == nil && !model.matchingBackups(for: review.target).isEmpty {
                BackupAvailabilityView(model: model, application: review.target)
            }
            if let proof = review.duplicateProof {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Retain \(proof.retained.name) \(proof.retained.version)", systemImage: "checkmark.shield").font(.callout.weight(.medium))
                    Text(proof.retained.id).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    Text("Associated preferences, databases and support data are protected during duplicate removal.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.rail, in: .rect(cornerRadius: 6))
            }
            if review.target.running && !model.preferences.protectRunningApps && review.intent != .duplicate {
                Button("Quit & Review Again…") { send(.quitAndReview) }.disabled(model.isBusy)
            }
            if !review.relatedCopies.isEmpty {
                Text("\(review.relatedCopies.count) related copies may use the same data.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(review.relatedCopies.prefix(3)) { copy in
                    Text(copy.id).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(copy.id)
                }
                if review.relatedCopies.count > 3 {
                    Text("And \(review.relatedCopies.count - 3) other related copies").font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(review.warnings, id: \.self) { warning in
                Text(warning).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let proposal = model.smartDeleteReview {
                Label("The exact application is already in Trash. This review is for remaining files only.", systemImage: "trash")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Show Trashed Application in Finder") { send(.reveal(proposal.trash.url)) }
                if review.authorizedLibrary == nil {
                    Text("Authorize your Library to review related paths.").font(.callout).foregroundStyle(.secondary)
                } else if review.candidates.isEmpty {
                    Text("No related files were found in the authorized Library.").font(.callout).foregroundStyle(.secondary)
                }
            }
            if review.authorizedLibrary == nil && review.intent == .uninstall {
                Text("Review the app alone, or authorize its related Library paths to include associated files.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(ApplicationDataCategory.allCases, id: \.self) { category in
                        let items = review.candidates.filter { $0.category == category }
                        if !items.isEmpty {
                            CleanerCandidateCategory(category: category, items: items, model: model, send: send)
                        }
                    }
                }
            }
            Divider()
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(model.selectedCandidates.count) \(model.selectedCandidates.count == 1 ? "item" : "items") selected" + (model.managedRemoval ? " + managed app" : ""))
                        .font(.callout.weight(.medium))
                    if let estimate = model.estimatedDuplicateBundleSize, !model.selectedCandidates.isEmpty {
                        Text("\(ByteCountFormatter.string(fromByteCount: estimate, countStyle: .file)) estimated bundle size")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("\(ByteCountFormatter.string(fromByteCount: model.totalKnownBytes, countStyle: .file)) known" +
                             (model.unknownSizeCount > 0 ? " · \(model.unknownSizeCount) unknown sizes" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(model.managedRemoval ? "Review Managed Uninstall…" : "Move Selected to Trash…") {
                    send(.prepareRemoval)
                }.buttonStyle(ActionStyle()).keyboardShortcut(.return, modifiers: .command).disabled(!model.canSubmit)
            }
        }
    }
}

private struct CleanerCandidateCategory: View {
    let category: ApplicationDataCategory
    let items: [ApplicationDataCandidate]
    let model: AppCleanerViewModel
    let send: (AppCleanerAction) -> Void
    @State private var expanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(items) { item in
                    candidateRow(item)
                    Divider()
                }
            }.padding(.leading, 6)
        } label: {
            HStack {
                Text(category.rawValue).font(.callout.weight(.medium))
                Text("\(items.count)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if items.contains(where: \.canSelect) {
                    Button(items.filter(\.canSelect).allSatisfy { model.selectedIDs.contains($0.id) } ? "Deselect All" : "Select All") {
                        model.toggleCategory(category)
                    }.buttonStyle(.plain).foregroundStyle(Color.pine).disabled(model.isBusy)
                }
            }
        }
    }

    private func candidateRow(_ item: ApplicationDataCandidate) -> some View {
        HStack(alignment: .top, spacing: 9) {
            if item.canSelect {
                Toggle("Select \(item.url.lastPathComponent)", isOn: Binding(
                    get: { model.selectedIDs.contains(item.id) }, set: { model.setSelected(item, $0) }
                )).toggleStyle(.checkbox).labelsHidden().disabled(model.isBusy)
            } else {
                Image(systemName: item.availability == .managedRemoval ? "arrow.triangle.2.circlepath" : "lock.fill")
                    .foregroundStyle(.secondary).frame(width: 15)
                    .accessibilityLabel(item.availability == .managedRemoval ? "Managed removal" : "Protected")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.url.lastPathComponent).font(.callout.weight(.medium))
                Text(item.id).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(item.id)
                Text(item.evidence.map(\.rawValue).sorted().joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                if let reason = item.protectionReason {
                    Text(reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if let warning = item.warning {
                    Text(warning).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(item.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ??
                     (item.category == .applicationBundle ? model.estimatedDuplicateBundleSize.map {
                         ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) + " estimate"
                     } : nil) ?? "Unknown size")
                    .font(.caption).foregroundStyle(.secondary)
                if item.reversible { Text("Trash").font(.caption).foregroundStyle(Color.pine) }
            }
        }.padding(.vertical, 7).contentShape(.rect).contextMenu {
            Button("Show in Finder") { send(.reveal(item.url)) }
        }
    }
}

private struct CleanerActivityView: View {
    let model: AppCleanerViewModel
    let send: (AppCleanerAction) -> Void

    var body: some View {
        if let next = model.selectedApp, model.droppedPaths.contains(next.id), !model.isBusy {
            HStack { Spacer(); Button("Review Next Dropped App…") { send(.review(next)) } }
        }
        if model.history.isEmpty && model.pending == nil && model.backupCatalog?.history.isEmpty != false && model.backupCatalog?.pending == nil && model.healthCatalog?.history.isEmpty != false && model.healthCatalog?.pending == nil {
            EmptyPane(symbol: "clock", title: "No application activity", message: "Reviewed application operations and recovery results appear here.") {}
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 15) {
                    HealthActivityRows(model: model, send: send)
                    BackupActivityRows(model: model, send: send)
                    ForEach(([model.pending].compactMap { $0 } + model.history), id: \.id) { operation in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(operation.target.name).font(.headline)
                                Spacer()
                                Text(statusName(operation.status)).font(.callout).foregroundStyle(.secondary)
                            }
                            HStack {
                                if operation.kind == .componentRemoval { Text("Widget or plug-in removal ·") }
                                Text(operation.startedAt.formatted(date: .abbreviated, time: .shortened))
                            }.font(.caption).foregroundStyle(.secondary)
                            if let reason = operation.reason { Text(reason).font(.callout).foregroundStyle(.secondary) }
                            ForEach(operation.items, id: \.candidate.id) { item in
                                HStack(alignment: .top, spacing: 9) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.candidate.url.lastPathComponent).font(.callout)
                                        Text(item.candidate.id).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(item.candidate.id)
                                        if let reason = item.reason { Text(reason).font(.caption).foregroundStyle(.secondary) }
                                    }
                                    Spacer()
                                    Text(itemStatusName(item.status)).font(.caption)
                                    if item.canRestore {
                                        Button("Restore…") { send(.restore(operation.id, item.candidate.id)) }.disabled(model.isBusy || model.hasPendingApplicationOperation)
                                    }
                                }.padding(.vertical, 4).contentShape(.rect).contextMenu {
                                    Button("Show Original Location") { send(.reveal(item.candidate.url)) }
                                    if let receipt = item.receipt {
                                        Button("Show Trash Location") { send(.reveal(receipt.trashURL)) }
                                    }
                                }
                            }
                        }
                        Divider()
                    }
                }
            }
        }
    }
}

func sourceName(_ source: InstallationSource) -> String {
    switch source {
    case .homebrew: "Homebrew"
    case .appStore: "App Store"
    case .manual: "User-controlled installation"
    case .vendorUpdater: "Vendor updater"
    case .unknown: "Unknown source"
    case .conflicting: "Conflicting records"
    }
}

private func statusName(_ status: ApplicationCleanupStatus) -> String {
    switch status {
    case .inProgress: "In progress"
    case .completed: "Completed"
    case .partial: "Partially completed"
    case .failed: "Failed"
    case .needsReview: "Needs review"
    }
}

private func itemStatusName(_ status: ApplicationCleanupItemStatus) -> String {
    switch status {
    case .selected: "Selected"
    case .prepared: "Prepared"
    case .moved: "In Trash"
    case .removed: "Removed"
    case .failed: "Failed"
    case .skipped: "Skipped"
    case .needsReview: "Needs review"
    case .restored: "Restored"
    }
}
