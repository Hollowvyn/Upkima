import SwiftUI
import RuleCore

struct WorkspaceView: View {
    @Bindable var model: Workspace
    var body: some View {
        ZStack(alignment: .top) {
            HStack(spacing: 0) {
                Sidebar(model: model).frame(width: 222)
                Divider()
                VStack(spacing: 0) {
                    if let failure = model.failure {
                        EmptyPane(symbol: "lock.trianglebadge.exclamationmark", title: "Couldn’t open local data", message: failure) {
                            Button("Try Again") { Task { await model.open() } }.buttonStyle(ActionStyle())
                        }
                    } else {
                        if model.settings { SettingsView(model: model) }
                        else if let folder = model.folder { FolderView(model: model, folder: folder) }
                        else if model.work == nil { welcome }
                        else { Spacer() }
                        if let notice = model.notice {
                            Banner(notice: notice) { model.notice = nil }
                                .padding(.horizontal, 26).padding(.vertical, 12)
                        }
                    }
                    if let work = model.work {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(work).foregroundStyle(.secondary)
                            Spacer()
                        }.padding(16)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.canvas)
            }.disabled(model.work != nil || model.showCommands)
            if model.showCommands {
                Color.black.opacity(0.22).onTapGesture { model.showCommands = false }
                Palette(model: model).padding(.top, 64)
            }
        }
        .background(Color.rail)
        .ignoresSafeArea()
        .tint(.pine)
        .sheet(item: $model.sheet, onDismiss: model.sheetClosed) { sheet in
            switch sheet {
            case .editor(let rule): RuleEditor(model: model, original: rule)
            case .restore(let backup): ImportSheet(model: model, backup: backup)
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            EmptyPane(symbol: nil, title: "Give your files a home",
                      message: "Choose a folder, then set rules for where files go. Preview every move before you turn on watching.") {
                Button { model.chooseFolder() } label: { Label("Choose Folder…", systemImage: "folder.badge.plus") }
                    .buttonStyle(ActionStyle())
            }
            Spacer(minLength: 0)
            Label("Only file names and metadata are checked.", systemImage: "lock")
                .font(.callout).foregroundStyle(.secondary).padding(.bottom, 26)
        }
    }
}

struct Sidebar: View {
    let model: Workspace
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                FolderArt(size: 31)
                Text("Folder Rules").font(.system(size: 17, weight: .semibold))
            }.padding(.bottom, 18).padding(.leading, 6)
            Button { model.palette() } label: {
                HStack {
                    Image(systemName: "magnifyingglass")
                    Text("Commands")
                    Spacer()
                    KeyHint("⌘K")
                }.padding(.horizontal, 10).frame(height: 34)
                    .background(Color.canvas.opacity(0.88), in: .rect(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.hairline))
            }.buttonStyle(.plain).foregroundStyle(.secondary)
            HStack {
                Text("Folders").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Button { model.chooseFolder() } label: {
                    Image(systemName: "plus").fontWeight(.medium).frame(width: 22, height: 22)
                }.buttonStyle(.plain).help("Add folder (⌘O)").accessibilityLabel("Add folder")
            }.padding(.init(top: 23, leading: 9, bottom: 6, trailing: 4))
            if model.config.folders.isEmpty {
                Text("No folders yet").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 9).padding(.top, 4)
            }
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(model.config.folders) { folder in
                        let chosen = !model.settings && model.selection == folder.id
                        Button { model.select(folder.id) } label: {
                            HStack(spacing: 9) {
                                Image(systemName: chosen ? "folder.fill" : "folder")
                                    .foregroundStyle(chosen ? Color.pine : Color.secondary)
                                Text(folder.title).lineLimit(1).truncationMode(.middle)
                                    .fontWeight(chosen ? .medium : .regular)
                                Spacer()
                                if model.issues[folder.id] != nil {
                                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                } else if model.active.contains(folder.id) {
                                    Circle().fill(Color.pine).frame(width: 7, height: 7).accessibilityLabel("Watching")
                                }
                            }.padding(.horizontal, 10).frame(height: 34).contentShape(.rect)
                                .background(chosen ? Color.pine.opacity(0.13) : .clear, in: .rect(cornerRadius: 8))
                        }.buttonStyle(.plain).help(folder.path)
                    }
                }
            }
            Divider().padding(.vertical, 11)
            Button { model.showSettings() } label: {
                HStack {
                    Image(systemName: "gearshape")
                    Text("Settings")
                    if model.updates.newer { Circle().fill(.orange).frame(width: 7, height: 7) }
                    Spacer()
                    KeyHint("⌘,")
                }.padding(.horizontal, 10).frame(height: 34).contentShape(.rect)
                    .background(model.settings ? Color.pine.opacity(0.13) : .clear, in: .rect(cornerRadius: 8))
            }.buttonStyle(.plain)
        }.padding(.horizontal, 14).padding(.top, 44).padding(.bottom, 14)
            .background(Color.rail).disabled(model.failure != nil)
    }
}

struct Palette: View {
    @Bindable var model: Workspace
    @FocusState private var focused: Bool

    var body: some View {
        let commands = model.commands
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search commands, rules and folders", text: $model.search)
                    .textFieldStyle(.plain).font(.system(size: 17)).focused($focused)
                    .onChange(of: model.search) { model.commandIndex = 0 }
                    .accessibilityIdentifier("command-search")
                KeyHint("esc")
            }.padding(18)
            Divider()
            if commands.isEmpty {
                Text("No commands found. Try “folder” or “settings”.").foregroundStyle(.secondary).padding(26)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(commands.enumerated()), id: \.offset) { index, item in
                                Button { model.runCommand(index) } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: item.symbol).frame(width: 20).foregroundStyle(Color.pine)
                                        Text(item.title).lineLimit(1)
                                        Text(item.detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        if !item.shortcut.isEmpty { KeyHint(item.shortcut) }
                                    }.padding(.horizontal, 10).frame(height: 36).contentShape(.rect)
                                        .background(index == model.commandIndex ? Color.pine.opacity(0.12) : .clear,
                                                    in: .rect(cornerRadius: 7))
                                }.buttonStyle(.plain).id(index)
                            }
                        }.padding(8)
                    }.frame(height: CGFloat(min(7, commands.count) * 38 + 16))
                        .onChange(of: model.commandIndex) { proxy.scrollTo(model.commandIndex) }
                        .onChange(of: model.search) { proxy.scrollTo(0, anchor: .top) }
                }
            }
            Divider()
            HStack { Text("↑ ↓   Navigate"); Spacer(); Text("↩   Run command") }
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 18).padding(.vertical, 11)
        }.frame(width: 535).background(Color.canvas, in: .rect(cornerRadius: 16))
            .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
            .onAppear { focused = true }
    }
}
