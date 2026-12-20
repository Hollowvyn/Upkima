import SwiftUI
import ServiceManagement

struct SettingsView: View {
    let model: Workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Settings").font(.system(size: 23, weight: .semibold))
                Spacer()
                Button("Done") { model.select(model.selection) }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    general
                    Divider()
                    releases
                    Divider()
                    localData
                    Text("Folder Rules \(Updates.version)   ·   Based on Forel 1.3.0   ·   GPLv3+")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 6).padding(.bottom, 20)
            }
        }.padding(.horizontal, 28).padding(.top, 42)
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("General").font(.headline)
            HStack {
                Label("Search commands", systemImage: "magnifyingglass")
                Spacer()
                if model.hotkeyWorks { KeyHint("⌃⌥⌘R") }
                else { Text("Global shortcut unavailable. Use ⌘K in the window.").foregroundStyle(.secondary) }
            }
            Toggle("Launch at login", isOn: Binding(get: {
                model.login == .enabled || model.login == .requiresApproval
            }, set: model.setLogin)).toggleStyle(.switch).controlSize(.small).disabled(model.testing)
            if model.login == .requiresApproval {
                Button("Review login permission…") { model.requestLoginSettings() }
            }
            Button("Review file access…") { model.requestFileSettings() }
        }
    }

    private var releases: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Updates").font(.headline)
            HStack {
                Toggle("Check for \(model.updates.subject) updates at launch", isOn:
                        Binding(get: { model.config.checkUpdates }, set: model.setUpdates))
                    .toggleStyle(.switch).controlSize(.small).disabled(model.testing)
                Spacer()
                if model.updates.isChecking { ProgressView().controlSize(.small) }
                if model.config.checkUpdates {
                    Button("Check Now") { model.updates.check() }.disabled(model.updates.isChecking)
                }
            }
            Text("Opting in contacts GitHub for the latest \(model.updates.repository) release. No folder data is sent. Nothing is installed automatically.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !model.updates.status.isEmpty {
                HStack {
                    Text(model.updates.status)
                    if model.updates.newer, let url = URL(string: "https://github.com/\(model.updates.repository)/releases/latest") {
                        Link("View release", destination: url)
                    }
                }
            }
        }
    }

    private var localData: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Local data").font(.headline)
            Text("Settings and the latest 500 actions are encrypted on this Mac. The key stays in your login Keychain. Configuration exports are plain JSON.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Export Configuration…") { model.export(diagnostics: false) }
                Button("Import Rules…") { model.importRules() }.disabled(model.folder == nil)
                Button("Export Diagnostics…") { model.export(diagnostics: true) }
            }
            HStack {
                Button("Show Data in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.directory]) }
                Button("Clear Activity…", role: .destructive) { model.clearHistory() }.disabled(model.history.isEmpty)
            }
        }
    }
}
