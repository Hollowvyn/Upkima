import SharedUI
import AppUpdatesFeature
import AppCleanerFeature
import SwiftUI
import ServiceManagement

struct SettingsView: View {
    let model: AppSession

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Settings").font(.system(size: 23, weight: .semibold))
                Spacer()
                Button("Done", action: model.closeSettings)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Button("Restore Configuration…", action: model.chooseConfiguration)
                    if let undo = model.restoreUndo, undo.after == model.config {
                        Button("Undo Configuration Restore") {
                            do { try model.undoConfiguration() } catch { model.fail(error) }
                        }
                    }
                    GeneralSettings(model: model)
                    Divider()
                    FolderAlertSettings(model: model)
                    Divider()
                    ProtectedDirectorySettings(model: model)
                    Divider()
                    AppUpdateSettings(model: model.appUpdates)
                    Divider()
                    AppCleanerSettings(model: model.appCleaner, save: model.saveCleanerPreferences, chooseTrash: model.chooseSmartDeleteTrash)
                    Divider()
                    UpdateSettings(model: model)
                    Divider()
                    LocalDataSettings(model: model)
                    Text("\(AppBuild.name) \(Updates.version)   ·   GPLv3+")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 6).padding(.bottom, 20)
            }
        }.padding(.horizontal, 28).padding(.top, 42)
        .sheet(item: Binding(get: { model.restoreReview }, set: { model.restoreReview = $0 })) { draft in
            ConfigurationRestoreView(model: model, draft: draft)
        }
    }
}

struct LoginItemPresentation {
    let status: SMAppService.Status

    var requested: Bool { status == .enabled || status == .requiresApproval }

    var approvalMessage: String? {
        guard status == .requiresApproval else { return nil }
        return "Upkima won’t start at login until you allow it in System Settings."
    }
}

private struct GeneralSettings: View {
    let model: AppSession

    private var launchAtLogin: Binding<Bool> {
        Binding(get: { LoginItemPresentation(status: model.login).requested },
                set: { model.setLogin($0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("General").font(.headline)
            HStack {
                Label("Search commands", systemImage: "magnifyingglass")
                Spacer()
                if model.hotkeyWorks { KeyHint(AppBuild.shortcut) }
                else { Text("Global shortcut unavailable. Use ⌘K in the window.").foregroundStyle(.secondary) }
            }
            Toggle("Launch at login", isOn: launchAtLogin)
                .toggleStyle(.switch).controlSize(.small).disabled(model.testing)
            if let explanation = LoginItemPresentation(status: model.login).approvalMessage {
                Text(explanation).font(.callout).foregroundStyle(.secondary)
                Button("Review login permission…", action: model.requestLoginSettings)
            }
            Button("Review file access…", action: model.requestFileSettings)
        }
    }
}

private struct FolderAlertSettings: View {
    let model: AppSession
    var body: some View {
        let alerts = model.folderAlerts
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Folder rule alerts", isOn: Binding(get: { alerts.enabled }, set: { enabled in
                Task {
                    await alerts.setEnabled(enabled)
                    alerts.monitor(model)
                }
            })).toggleStyle(.switch).controlSize(.small).disabled(alerts.requesting)
            Text("Get a summary when rules finish, an action fails or a watch needs attention. Alerts omit names, paths and document details.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if alerts.denied {
                Text("Alerts unavailable. Check Notifications in System Settings. You can still review Activity.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let latest = alerts.latest {
                HStack {
                    Text(latest.body).font(.callout)
                    Spacer()
                    Button(latest.watch == nil ? "Open Activity" : "Review Watch") { model.openAlert(latest.identifier) }
                }
            }
        }
    }
}

private struct ProtectedDirectorySettings: View {
    let model: AppSession

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Protected folders").font(.headline)
                Spacer()
                Button("Protect Folder…", action: model.chooseProtectedDirectory).disabled(!model.canChangeProtectedDirectories)
            }
            Text("Upkima keeps files in these locations in place, even when they match a rule.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.config.effectiveProtectedDirectoryPaths.isEmpty {
                Text("No additional protected folders.").foregroundStyle(.secondary)
            }
            ForEach(model.config.applicationBackupProtectedRoots, id: \.self) { path in
                HStack {
                    Label(path, systemImage: "archivebox").font(.callout).lineLimit(2).truncationMode(.middle).help(path)
                    Spacer()
                    Text("Archive location").font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(model.config.protectedDirectoryPaths, id: \.self) { path in
                HStack(spacing: 12) {
                    Label(path, systemImage: "folder.badge.gearshape")
                        .font(.callout).lineLimit(2).truncationMode(.middle).help(path)
                    Spacer()
                    Button("Remove", role: .destructive) { model.removeProtectedDirectory(path) }
                        .accessibilityLabel("Remove protection for \(path)")
                        .disabled(!model.canChangeProtectedDirectories)
                }
            }
        }
    }
}

private struct UpdateSettings: View {
    let model: AppSession

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Upkima updates").font(.headline)
            if AppBuild.isDebug && !model.testing {
                Text("Rebuild UpkimaDebug from your checkout. App Updates uses sample apps and simulates Homebrew upgrades.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                releaseControls
            }
        }
    }

    @ViewBuilder private var releaseControls: some View {
        let updates = model.updates
        HStack {
            Toggle("Check for Upkima updates at launch", isOn:
                    Binding(get: { model.config.checkUpdates }, set: { model.setUpdates($0) }))
                .toggleStyle(.switch).controlSize(.small).disabled(model.testing)
            Spacer()
            if updates.isChecking { ProgressView().controlSize(.small) }
            Button("Check Now", action: updates.check).disabled(updates.isChecking || model.testing)
        }
        Text("Checks GitHub for new releases without sending folder data. You choose when to install.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if !updates.status.isEmpty {
            HStack {
                Text(updates.status)
                if updates.newer {
                    Link("View release", destination: Updates.releasePage)
                }
            }
            if case .homebrew = updates.offer {
                HStack(spacing: 12) {
                    Button("Update & Restart", action: model.updateAndRestart).buttonStyle(ActionStyle())
                        .disabled(model.appUpdates.isInstalling)
                    Text(model.appUpdates.isInstalling
                         ? "Wait for app updates to finish before restarting Upkima."
                         : "Upkima will quit while Homebrew installs the update, then reopen.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct LocalDataSettings: View {
    let model: AppSession

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Local data").font(.headline)
            Text("Settings and the latest 500 actions are encrypted on this Mac. The key stays in your login Keychain. Configuration exports are plain JSON.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Export Configuration…") { model.export(diagnostics: false) }
                Button("Import Rules…", action: model.importRules).disabled(model.folder == nil)
                Button("Export Diagnostics…") { model.export(diagnostics: true) }
            }
            HStack {
                Button("Show Data in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.directory]) }
                Button("Clear Activity…", role: .destructive, action: model.clearHistory).disabled(model.history.isEmpty)
            }
        }
    }
}
