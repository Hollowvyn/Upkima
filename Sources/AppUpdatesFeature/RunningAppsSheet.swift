import AppUpdates
import SharedUI
import SwiftUI

/// A separate sheet keeps file monitoring independent of the user's update decision.
package struct RunningAppsSheet: View {
    let model: AppUpdatesViewModel
    private let approval: AppQuitApproval?
    @State private var allowed: Set<String>

    package init(model: AppUpdatesViewModel) {
        self.model = model
        approval = model.quitApproval
        _allowed = State(initialValue: Set(approval?.apps.map(\.id) ?? []))
    }

    package var body: some View {
        if let approval { content(for: approval) }
    }

    private func content(for approval: AppQuitApproval) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Which apps can close?").font(.title2.weight(.semibold))
            Text("Checked apps will reopen after updating. Unchecked apps will stay open and skip this update.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 5)
            Divider().padding(.top, 14)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(approval.apps) { app in
                        Toggle(isOn: permission(for: app)) {
                            HStack(spacing: 9) {
                                AppIcon(app: app, resolve: model.icon)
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
            }.frame(height: CGFloat(min(5, approval.apps.count)) * 52)
            HStack {
                Button("Cancel", role: .cancel) { model.send(.cancelPrompt(approval.id)) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Skip Running Apps") { model.send(.confirmQuit(approval.id, [])) }
                Button("Continue") { model.send(.confirmQuit(approval.id, allowed)) }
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
