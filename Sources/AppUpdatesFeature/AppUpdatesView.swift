import AppUpdates
import SharedUI
import SwiftUI

package struct AppUpdatesView: View {
    let model: AppUpdatesViewModel
    let showSettings: () -> Void
    let reviewBackup: (InstalledApp) -> Void
    let applicationOperationsAvailable: Bool
    let backupReviewAvailable: Bool

    package init(model: AppUpdatesViewModel, showSettings: @escaping () -> Void,
                 applicationOperationsAvailable: Bool, backupReviewAvailable: Bool, reviewBackup: @escaping (InstalledApp) -> Void) {
        self.model = model
        self.showSettings = showSettings
        self.applicationOperationsAvailable = applicationOperationsAvailable
        self.backupReviewAvailable = backupReviewAvailable
        self.reviewBackup = reviewBackup
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            UpdateHeader(model: model)
            UpdateTabs(model: model)
            Divider()
            if let warning = model.warning {
                Banner(notice: Notice(text: warning, error: true)).padding(.top, 10)
            }
            if !applicationOperationsAvailable && !model.isInstalling {
                Banner(notice: Notice(text: "Review the application operation in App Cleaner before updating or creating another archive.", error: false)).padding(.top, 10)
            }
            AppList(model: model, showSettings: showSettings, reviewBackup: reviewBackup,
                    applicationOperationsAvailable: applicationOperationsAvailable, backupReviewAvailable: backupReviewAvailable)
            UpdateFooter(model: model, applicationOperationsAvailable: applicationOperationsAvailable)
        }.padding(.horizontal, 28).padding(.top, 42).padding(.bottom, 18)
    }
}

private struct UpdateHeader: View {
    let model: AppUpdatesViewModel

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("App Updates").font(.system(size: 23, weight: .semibold))
                Group {
                    if let checked = model.lastChecked {
                        Text("Last checked \(checked.formatted(date: .abbreviated, time: .shortened))  ·  \(model.cadence.rawValue)")
                    } else {
                        Text("Not checked yet  ·  \(model.cadence.rawValue)")
                    }
                }.font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if model.isScanning { ProgressView().controlSize(.small) }
            Button(model.isScanning ? "Checking…" : "Check Now") { model.send(.checkNow) }
                .disabled(model.isBusy).help("Check for app updates (⌘R)")
        }.padding(.bottom, 12)
    }
}

private struct UpdateTabs: View {
    let model: AppUpdatesViewModel
    @FocusState private var searching: Bool

    var body: some View {
        HStack(spacing: 19) {
            tab("Updates (\(model.updateCount))", all: false)
            tab("All Apps", all: true)
            Spacer()
            HStack(spacing: 5) {
                Button { searching = true } label: {
                    Label("Search apps", systemImage: "magnifyingglass").labelStyle(.iconOnly)
                }.keyboardShortcut("f").help("Search apps (⌘F)")
                TextField("Search apps", text: Binding(
                    get: { model.search }, set: { model.send(.searchChanged($0)) }
                )).textFieldStyle(.plain)
                    .focused($searching).onExitCommand {
                        model.send(.searchChanged(""))
                        searching = false
                    }
                if !model.search.isEmpty {
                    Button { model.send(.searchChanged("")) } label: {
                        Label("Clear search", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                    }
                }
            }.buttonStyle(.plain)
                .padding(.horizontal, 8).frame(width: 174, height: 26)
                .background(Color.rail.opacity(0.7), in: .rect(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(searching ? Color.pine : Color.hairline))
        }
    }

    private func tab(_ title: String, all: Bool) -> some View {
        let selected = model.showingAll == all
        return Button { model.send(.tabChanged(all)) } label: {
            Text(title).fontWeight(.medium)
                .foregroundStyle(selected ? Color.pine : .secondary)
                .frame(height: 39).contentShape(.rect)
                .overlay(alignment: .bottom) {
                    if selected { Capsule().fill(Color.pine).frame(height: 2) }
                }
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct AppList: View {
    let model: AppUpdatesViewModel
    let showSettings: () -> Void
    let reviewBackup: (InstalledApp) -> Void
    let applicationOperationsAvailable: Bool
    let backupReviewAvailable: Bool

    var body: some View {
        let query = model.search.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = model.apps.filter { app in
            (model.showingAll || app.available != nil) &&
                (query.isEmpty || app.name.localizedCaseInsensitiveContains(query)
                 || app.id.localizedCaseInsensitiveContains(query))
        }
        if rows.isEmpty {
            if !query.isEmpty {
                EmptyPane(symbol: "magnifyingglass", title: "No matching apps",
                          message: "Try another name or clear the search.") {
                    Button("Clear Search") { model.send(.searchChanged("")) }
                }
            } else if model.isScanning {
                EmptyPane(symbol: "arrow.triangle.2.circlepath", title: "Checking for updates…",
                          message: "You can close this window while Upkima checks your apps.") {}
            } else if model.lastChecked == nil || model.warning != nil {
                EmptyPane(symbol: "arrow.triangle.2.circlepath", title: "No verified updates",
                          message: "Check now to compare your installed apps with Homebrew releases.") {
                    if !model.showingAll && !model.apps.isEmpty { allAppsButton }
                }
            } else if model.apps.isEmpty {
                EmptyPane(symbol: "app.dashed", title: "No apps found",
                          message: "Upkima checks Applications on your Mac and in your home folder.") {}
            } else {
                EmptyPane(symbol: "checkmark", title: "No Homebrew updates available",
                          message: "Check All Apps for the App Store and other updaters.") {
                    allAppsButton
                }
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { app in
                        AppUpdateRow(app: app, model: model, showSettings: showSettings, reviewBackup: reviewBackup,
                                     applicationOperationsAvailable: applicationOperationsAvailable, backupReviewAvailable: backupReviewAvailable)
                        Divider()
                    }
                }
            }.id(model.showingAll)
        }
    }

    private var allAppsButton: some View {
        Button("Show All Apps") { model.send(.tabChanged(true)) }
    }
}

private struct UpdateFooter: View {
    let model: AppUpdatesViewModel
    let applicationOperationsAvailable: Bool

    var body: some View {
        let selected = model.selectedOffers
        let count = selected.count
        HStack(spacing: 14) {
            if model.isInstalling {
                ProgressView().controlSize(.small)
                Text(model.progress ?? "Preparing updates…")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(3)
                Spacer()
                Button("Stop After Current") { model.send(.stopAfterCurrent) }
                    .disabled(model.quitApproval != nil)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    if let message = model.message {
                        Text(message).lineLimit(3).help(message).textSelection(.enabled)
                    }
                    if count > 0 || model.message == nil {
                        Text(model.search.isEmpty ? "\(count) selected  ·  Homebrew" : "\(count) selected across all results")
                            .foregroundStyle(.secondary)
                    }
                }.font(.callout)
                Spacer()
                Button(count == 0 ? "Update Selected" : "Update Selected (\(count))") {
                    model.send(.install(selected))
                }.buttonStyle(ActionStyle()).fixedSize().disabled(count == 0 || model.isBusy || !applicationOperationsAvailable)
            }
        }.padding(.top, 16)
    }
}

package struct AppUpdateSettings: View {
    let model: AppUpdatesViewModel

    package init(model: AppUpdatesViewModel) {
        self.model = model
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("App Updates").font(.headline)
            HStack {
                Picker("Check installed apps", selection: Binding(
                    get: { model.cadence }, set: { model.send(.setCadence($0)) }
                )) {
                    ForEach(ScanCadence.allCases, id: \.self) { cadence in
                        Text(cadence.rawValue).tag(cadence)
                    }
                }.fixedSize()
                Spacer()
                if model.canRequestNotifications {
                    Button("Enable Notifications") { model.send(.enableNotifications) }
                }
            }
            Text("Upkima checks for new Homebrew releases while it’s running. You choose which apps to update.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
