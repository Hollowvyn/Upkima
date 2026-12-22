import AppUpdates
import SwiftUI

/// A separate sheet keeps file monitoring independent of the user's update decision.
struct RunningAppsSheet: View {
    let model: AppUpdatesViewModel
    @State private var allowed: Set<String>

    init(model: AppUpdatesViewModel) {
        self.model = model
        _allowed = State(initialValue: Set(model.runningPrompt.map(\.id)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Which apps can close?").font(.title2.weight(.semibold))
            Text("Checked apps will reopen after updating. Unchecked apps will stay open and skip this update.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 5)
            Divider().padding(.top, 14)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.runningPrompt) { app in
                        Toggle(isOn: permission(for: app)) {
                            HStack(spacing: 9) {
                                AppIcon(app: app)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name).fontWeight(.medium).lineLimit(1)
                                    Text((app.id as NSString).abbreviatingWithTildeInPath)
                                        .font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                            }
                        }.toggleStyle(.checkbox).frame(height: 51).padding(.horizontal, 3)
                            .help(app.id)
                        Divider()
                    }
                }
            }.frame(height: CGFloat(min(5, model.runningPrompt.count)) * 52)
            HStack {
                Button("Cancel", role: .cancel, action: model.cancelPrompt).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Skip Running Apps") { model.confirmQuit([]) }
                Button("Continue") { model.confirmQuit(allowed) }
                    .buttonStyle(ActionStyle()).keyboardShortcut(.defaultAction)
            }.padding(.top, 18)
        }.frame(width: 410).padding(22).background(Color.canvas).tint(.pine)
    }

    private func permission(for app: InstalledApp) -> Binding<Bool> {
        Binding(get: { allowed.contains(app.id) }, set: { granted in
            if granted { allowed.insert(app.id) } else { allowed.remove(app.id) }
        })
    }
}
