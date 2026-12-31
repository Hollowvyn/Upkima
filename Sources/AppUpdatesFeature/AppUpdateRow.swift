import AppUpdates
import SharedUI
import SwiftUI

struct AppUpdateRow: View {
    let app: InstalledApp
    let model: AppUpdatesViewModel
    let showSettings: () -> Void
    let reviewBackup: (InstalledApp) -> Void
    let applicationOperationsAvailable: Bool
    let backupReviewAvailable: Bool

    @State private var reviewing = false
    @Environment(\.colorScheme) private var colorScheme

    private var result: UpdateOutcome? { model.results[app.id] }

    private var issue: String? {
        switch result {
        case .skipped(let reason), .failed(let reason): return reason
        default: return nil
        }
    }

    private var selection: Binding<Bool> {
        Binding(get: { model.isSelected(app) }, set: { model.send(.select(app, $0)) })
    }

    var body: some View {
        HStack(spacing: 11) {
            Group {
                if model.canUpdate(app), issue == nil {
                    Toggle("Select \(app.name)", isOn: selection).toggleStyle(.checkbox)
                        .labelsHidden().disabled(model.isBusy)
                } else {
                    Color.clear.frame(height: 1)
                }
            }.frame(width: 18)
            AppIcon(app: app, resolve: model.icon)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(versions).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(2).textSelection(.enabled)
                if app.isMajor && canReviewBackup {
                    Button("Create Backup Before Update…") { reviewBackup(app) }
                        .buttonStyle(.link).font(.caption).disabled(model.isBusy || !backupReviewAvailable)
                }
                if let issue {
                    Text(issue).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }.help(app.id)
            Spacer(minLength: 4)
            action.fixedSize()
        }
        .padding(.vertical, 9).frame(minHeight: 58)
        .contextMenu {
            Button("Show Details") { reviewing = true }
            if canReviewBackup {
                Button("Create Verified Backup…") { reviewBackup(app) }.disabled(model.isBusy || !backupReviewAvailable)
            }
        }
        .popover(isPresented: $reviewing) {
            AppUpdateDetails(app: app, issue: issue) { model.send(.open(app)) }
        }
    }

    private var canReviewBackup: Bool {
        app.copyIdentity != nil && app.route != .selfUpdate && !app.bundleID.isEmpty && !app.id.hasPrefix("/System/")
    }

    private var versions: String {
        let current = app.version.isEmpty ? "Unknown version" : app.version
        guard let target = app.available else { return current }
        return "\(current)  →  \(target)"
    }

    @ViewBuilder private var action: some View {
        if let issue, model.canUpdate(app) {
            Button(retryTitle) { model.send(.install([app])) }
                .disabled(model.isBusy || !applicationOperationsAvailable).help(issue)
        } else if issue != nil {
            Button("Review…") { reviewing = true }
        } else {
            switch app.route {
            case .homebrew:
                if !model.canUpdate(app) {
                    status("Check again", caution: true)
                } else if app.isMajor {
                    status(model.isRunning(app) ? "Running · Major upgrade" : "Major upgrade", caution: true)
                } else {
                    status(model.isRunning(app) ? "Running" : "Ready")
                }
            case .review:
                Button { reviewing = true } label: {
                    Label("Review…", systemImage: "exclamationmark.triangle")
                }.help(app.note)
            case .appStore:
                Button("Open App Store") { model.send(.open(app)) }
            case .nativeAccess:
                Button("Open Native Access") { model.send(.open(app)) }
            case .openApp:
                Button("Open App") { model.send(.open(app)) }.help(app.note)
            case .selfUpdate:
                Button("Open Settings", action: showSettings)
            case .current:
                status(result == .updated ? "Updated" : "Up to date")
            case .unknown:
                Button("Unknown") { reviewing = true }.buttonStyle(.link)
                    .help(app.note.isEmpty ? "No verified update source" : app.note)
            }
        }
    }

    private var retryTitle: String {
        if case .skipped = result, model.isRunning(app) { return "Quit & Update" }
        return "Retry"
    }

    private func status(_ title: String, caution: Bool = false) -> some View {
        let gold = colorScheme == .dark ? Color(red: 0.95, green: 0.78, blue: 0.51)
                                      : Color(red: 0.54, green: 0.31, blue: 0.02)
        return Text(title).font(.callout).foregroundStyle(caution ? gold : Color.pine)
            .help(app.note.isEmpty ? title : app.note)
    }
}

struct AppIcon: View {
    let app: InstalledApp
    let resolve: @MainActor (String) -> NSImage?
    @State private var icon: NSImage?

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Text(String(app.name.prefix(1))).fontWeight(.semibold).foregroundStyle(Color.pine)
                    .frame(width: 28, height: 28).background(Color.pine.opacity(0.11), in: .rect(cornerRadius: 7))
            }
        }.frame(width: 32, height: 32).accessibilityHidden(true)
            .onAppear {
                if icon == nil { icon = resolve(app.id) }
            }
    }
}

private struct AppUpdateDetails: View {
    let app: InstalledApp
    let issue: String?
    let open: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(app.name).font(.headline)
            if let issue { Text(issue) }
            if !app.note.isEmpty { Text(app.note) }
            else if app.route == .unknown { Text("No verified update source was found for this copy.") }
            Text(app.id).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            if !app.build.isEmpty {
                Text("Build \(app.build)").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if app.route == .review {
                    Button("Open App") { dismiss(); open() }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.fixedSize(horizontal: false, vertical: true).frame(width: 315).padding(18)
    }
}
