import AppKit
import InstalledApps
import SharedUI
import SwiftUI

@MainActor
struct DuplicatesView: View {
    let model: AppCleanerViewModel
    let icon: (URL) -> NSImage?
    let send: (AppCleanerAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            discoveryLocations
            if let warning = model.duplicateWarning {
                Banner(notice: Notice(text: warning, error: true))
            }
            if model.visibleDuplicateGroups.isEmpty {
                EmptyPane(symbol: "square.on.square", title: model.duplicateSearch.isEmpty ? "No duplicate groups found" : "No matching groups",
                          message: "Compare copies in application folders and additional folders you approve.") {
                    if model.duplicateSearch.isEmpty { Button("Scan Again") { send(.refreshDuplicates) }.disabled(model.isBusy) }
                    else { Button("Clear Search") { model.duplicateSearch = "" } }
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(model.visibleDuplicateGroups) { group in groupView(group) }
                    }
                }
            }
        }.sheet(item: Binding(get: { model.duplicateRetention }, set: { if $0 == nil { send(.cancelDuplicateRetention) } })) { selection in
            RetentionView(selection: selection) { retainedID in
                send(.reviewDuplicate(groupID: selection.group.id, targetID: selection.target.application.id, retainedID: retainedID))
            } cancel: { send(.cancelDuplicateRetention) }
        }.onDisappear { send(.cancelDuplicateSize) }
    }

    private var discoveryLocations: some View {
        let approvals = model.preferences.additionalDiscoveryApprovals ?? []
        let hints = model.preferences.additionalDiscoveryRoots.filter { url in !approvals.contains { $0.url.path == url.path } }
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Discovery locations").font(.callout.weight(.medium))
                Spacer()
                Button("Add Folder…") { send(.chooseDiscoveryRoots) }.disabled(model.isBusy || model.hasPendingApplicationOperation)
            }
            if !approvals.isEmpty || !hints.isEmpty {
                DisclosureGroup("\(approvals.count + hints.count) additional \(approvals.count + hints.count == 1 ? "location" : "locations")") {
                    ForEach(approvals) { approval in
                        locationRow(approval.url, needsApproval: model.duplicateUnreadableRoots.contains { $0.path == approval.url.path })
                    }
                    ForEach(hints, id: \.path) { url in locationRow(url, needsApproval: true) }
                }.font(.callout)
            } else {
                Text("Application folders are included. Approve a specific additional folder to compare other copies.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func locationRow(_ url: URL, needsApproval: Bool) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(url.path).lineLimit(1).truncationMode(.middle).help(url.path)
                if needsApproval { Text("Needs approval or access").font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            if needsApproval {
                Button("Reapprove…") { send(.reapproveDiscoveryRoot(url)) }.disabled(model.isBusy || model.hasPendingApplicationOperation)
            }
            Button("Remove") { send(.removeDiscoveryRoot(url)) }.disabled(model.isBusy)
        }.padding(.vertical, 3)
    }

    private func groupView(_ group: DuplicateApplicationGroup) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(group.name).font(.headline)
                Spacer()
                Text(group.kind.title).font(.callout).foregroundStyle(.secondary)
            }
            if !group.recommendationReason.isEmpty {
                Text(group.recommendationReason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(group.copies, id: \.application.id) { copy in
                copyRow(copy, group: group)
                Divider()
            }
        }
    }

    private func copyRow(_ copy: DuplicateApplicationCopy, group: DuplicateApplicationGroup) -> some View {
        let app = copy.application
        let protection = model.protectionReason(for: app) ?? copy.protectionReason
        let canReview = group.complete && model.duplicateWarning == nil && !model.hasPendingApplicationOperation && copy.canReviewRemoval && protection == nil &&
            group.copies.contains { $0.application.id != app.id && $0.isViableRetainedCopy }
        return HStack(alignment: .top, spacing: 10) {
            if let image = icon(app.url) {
                Image(nsImage: image).resizable().scaledToFit().frame(width: 32, height: 32)
            } else {
                Image(systemName: "app").font(.title2).foregroundStyle(.secondary).frame(width: 32)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name).fontWeight(.medium)
                Text(app.id).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(app.id)
                Text("\(copy.role.title) · \(copy.edition.title) · \(sourceName(app.source))" + (app.running ? " · Running" : ""))
                    .font(.caption).foregroundStyle(.secondary)
                Text(copy.roleReason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !copy.evidence.isEmpty {
                    Text(copy.evidence.map(\.title).sorted().joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let reason = protection { Text(reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 5) {
                Text(app.version.isEmpty ? "Version unknown" : app.version).font(.callout).monospacedDigit()
                if !app.build.isEmpty { Text("Build \(app.build)").font(.caption).foregroundStyle(.secondary) }
                sizeView(app)
                if copy.role == .possibleBackup && model.canReviewBackup(app) {
                    Button("Archive Copy…") { send(.reviewBackupCreate(app)) }.disabled(model.isBusy || model.hasPendingApplicationOperation)
                }
                if canReview {
                    Button("Review Removal…") { send(.chooseDuplicateRetention(groupID: group.id, targetID: copy.application.id)) }
                        .disabled(model.isBusy)
                } else {
                    Label(protection == nil ? "Review only" : "Protected", systemImage: "lock.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }.padding(.vertical, 8).contentShape(.rect).contextMenu {
            Button("Show in Finder") { send(.reveal(app.url)) }
            if model.canReviewBackup(app) {
                Button("Create Verified Archive…") { send(.reviewBackupCreate(app)) }.disabled(model.isBusy || model.hasPendingApplicationOperation)
            }
            Button("Estimate Bundle Size") { send(.estimateDuplicateSize(app)) }.disabled(model.isBusy || !canEstimate(app))
            Button("Review Duplicate Removal…") { send(.chooseDuplicateRetention(groupID: group.id, targetID: copy.application.id)) }
                .disabled(!canReview || model.isBusy)
        }
    }

    private func canEstimate(_ app: InstalledApplication) -> Bool {
        switch model.duplicateSizes[app.id] {
        case .bytes, .loading: false
        case .unknown, nil: true
        }
    }

    @ViewBuilder private func sizeView(_ app: InstalledApplication) -> some View {
        switch model.duplicateSizes[app.id] {
        case .loading: ProgressView().controlSize(.small)
        case .bytes(let bytes): Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).font(.caption)
                .help("Estimated logical bundle size; actual recovered storage can differ.")
        case .unknown: Text("Size unknown").font(.caption).foregroundStyle(.secondary)
        case nil: Button("Estimate Size") { send(.estimateDuplicateSize(app)) }.font(.caption).disabled(model.isBusy)
        }
    }
}

@MainActor
private struct RetentionView: View {
    let selection: DuplicateRetentionSelection
    let review: (String) -> Void
    let cancel: () -> Void
    @State private var retainedID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Choose the installed copy to retain").font(.title2.weight(.semibold))
            Text("Removal target: \(selection.target.application.name) \(selection.target.application.version)").font(.callout.weight(.medium))
            Text(selection.target.application.id).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(selection.choices, id: \.application.id) { copy in
                        Button { retainedID = copy.application.id } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: retainedID == copy.application.id ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(retainedID == copy.application.id ? Color.pine : .secondary)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("\(copy.application.name) \(copy.application.version)").fontWeight(.medium)
                                    Text(copy.application.id).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                    Text(sourceName(copy.application.source) + (copy.application.running ? " · Running" : ""))
                                        .font(.caption).foregroundStyle(.secondary)
                                    if copy.application.id == selection.group.recommendedRetainedCopyID {
                                        Text(selection.group.recommendationReason).font(.caption).foregroundStyle(Color.pine)
                                    }
                                }
                                Spacer()
                            }.contentShape(.rect)
                        }.buttonStyle(.plain).accessibilityAddTraits(retainedID == copy.application.id ? .isSelected : [])
                        Divider()
                    }
                }
            }.frame(maxHeight: 280)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Continue to Review") { if let retainedID { review(retainedID) } }
                    .keyboardShortcut(.defaultAction).disabled(retainedID == nil)
            }
        }.padding(24).frame(width: 520).background(Color(nsColor: .windowBackgroundColor))
    }
}
