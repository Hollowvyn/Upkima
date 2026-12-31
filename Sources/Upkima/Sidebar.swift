import SharedUI
import SwiftUI
import RuleCore

struct Sidebar: View {
    let model: AppSession

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                FolderArt(size: 31)
                Text(AppBuild.name).font(.system(size: 17, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }.padding(.bottom, 18).padding(.leading, 6)
            Button(action: model.palette) {
                HStack {
                    Image(systemName: "magnifyingglass")
                    Text("Commands")
                    Spacer()
                    KeyHint("⌘K")
                }.padding(.horizontal, 10).frame(height: 34)
                    .contentShape(.rect)
                    .modifier(CommandButtonSurface())
            }.foregroundStyle(.secondary)
            HStack {
                Text("Folders").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Button(action: model.chooseFolder) {
                    Image(systemName: "plus").fontWeight(.medium).frame(width: 22, height: 22)
                }.help("Add folder (⌘O)").accessibilityLabel("Add folder")
            }.padding(.init(top: 23, leading: 9, bottom: 6, trailing: 4))
            FolderList(model: model)
            Divider().padding(.vertical, 11)
            Button(action: model.showAppUpdates) {
                let selected = model.destination == .appUpdates
                let count = model.appUpdates.updateCount
                HStack {
                    Image(systemName: "arrow.triangle.2.circlepath")
                    Text("App Updates").fontWeight(selected ? .medium : .regular)
                    Spacer()
                    if count > 0 {
                        Text("\(count)").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                            .padding(.horizontal, 6).frame(minWidth: 19, minHeight: 18)
                            .background(Color.pine.opacity(0.12), in: .capsule)
                            .accessibilityLabel("\(count) updates available")
                    }
                }.padding(.horizontal, 10).frame(height: 34).contentShape(.rect)
                    .foregroundStyle(selected ? Color.pine : .primary)
                    .background(selected ? Color.pine.opacity(0.13) : .clear, in: .rect(cornerRadius: 8))
            }.accessibilityAddTraits(model.destination == .appUpdates ? .isSelected : [])
            Button(action: model.showAppCleaner) {
                let selected = model.destination == .appCleaner
                HStack {
                    Image(systemName: "sparkles.rectangle.stack")
                    Text("App Cleaner").fontWeight(selected ? .medium : .regular)
                    Spacer()
                    if !model.appCleaner.smartDeleteProposals.isEmpty {
                        Text("\(model.appCleaner.smartDeleteProposals.count)").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                            .padding(.horizontal, 6).frame(minWidth: 19, minHeight: 18)
                            .background(Color.pine.opacity(0.12), in: .capsule)
                            .accessibilityLabel("\(model.appCleaner.smartDeleteProposals.count) pending leftover reviews")
                    }
                    if model.appCleaner.isBusy { ProgressView().controlSize(.small) }
                }.padding(.horizontal, 10).frame(height: 34).contentShape(.rect)
                    .foregroundStyle(selected ? Color.pine : .primary)
                    .background(selected ? Color.pine.opacity(0.13) : .clear, in: .rect(cornerRadius: 8))
            }.accessibilityAddTraits(model.destination == .appCleaner ? .isSelected : [])
            Button(action: model.showSettings) {
                HStack {
                    Image(systemName: "gearshape")
                    Text("Settings")
                    if model.updates.newer {
                        Circle().fill(.orange).frame(width: 7, height: 7).accessibilityLabel("Update available")
                    }
                    Spacer()
                    KeyHint("⌘,")
                }.padding(.horizontal, 10).frame(height: 34).contentShape(.rect)
                    .background(model.destination == .settings ? Color.pine.opacity(0.13) : .clear, in: .rect(cornerRadius: 8))
            }.accessibilityAddTraits(model.destination == .settings ? .isSelected : [])
        }.padding(.horizontal, 14).padding(.top, 44).padding(.bottom, 14)
            .buttonStyle(.plain).background(Color.rail).disabled(model.failure != nil)
    }
}

private struct FolderList: View {
    let model: AppSession

    var body: some View {
        let folders = model.config.folders
        if folders.isEmpty {
            Text("No folders yet").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 9).padding(.top, 4)
        }
        ScrollView {
            LazyVStack(spacing: 3) {
                ForEach(folders) { folder in
                    Button { model.openFolder(folder.id) } label: {
                        FolderLabel(folder: folder, selected: model.destination == .folder && model.selection == folder.id,
                                    issue: model.issues[folder.id], watching: model.active.contains(folder.id))
                    }.help(folder.path)
                }
            }
        }
    }
}

private struct FolderLabel: View {
    let folder: WatchedFolder
    let selected: Bool
    let issue: String?
    let watching: Bool

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: selected ? "folder.fill" : "folder")
                .foregroundStyle(selected ? Color.pine : Color.secondary)
            Text(folder.title).lineLimit(1).truncationMode(.middle)
                .fontWeight(selected ? .medium : .regular)
            Spacer()
            if let issue {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel(issue)
            } else if watching {
                Circle().fill(Color.pine).frame(width: 7, height: 7).accessibilityLabel("Watching")
            }
        }.padding(.horizontal, 10).frame(height: 34).contentShape(.rect)
            .background(selected ? Color.pine.opacity(0.13) : .clear, in: .rect(cornerRadius: 8))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct CommandButtonSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !reduceTransparency {
            content.glassEffect(.regular, in: .rect(cornerRadius: 8))
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }

    private func fallback(_ content: Content) -> some View {
        content.background(Color.canvas, in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.hairline))
    }
}
