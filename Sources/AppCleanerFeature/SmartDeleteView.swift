import InstalledApps
import SharedUI
import SwiftUI

@MainActor
struct SmartDeleteView: View {
    let model: AppCleanerViewModel
    let send: (AppCleanerAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("SmartDelete").font(.headline)
                Spacer()
                if model.smartDeleteMonitoring {
                    Label("Monitoring", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("When an exact unmanaged app moves to an approved Trash location, Upkima checks for a replacement or related installed copy before offering a review. It only moves files after your confirmation.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let warning = model.smartDeleteWarning {
                Banner(notice: Notice(text: warning, error: true))
            }
            if !model.preferences.smartDeleteEnabled {
                EmptyPane(symbol: "trash.slash", title: "SmartDelete is off", message: "Choose whether to monitor approved Trash locations in Settings.") {
                    Button("Open Settings") { send(.showSettings) }
                }
            } else if model.smartDeleteProposals.isEmpty {
                EmptyPane(symbol: "checkmark.circle", title: "No pending reviews", message: model.smartDeleteMonitoring ? "New verified removal events appear here." : (model.preferences.approvedTrashRoots.isEmpty ? "Approve an accessible Trash location in Settings to start monitoring." : "Waiting for complete information from the approved locations.")) {
                    Button("Open Settings") { send(.showSettings) }
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.smartDeleteProposals) { proposal in
                            row(proposal)
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private func row(_ proposal: SmartDeleteProposal) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "app.badge.checkmark").font(.title2).foregroundStyle(Color.pine)
            VStack(alignment: .leading, spacing: 4) {
                Text(proposal.target.name).fontWeight(.medium)
                Text(proposal.target.id).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(proposal.target.id)
                Text("In Trash · \(proposal.confirmedAt.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Ignore") { send(.ignoreLeftovers(proposal.id)) }.disabled(model.isBusy)
            Button("Review…") { send(.reviewLeftovers(proposal)) }.buttonStyle(ActionStyle()).disabled(model.isBusy)
        }.padding(.vertical, 10).contentShape(.rect)
            .contextMenu {
                Button("Review Related Files…") { send(.reviewLeftovers(proposal)) }.disabled(model.isBusy)
                Button("Show in Finder") { send(.reveal(proposal.trash.url)) }
                Button("Ignore") { send(.ignoreLeftovers(proposal.id)) }.disabled(model.isBusy)
            }
            .accessibilityElement(children: .contain)
    }
}
