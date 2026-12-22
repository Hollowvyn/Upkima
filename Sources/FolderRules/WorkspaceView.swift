import SwiftUI

struct WorkspaceView: View {
    @Bindable var model: Workspace

    var body: some View {
        ZStack(alignment: .top) {
            HStack(spacing: 0) {
                Sidebar(model: model).frame(width: 222)
                Divider()
                WorkspaceDetail(model: model)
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
        .sheet(isPresented: Binding(
            get: { model.sheet == nil && !model.appUpdates.runningPrompt.isEmpty },
            set: { if !$0 && !model.appUpdates.runningPrompt.isEmpty { model.appUpdates.cancelPrompt() } }
        )) {
            RunningAppsSheet(model: model.appUpdates)
        }
    }
}

private struct WorkspaceDetail: View {
    let model: Workspace

    var body: some View {
        VStack(spacing: 0) {
            if let failure = model.failure {
                EmptyPane(symbol: "lock.trianglebadge.exclamationmark", title: "Couldn’t open local data", message: failure) {
                    Button("Try Again", action: retry).buttonStyle(ActionStyle())
                }
            } else {
                switch model.destination {
                case .settings:
                    SettingsView(model: model)
                case .appUpdates:
                    AppUpdatesView(model: model.appUpdates, showSettings: model.showSettings)
                case .folder:
                    if let folder = model.folder {
                        FolderView(model: model, folder: folder)
                    } else if model.work == nil {
                        WelcomePane(chooseFolder: model.chooseFolder)
                    } else {
                        Spacer()
                    }
                }
                if let notice = model.notice {
                    Banner(notice: notice) { model.notice = nil }
                        .padding(.horizontal, 26).padding(.vertical, 12)
                }
            }
            if let work = model.work {
                WorkStatus(model: model, work: work)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.canvas)
    }

    private func retry() {
        Task { await model.open() }
    }
}

private struct WorkStatus: View {
    let model: Workspace
    let work: String

    var body: some View {
        HStack {
            ProgressView().controlSize(.small)
            Text(model.progress ?? work).foregroundStyle(.secondary)
            Spacer()
        }.padding(16)
    }
}

private struct WelcomePane: View {
    let chooseFolder: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            EmptyPane(symbol: nil, title: "Give your files a home",
                      message: "Choose a folder, then set rules for where files go. Preview every move before you turn on watching.") {
                Button(action: chooseFolder) { Label("Choose Folder…", systemImage: "folder.badge.plus") }
                    .buttonStyle(ActionStyle())
            }
            Spacer(minLength: 0)
            Label("Only file names and metadata are checked.", systemImage: "lock")
                .font(.callout).foregroundStyle(.secondary).padding(.bottom, 26)
        }
    }
}
