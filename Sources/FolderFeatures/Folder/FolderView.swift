import SharedUI
import RuleCore
import SwiftUI

package struct FolderView: View {
    package init(model: FolderScreen) { self.model = model; folder = model.folder }
    let model: FolderScreen
    let folder: WatchedFolder

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FolderHeader(model: model, folder: folder)
            if let depth = folder.recursionDepth {
                Text("Includes \(depth) subfolder level\(depth == 1 ? "" : "s") · Local destinations are beside each source.")
                    .font(.callout).foregroundStyle(.secondary).padding(.top, 8)
            }
            FolderTabs(selection: model.page) { model.send(.select($0)) }
            Divider()
            if model.watching || model.issue != nil {
                WatchHealthRow(model: model)
            }
            if let issue = model.issue {
                Banner(notice: Notice(text: issue, error: true)).padding(.top, 10)
            }
            switch model.page {
            case .rules where folder.rules.isEmpty: RuleStarters(model: model)
            case .rules: RuleList(model: model, folder: folder)
            case .preview: PreviewList(model: model)
            case .activity: ActivityList(model: model).id(folder.id)
            }
        }.padding(.horizontal, 28).padding(.top, 42)
    }
}

private struct WatchHealthRow: View {
    let model: FolderScreen

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { context in
            if let sample = model.health() {
                HStack {
                    Label(sample.summary(at: context.date),
                          systemImage: sample.stopped ? "exclamationmark.triangle" : "waveform.path.ecg")
                        .foregroundStyle(sample.stopped ? Color.orange : Color.secondary)
                        .lineLimit(1).minimumScaleFactor(0.85)
                    Spacer()
                    if sample.disconnected {
                        Button("Pause") { model.send(.watch(nil)) }
                    } else if sample.stopped {
                        Button("Reselect Folder…") { model.send(.reselect) }
                    } else if model.page != .activity {
                        Button("Review Activity") { model.send(.select(.activity)) }
                    }
                }
                .font(.callout).buttonStyle(.link).padding(.top, 10)
                .help("Latest scan \(sample.lastMilliseconds) ms. Pause before reviewing access or restarting a stalled watch.")
            }
        }
    }
}

private struct FolderHeader: View {
    let model: FolderScreen
    let folder: WatchedFolder
    @State private var archiveReview = false

    private var hasDatedArchive: Bool {
        folder.rules.contains { $0.enabled && $0.datedArchive == true }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.fill").font(.system(size: 27)).foregroundStyle(Color.pine)
            VStack(alignment: .leading, spacing: 3) {
                Text(folder.title).font(.system(size: 22, weight: .semibold)).lineLimit(1)
                Text((folder.path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).font(.callout).help(folder.path)
            }
            Spacer()
            WatchMenu(watching: model.watching, waiting: folder.watching && !model.watching,
                      includeExisting: folder.includeExisting == true,
                      toggle: { model.send(.watch($0)) })
                .disabled(!model.canWatch)
            Menu {
                Button("Show in Finder", action: { model.send(.reveal) })
                Button("Copy Rules to Folder…") { model.send(.copyRules(nil)) }
                    .disabled(folder.rules.isEmpty)
                Button("Import Rules…", action: { model.send(.importRules) })
                Menu("Subfolder Depth") {
                    Picker("Subfolder Depth", selection: Binding(get: { folder.recursionDepth ?? 0 }, set: {
                        model.send(.recursionDepth($0 == 0 ? nil : $0))
                    })) {
                        Text("Direct files only").tag(0)
                        ForEach(1...5, id: \.self) { Text($0 == 1 ? "1 level" : "\($0) levels").tag($0) }
                    }.pickerStyle(.inline)
                }.disabled(folder.watching)
                Button("Archive Review…") { archiveReview = true }
                    .disabled(!hasDatedArchive && folder.archiveRetentionDays == nil)
                Button("Review File Access…", action: { model.send(.requestFileSettings) })
                Divider()
                Button("Remove Folder…", role: .destructive, action: { model.send(.removeFolder) })
            } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Folder options")
                .popover(isPresented: $archiveReview, arrowEdge: .bottom) {
                    ArchiveReviewSettings(currentDays: folder.archiveRetentionDays, canEnable: hasDatedArchive,
                                          save: { model.send(.archiveRetention($0)); archiveReview = false },
                                          cancel: { archiveReview = false })
                }
        }.padding(.bottom, 18)
    }

}

private struct ArchiveReviewSettings: View {
    let canEnable: Bool
    let save: (Int?) -> Void
    let cancel: () -> Void
    @State private var enabled: Bool
    @State private var days: String

    init(currentDays: Int?, canEnable: Bool, save: @escaping (Int?) -> Void, cancel: @escaping () -> Void) {
        self.canEnable = canEnable
        self.save = save
        self.cancel = cancel
        _enabled = State(initialValue: currentDays != nil)
        _days = State(initialValue: String(currentDays ?? 30))
    }

    private var validDays: Int? {
        guard days.utf8.allSatisfy({ (48...57).contains($0) }),
              let count = Int(days), (1...36_500).contains(count) else { return nil }
        return count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Archive review").font(.headline)
            Toggle("Review files moved to dated archive batches", isOn: $enabled)
                .toggleStyle(.checkbox).disabled(!canEnable && !enabled)
            if enabled {
                HStack {
                    Text("Move to Trash after")
                    TextField("Retention in days", text: $days)
                        .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 62)
                    Text("days in archive")
                }
            }
            Text("Only successfully transferred, unchanged files are eligible. Manual previews include due items; enabling automatic moves permits daily archive cleanup.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Saving pauses automatic moves for this folder. Review the preview before restarting.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Save", action: { save(enabled ? validDays : nil) })
                    .keyboardShortcut(.defaultAction).disabled(enabled && (!canEnable || validDays == nil))
            }
        }.padding(16).frame(width: 350)
    }
}

private struct WatchMenu: View {
    let watching: Bool
    let waiting: Bool
    let includeExisting: Bool
    let toggle: (Bool?) -> Void

    private var title: String {
        if waiting { return "Waiting for Drive" }
        guard watching else { return "Start Auto-Move" }
        return includeExisting ? "Auto · Existing & New" : "Auto · New Files"
    }

    var body: some View {
        Menu {
            if watching || waiting { Button("Pause Automatic Moves") { toggle(nil) } }
            Button("Auto-Move New Files Only") { toggle(false) }.disabled(waiting || (watching && !includeExisting))
            Button("Auto-Move Existing & New Files") { toggle(true) }.disabled(waiting || (watching && includeExisting))
        } label: {
            Label(title, systemImage: watching ? "bolt.fill" : "play.fill")
        }.menuStyle(.borderedButton).fixedSize()
            .help("Choose whether to include existing files. Undo is available in Activity.")
    }
}

private struct FolderTabs: View {
    let selection: Page
    let select: (Page) -> Void

    var body: some View {
        HStack(spacing: 21) {
            ForEach(Page.allCases, id: \.self) { page in
                Button { select(page) } label: {
                    Text(page.rawValue).fontWeight(.medium)
                        .foregroundStyle(page == selection ? Color.pine : .secondary)
                        .frame(height: 39).contentShape(.rect)
                        .overlay(alignment: .bottom) {
                            if page == selection { Capsule().fill(Color.pine).frame(height: 2) }
                        }
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(page == selection ? .isSelected : [])
            }
            Spacer()
        }
    }
}
