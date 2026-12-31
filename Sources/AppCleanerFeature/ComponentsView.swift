import AppKit
import InstalledApps
import SharedUI
import SwiftUI

@MainActor
struct ComponentsView: View {
    let model: AppCleanerViewModel
    let icon: (URL) -> NSImage?
    let send: (AppCleanerAction) -> Void
    @State private var choosingLocations = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Embedded components stay with their host app.").font(.callout)
                    Text("Approve known widget and plug-in locations to review standalone copies.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Choose Locations…") { choosingLocations = true }
                    .keyboardShortcut("l", modifiers: .command).help("Choose approved component locations (⌘L)")
                    .disabled(model.isBusy || model.hasPendingApplicationOperation || model.componentDirectories.isEmpty)
            }
            if let warning = model.componentWarning {
                Banner(notice: Notice(text: warning, error: true))
                ForEach(model.componentUnreadableRoots.prefix(3), id: \.path) { url in
                    Text(url.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(url.path)
                }
            }
            if model.visibleComponents.isEmpty {
                EmptyPane(symbol: "puzzlepiece.extension", title: model.componentSearch.isEmpty ? "No components to show" : "No matching components",
                          message: model.componentSearch.isEmpty ? "Scan included application hosts and approved standalone locations." : "Try another name, identifier or host application.") {
                    if !model.componentSearch.isEmpty {
                        Button("Clear Search") { model.componentSearch = "" }
                    } else {
                        Button("Scan Again") { send(.refreshComponents) }.disabled(model.isBusy)
                    }
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.visibleComponents) { component in
                            row(component)
                            Divider()
                        }
                    }
                }
                HStack {
                    Text("\(model.visibleComponents.count) shown").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Review Selected…") {
                        if let component = model.selectedComponent { send(.reviewComponent(component)) }
                    }.buttonStyle(ActionStyle()).keyboardShortcut(.return, modifiers: .command)
                        .disabled(model.isBusy || !model.visibleComponents.contains { $0.id == model.selectedComponentPath })
                }
            }
        }.sheet(isPresented: $choosingLocations) {
            ComponentLocationsView(directories: model.componentDirectories,
                                   approved: model.preferences.approvedComponentRoots ?? []) { selected in
                choosingLocations = false
                send(.setComponentRoots(selected))
            } cancel: { choosingLocations = false }
        }
    }

    private func row(_ component: InstalledComponent) -> some View {
        let selected = model.selectedComponentPath == component.id
        let reason = model.componentProtectionReason(component)
        return Button { send(.selectComponent(component)) } label: {
            HStack(spacing: 11) {
                if let image = icon(component.url) {
                    Image(nsImage: image).resizable().scaledToFit().frame(width: 30, height: 30)
                } else {
                    Image(systemName: component.kind == .widget ? "rectangle.on.rectangle" : "puzzlepiece.extension").font(.title2)
                        .foregroundStyle(.secondary).frame(width: 30)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(component.name).fontWeight(.medium).lineLimit(1)
                    Text(component.id).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(component.id)
                    if let reason { Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                    else if component.canReviewRemoval && !component.ownershipChecked {
                        Text("Ownership checked during review").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text(component.format.title).font(.callout)
                    Text(locationTitle(component)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if !component.version.isEmpty { Text(component.version).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
                }
                if reason != nil { Image(systemName: "lock.fill").foregroundStyle(.secondary).accessibilityLabel("Protected") }
            }.padding(.vertical, 9).padding(.horizontal, 8)
                .background(selected ? Color.pine.opacity(0.12) : .clear, in: .rect(cornerRadius: 6)).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityLabel("\(component.name), \(component.format.title), \(locationTitle(component)), \(component.id)")
            .contextMenu {
                Button("Review Component…") { send(.reviewComponent(component)) }.disabled(model.isBusy)
                Button("Show in Finder") { send(.reveal(component.url)) }
                let protected = model.preferences.protectedPaths.contains(component.id)
                Button(protected ? "Remove Personal Protection" : "Protect Component") {
                    send(.setComponentProtection(component, !protected))
                }.disabled(model.isBusy)
            }
    }
}

@MainActor
struct ComponentReviewView: View {
    let model: AppCleanerViewModel
    let review: ComponentCleanupReview
    let send: (AppCleanerAction) -> Void

    var body: some View {
        let component = review.target
        let candidate = review.candidate
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Button { send(.cancelReview) } label: { Label("Back to components", systemImage: "chevron.left").labelStyle(.iconOnly) }
                    .disabled(model.isBusy)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Review \(component.name)").font(.headline)
                    Text(component.id).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    Text("\(component.format.title) · \(locationTitle(component))" + (component.version.isEmpty ? "" : " · \(component.version)"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Show in Finder") { send(.reveal(component.url)) }
            }
            Divider()
            HStack(alignment: .top, spacing: 10) {
                if review.canRemove {
                    Toggle("Select component bundle", isOn: Binding(get: { model.selectedIDs.contains(candidate.id) },
                        set: { model.setSelected(candidate, $0) })).toggleStyle(.checkbox).labelsHidden().disabled(model.isBusy)
                } else {
                    Image(systemName: "lock.fill").foregroundStyle(.secondary).accessibilityLabel("Component protected")
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(candidate.url.lastPathComponent).fontWeight(.medium)
                    Text(candidate.evidence.map(\.rawValue).sorted().joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let reason = candidate.protectionReason {
                        Text(reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if let warning = candidate.warning { Text(warning).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(candidate.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Size unknown").font(.caption)
                    Text(review.canRemove ? "Trash" : "Protected").font(.callout).foregroundStyle(review.canRemove ? Color.pine : .secondary)
                }
            }.padding(.vertical, 6)
            Text("This review covers the exact component bundle. Related application data and host apps are protected.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Divider()
            HStack {
                Text("\(model.selectedCandidates.count) \(model.selectedCandidates.count == 1 ? "item" : "items") selected").font(.callout.weight(.medium))
                Spacer()
                Button("Move Selected to Trash…") { send(.prepareRemoval) }.buttonStyle(ActionStyle())
                    .keyboardShortcut(.return, modifiers: .command).disabled(!model.canSubmit)
            }
        }
    }
}

@MainActor
private struct ComponentLocationsView: View {
    let directories: [InstalledComponentDirectory]
    let save: ([URL]) -> Void
    let cancel: () -> Void
    @State private var selection: Set<String>

    init(directories: [InstalledComponentDirectory], approved: [URL], save: @escaping ([URL]) -> Void, cancel: @escaping () -> Void) {
        self.directories = directories
        self.save = save
        self.cancel = cancel
        _selection = State(initialValue: Set(approved.map(\.path)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Widget and plug-in locations").font(.title2.weight(.semibold))
            Text("Select the specific standard directories Upkima may inspect. macOS and shared components remain protected.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(directories) { directory in
                        Toggle(isOn: Binding(get: { selection.contains(directory.id) }, set: { value in
                            if value { selection.insert(directory.id) } else { selection.remove(directory.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(directory.title).fontWeight(.medium)
                                Text(directory.url.path).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                            }
                        }.toggleStyle(.checkbox)
                        Divider()
                    }
                }
            }.frame(maxHeight: 340)
            HStack {
                Button("Clear Selection") { selection.removeAll() }
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Save Locations") { save(directories.filter { selection.contains($0.id) }.map(\.url)) }
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 520).background(Color(nsColor: .windowBackgroundColor))
    }
}

private func locationTitle(_ component: InstalledComponent) -> String {
    switch component.location {
    case .embedded: "In \(component.host?.name ?? "host app")"
    case .userStandalone, .shared, .system: component.location.title
    }
}
