import InstalledApps
import SwiftUI

@MainActor
package struct AppCleanerSettings: View {
    let model: AppCleanerViewModel
    let save: (ApplicationCleanerPreferences) -> Void
    let chooseTrash: () -> Void

    package init(model: AppCleanerViewModel, save: @escaping (ApplicationCleanerPreferences) -> Void,
                 chooseTrash: @escaping () -> Void) {
        self.model = model
        self.save = save
        self.chooseTrash = chooseTrash
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("App Cleaner").font(.headline)
            HStack {
                Text("Starting view")
                Spacer()
                Picker("Starting view", selection: Binding(get: { model.preferences.startupMode }, set: { value in
                    update { $0.startupMode = value }
                })) {
                    Text("Applications").tag(ApplicationCleanerPreferences.StartupMode.applications)
                    Text("Drop Zone").tag(ApplicationCleanerPreferences.StartupMode.dropZone)
                }.labelsHidden().frame(width: 170)
            }
            Toggle("Show protected applications and components", isOn: Binding(get: { model.preferences.showProtectedApps }, set: { value in
                update { $0.showProtectedApps = value }
            })).toggleStyle(.switch).controlSize(.small)
            Toggle("Protect running applications", isOn: Binding(get: { model.preferences.protectRunningApps }, set: { value in
                update { $0.protectRunningApps = value }
            })).toggleStyle(.switch).controlSize(.small).disabled(model.hasPendingApplicationOperation)
            Text("When running-app protection is off, Upkima asks before requesting a normal quit. Related data and active processes are checked again before removal.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider().padding(.vertical, 4)
            Toggle("SmartDelete", isOn: Binding(get: { model.preferences.smartDeleteEnabled }, set: { value in
                update { $0.smartDeleteEnabled = value }
            })).toggleStyle(.switch).controlSize(.small).disabled(model.hasPendingApplicationOperation && !model.preferences.smartDeleteEnabled)
            Text("Monitor approved Trash locations while Upkima is running. Cleanup always requires a review and confirmation. Monitoring continues with the window closed and stops when you quit Upkima.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Approved Trash locations").font(.callout.weight(.medium))
                Spacer()
                Button("Choose Trash…", action: chooseTrash).disabled(model.hasPendingApplicationOperation)
            }
            ForEach(model.preferences.approvedTrashRoots, id: \.path) { url in
                protectionRow(url.path) { update { $0.approvedTrashRoots.removeAll { $0.path == url.path } } }
            }
            if model.preferences.approvedTrashRoots.isEmpty {
                Text("No Trash locations approved.").font(.caption).foregroundStyle(.secondary)
            }
            if !model.preferences.protectedBundleIDs.isEmpty || !model.preferences.protectedPaths.isEmpty {
                Text("Personal application protections").font(.callout.weight(.medium))
                ForEach(model.preferences.protectedBundleIDs.sorted(), id: \.self) { id in
                    protectionRow(id) { update { $0.protectedBundleIDs.remove(id) } }.disabled(model.hasPendingApplicationOperation)
                }
                ForEach(model.preferences.protectedPaths.sorted(), id: \.self) { path in
                    protectionRow(path) { update { $0.protectedPaths.remove(path) } }.disabled(model.hasPendingApplicationOperation)
                }
            }
        }.disabled(model.isBusy)
    }

    private func protectionRow(_ value: String, remove: @escaping () -> Void) -> some View {
        HStack {
            Label(value, systemImage: "lock.fill").font(.callout).lineLimit(2).help(value)
            Spacer()
            Button("Remove", action: remove).accessibilityLabel("Remove protection for \(value)")
        }
    }

    private func update(_ change: (inout ApplicationCleanerPreferences) -> Void) {
        var preferences = model.preferences
        change(&preferences)
        save(preferences)
    }
}
