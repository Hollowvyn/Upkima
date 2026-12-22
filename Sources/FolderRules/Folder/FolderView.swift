import RuleCore
import SwiftUI

struct FolderView: View {
    let model: Workspace
    let folder: WatchedFolder

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FolderHeader(model: model, folder: folder)
            FolderTabs(selection: model.page) { model.select(folder.id, page: $0) }
            Divider()
            if let issue = model.issues[folder.id] {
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

private struct FolderHeader: View {
    let model: Workspace
    let folder: WatchedFolder

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.fill").font(.system(size: 27)).foregroundStyle(Color.pine)
            VStack(alignment: .leading, spacing: 3) {
                Text(folder.title).font(.system(size: 22, weight: .semibold)).lineLimit(1)
                Text((folder.path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).font(.callout).help(folder.path)
            }
            Spacer()
            WatchMenu(watching: model.active.contains(folder.id), includeExisting: folder.includeExisting == true,
                      toggle: model.toggleWatch)
                .disabled(!model.canWatch)
            Menu {
                Button("Show in Finder", action: showInFinder)
                Button("Import Rules…", action: model.importRules)
                Button("Review File Access…", action: model.requestFileSettings)
                Divider()
                Button("Remove Folder…", role: .destructive, action: model.removeFolder)
            } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Folder options")
        }.padding(.bottom, 18)
    }

    private func showInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder.path, isDirectory: true)])
    }
}

private struct WatchMenu: View {
    let watching: Bool
    let includeExisting: Bool
    let toggle: (Bool?) -> Void

    private var title: String {
        guard watching else { return "Start Auto-Move" }
        return includeExisting ? "Auto · Existing & New" : "Auto · New Files"
    }

    var body: some View {
        Menu {
            if watching { Button("Pause Automatic Moves") { toggle(nil) } }
            Button("Auto-Move New Files Only") { toggle(false) }.disabled(watching && !includeExisting)
            Button("Auto-Move Existing & New Files") { toggle(true) }.disabled(watching && includeExisting)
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
