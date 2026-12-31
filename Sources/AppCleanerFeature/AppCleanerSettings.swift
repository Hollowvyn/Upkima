import InstalledApps
import SwiftUI

@MainActor
package struct AppCleanerSettings: View {
    let model: AppCleanerViewModel
    let save: (ApplicationCleanerPreferences) -> Void

    package init(model: AppCleanerViewModel, save: @escaping (ApplicationCleanerPreferences) -> Void) {
        self.model = model
        self.save = save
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
            Toggle("Show protected applications", isOn: Binding(get: { model.preferences.showProtectedApps }, set: { value in
                update { $0.showProtectedApps = value }
            })).toggleStyle(.switch).controlSize(.small)
            Toggle("Protect running applications", isOn: Binding(get: { model.preferences.protectRunningApps }, set: { value in
                update { $0.protectRunningApps = value }
            })).toggleStyle(.switch).controlSize(.small)
            Text("When running-app protection is off, Upkima asks before requesting a normal quit. Related data and active processes are checked again before removal.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !model.preferences.protectedBundleIDs.isEmpty || !model.preferences.protectedPaths.isEmpty {
                Text("Personal application protections").font(.callout.weight(.medium))
                ForEach(model.preferences.protectedBundleIDs.sorted(), id: \.self) { id in
                    protectionRow(id) { update { $0.protectedBundleIDs.remove(id) } }
                }
                ForEach(model.preferences.protectedPaths.sorted(), id: \.self) { path in
                    protectionRow(path) { update { $0.protectedPaths.remove(path) } }
                }
            }
        }.disabled(model.isBusy || model.pending != nil)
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
