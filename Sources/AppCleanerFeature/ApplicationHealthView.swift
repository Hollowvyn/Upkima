import AppKit
import InstalledApps
import SharedUI
import SwiftUI

package struct AppCleanerHealthReview: Identifiable, Sendable {
    package let id = UUID()
    package let value: ApplicationHealthRecoveryReview
}

@MainActor
struct ApplicationHealthView: View {
    let model: AppCleanerViewModel
    let icon: (URL) -> NSImage?
    let send: (AppCleanerAction) -> Void
    @FocusState private var searching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let pending = model.healthCatalog?.pending {
                pendingView(pending)
            }
            if let target = model.healthTarget {
                HStack(alignment: .top, spacing: 10) {
                    appIcon(target)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(target.name).font(.headline)
                        Text(target.id).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(target.id)
                        Text(sourceName(target.source) + " · " + target.version + (target.running ? " · Running" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Change Application…") { send(.changeHealthApplication) }.disabled(model.isBusy)
                }
                scopeControls
                if let scan = model.healthScan {
                    let candidates = visibleRecoveryCandidates(scan)
                    HStack {
                        Text("Checked " + scan.discoveredAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if candidates.count == 1, let candidate = candidates.first {
                            Button("Preview Recovery…") { send(.reviewHealthRecovery(candidate)) }
                                .buttonStyle(ActionStyle()).disabled(model.isBusy || model.hasPendingApplicationOperation)
                        }
                    }
                    if !scan.complete {
                        Banner(notice: Notice(text: "Some evidence is unavailable. Review the recorded findings and access before recovery.", error: true))
                    }
                    if !scan.unreadableLocations.isEmpty {
                        DisclosureGroup("Unavailable locations") {
                            ForEach(scan.unreadableLocations, id: \.path) { url in
                                Text(url.path).font(.caption).textSelection(.enabled)
                            }
                        }.font(.caption)
                    }
                    findings(scan)
                } else {
                    EmptyPane(symbol: "stethoscope", title: model.isBusy ? "Checking this application…" : "Ready to inspect",
                              message: "App Health checks the selected copy and explicitly approved locations.") {
                        Button("Scan Again") { send(.refreshHealth) }.disabled(model.isBusy)
                    }
                }
            } else {
                applicationPicker
            }
        }
    }

    private var applicationPicker: some View {
        let query = model.healthSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let apps = model.apps.filter { app in
            query.isEmpty || app.name.localizedCaseInsensitiveContains(query) || app.id.localizedCaseInsensitiveContains(query) ||
                app.bundleID.localizedCaseInsensitiveContains(query)
        }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Choose an application to inspect").font(.headline)
            HStack {
                Button { searching = true } label: {
                    Label("Search applications", systemImage: "magnifyingglass").labelStyle(.iconOnly)
                }.buttonStyle(.plain).keyboardShortcut("f")
                TextField("Search applications", text: Binding(get: { model.healthSearch }, set: { model.healthSearch = $0 }))
                    .textFieldStyle(.plain).focused($searching)
                if !model.healthSearch.isEmpty {
                    Button { model.healthSearch = "" } label: {
                        Label("Clear search", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                    }.buttonStyle(.plain)
                }
            }.padding(7).background(Color.rail, in: .rect(cornerRadius: 7))
            if apps.isEmpty {
                EmptyPane(symbol: "stethoscope", title: query.isEmpty ? "No applications found" : "No matching applications",
                          message: "Use the shared application inventory to begin a targeted health check.") {
                    if query.isEmpty { Button("Scan Applications") { send(.refreshHealth) }.disabled(model.isBusy) }
                    else { Button("Clear Search") { model.healthSearch = "" } }
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(apps) { app in
                            Button { send(.inspectHealth(app)) } label: {
                                HStack(spacing: 10) {
                                    appIcon(app)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(app.name).fontWeight(.medium)
                                        Text(app.id).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(app.id)
                                    }
                                    Spacer()
                                    if app.running { Text("Running").font(.caption).foregroundStyle(Color.pine) }
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                }.padding(.vertical, 8).contentShape(.rect)
                            }.buttonStyle(.plain).disabled(model.isBusy)
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private func appIcon(_ app: InstalledApplication) -> some View {
        Group {
            if let image = icon(app.url) { Image(nsImage: image).resizable().scaledToFit() }
            else { Image(systemName: "app").font(.title2).foregroundStyle(.secondary) }
        }.frame(width: 34, height: 34)
    }

    private var scopeControls: some View {
        let scope = model.healthScope ?? ApplicationHealthScope()
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("Diagnostic access").font(.callout.weight(.medium))
                Spacer()
                Button(scope.library == nil ? "Choose Library…" : "Change Library…") { send(.chooseHealthLibrary) }.disabled(model.isBusy)
                Button("Approve Trash…") { send(.chooseHealthTrash) }.disabled(model.isBusy)
                Button("Inspect Items…") { send(.chooseHealthItems) }.disabled(model.isBusy || scope.trashRoots.isEmpty)
            }
            if let library = scope.library {
                HStack {
                    Label(library.url.path, systemImage: "folder").font(.caption).lineLimit(1).truncationMode(.middle).help(library.url.path)
                    Spacer()
                    Button("Revoke Library") { send(.revokeHealthLibrary) }.font(.caption).disabled(model.isBusy)
                }
            }
            ForEach(scope.trashRoots) { root in
                HStack {
                    Label(root.url.path, systemImage: "trash").font(.caption).lineLimit(1).truncationMode(.middle).help(root.url.path)
                    Spacer()
                    Button("Revoke Trash") { send(.revokeHealthTrash(root.url)) }.font(.caption).disabled(model.isBusy)
                }
            }
            if !model.selectedHealthTrashItems.isEmpty {
                HStack {
                    Text("\(model.selectedHealthTrashItems.count) explicitly selected Trash items").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear Items") { send(.clearHealthItems) }.font(.caption).disabled(model.isBusy)
                }
            }
            Text(scope.library == nil || scope.trashRoots.isEmpty
                 ? "Library and Trash require separate session approval. App Health only checks relevant paths."
                 : "Access is scoped to this session and selected applications.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(8).background(Color.rail, in: .rect(cornerRadius: 7))
    }

    private func findings(_ scan: ApplicationHealthScan) -> some View {
        let visible = scan.findings.filter { !model.ignoredHealthFindings.contains($0.id) }
        let findings = [ApplicationHealthSeverity.urgent, .attention, .information].flatMap { severity in
            visible.filter { $0.severity == severity }
        }
        return Group {
            if findings.isEmpty {
                EmptyPane(symbol: "checkmark.shield", title: "No findings in this scan",
                          message: "Scan again after changing the application or approved locations.") {}
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(findings) { finding in
                            findingRow(finding, scan: scan)
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private func visibleRecoveryCandidates(_ scan: ApplicationHealthScan) -> [ApplicationHealthRecoveryCandidate] {
        let ids = Set(scan.findings.filter { !model.ignoredHealthFindings.contains($0.id) }.flatMap(\.recoveryCandidateIDs))
        return scan.recoveryCandidates.filter { ids.contains($0.id) }
    }

    private func findingRow(_ finding: ApplicationHealthFinding, scan: ApplicationHealthScan) -> some View {
        let accent: Color = finding.severity == .urgent ? .red : finding.severity == .attention ? .orange : .secondary
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: finding.severity == .information ? "info.circle" : "exclamationmark.triangle")
                    .foregroundStyle(accent)
                Text(finding.title).font(.callout.weight(.semibold))
                Spacer()
                Text(finding.severity.title).font(.caption).foregroundStyle(accent)
                Button("Ignore") { send(.ignoreHealthFinding(finding.id)) }.buttonStyle(.link).font(.caption)
            }
            Text(finding.explanation).font(.callout).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(finding.evidence.enumerated()), id: \.offset) { _, evidence in
                Text(evidence).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !finding.urls.isEmpty {
                DisclosureGroup("Affected paths (\(finding.urls.count))") {
                    ForEach(Array(finding.urls.enumerated()), id: \.offset) { _, url in
                        HStack {
                            Text(url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            Spacer()
                            Button("Show in Finder") { send(.reveal(url)) }.font(.caption)
                        }
                    }
                }.font(.caption)
            }
            if !finding.guidance.isEmpty {
                Text(finding.guidance).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if visibleRecoveryCandidates(scan).count > 1 {
                ForEach(finding.recoveryCandidateIDs, id: \.self) { id in
                    if let candidate = scan.recoveryCandidates.first(where: { $0.id == id }) {
                        Button("Preview " + candidate.kind.title + " Recovery…") { send(.reviewHealthRecovery(candidate)) }
                            .disabled(model.isBusy || model.hasPendingApplicationOperation)
                    }
                }
            }
        }.padding(.vertical, 3)
    }

    private func pendingView(_ pending: ApplicationHealthRecoveryPending) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Interrupted application data recovery", systemImage: "exclamationmark.triangle")
                .font(.callout.weight(.medium)).foregroundStyle(.orange)
            HealthRecoveryPaths(plan: pending.plan)
            if let issue = pending.issue { Text(issue).font(.callout).fixedSize(horizontal: false, vertical: true) }
            if pending.phase == .needsReview {
                Button("Close Without Further Changes…") { send(.closeUnresolvedHealth(pending.id)) }.disabled(model.isBusy)
            }
        }.padding(8).background(Color.rail, in: .rect(cornerRadius: 7))
    }
}

@MainActor
struct ApplicationHealthRecoveryView: View {
    let model: AppCleanerViewModel
    let review: AppCleanerHealthReview
    let send: (AppCleanerAction) -> Void
    @State private var confirmed = false

    var body: some View {
        let value = review.value
        let candidate = value.candidate
        VStack(alignment: .leading, spacing: 13) {
            Text("Preview application data recovery").font(.title2.weight(.semibold))
            Text(candidate.target.name + " · " + candidate.kind.title).font(.headline)
            Text(candidate.target.id).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            path("Reviewed item in Trash", candidate.sourceURL)
            path(value.requiresInferredDestinationConfirmation ? "Proposed original location" : "Recorded original location", candidate.destinationURL)
            Text(value.warning).font(.callout).fixedSize(horizontal: false, vertical: true)
            if let reason = value.protectionReason {
                Label(reason, systemImage: "lock.fill").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("I confirm this is the original application data location", isOn: $confirmed)
                .toggleStyle(.checkbox).disabled(!value.canRestore || model.isBusy)
                .accessibilityIdentifier("confirm-health-original-location")
            HStack {
                if value.canQuit {
                    Button("Quit & Review Again…") { send(.quitAndReviewHealth(review.id)) }
                        .disabled(model.isBusy).help("Save your work before requesting a normal quit.")
                }
                Spacer()
                Button("Cancel") { send(.cancelHealthReview) }.keyboardShortcut(.cancelAction)
                Button("Restore Data") { send(.confirmHealthRecovery(review.id, confirmed)) }
                    .keyboardShortcut(.defaultAction).disabled(!value.canRestore || !confirmed || model.isBusy)
            }
        }.padding(24).frame(width: 540).background(Color(nsColor: .windowBackgroundColor))
    }

    private func path(_ title: String, _ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout.weight(.medium))
            Text(url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

@MainActor
struct HealthActivityRows: View {
    let model: AppCleanerViewModel
    let send: (AppCleanerAction) -> Void

    var body: some View {
        if let catalog = model.healthCatalog, !catalog.history.isEmpty || catalog.pending != nil {
            Text("Application data recovery").font(.headline)
            if let pending = catalog.pending {
                VStack(alignment: .leading, spacing: 5) {
                    Label(pending.plan.target.name + " · Interrupted", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    HealthRecoveryPaths(plan: pending.plan)
                    if let issue = pending.issue { Text(issue).font(.callout) }
                    Button("Review in App Health") { model.mode = .health }
                }
                Divider()
            }
            ForEach(catalog.history.sorted { $0.finishedAt > $1.finishedAt }) { activity in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(activity.plan.target.name + " · " + activity.plan.kind.title).font(.callout.weight(.medium))
                        Spacer()
                        Text(outcome(activity.outcome)).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(activity.finishedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    HealthRecoveryPaths(plan: activity.plan)
                    if let reason = activity.reason { Text(reason).font(.callout).foregroundStyle(.secondary) }
                    if let receipt = activity.receipt {
                        Button("Show Recovered Data in Finder") { send(.reveal(receipt.destinationURL)) }.font(.caption)
                    }
                }
                Divider()
            }
        }
    }

    private func outcome(_ value: ApplicationHealthRecoveryOutcome) -> String {
        switch value {
        case .restored: "Restored"
        case .failed: "Failed"
        case .acknowledgedUnresolved: "Closed unresolved"
        }
    }
}

private struct HealthRecoveryPaths: View {
    let plan: ApplicationHealthRecoveryPlan

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Trash: " + plan.sourceURL.path)
            Text("Original location: " + plan.destinationURL.path)
            Text("Application: " + plan.target.url.path)
            Text(plan.requiresInferredDestinationConfirmation ? "Original location confirmed from reviewed active-use evidence." : "Original location established by prior Activity.")
        }.font(.caption).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}
