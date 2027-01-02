import RuleCore
import SharedUI
import FolderFeatures
import AppUpdatesFeature
import AppCleanerFeature
import SwiftUI

private enum Modal: Identifiable {
    case editor(UUID, Rule?, FolderScreen)
    case restore(UUID, Backup, FolderScreen)
    case copy(UUID, WatchedFolder, UUID?)
    case group(UUID, FolderGroup?)
    case approval(UUID)
    var id: UUID {
        switch self {
        case .editor(let id, _, _), .restore(let id, _, _), .copy(let id, _, _),
             .group(let id, _), .approval(let id): id
        }
    }
}

struct WorkspaceView: View {
    let model: AppSession

    private var presentation: Binding<Modal?> {
        let sheetID = model.presentedSheet?.id
        let approvalID = model.appUpdates.quitApproval?.id
        return Binding(get: {
            if let sheet = model.presentedSheet {
                switch sheet.value {
                case .editor(let rule):
                    return model.folder.map { .editor(sheet.id, rule, model.screen(for: $0)) }
                case .restore(let backup):
                    return model.folder.map { .restore(sheet.id, backup, model.screen(for: $0)) }
                case .copyRules(let source, let initial): return .copy(sheet.id, source, initial)
                case .group(let group): return .group(sheet.id, group)
                }
            }
            if let request = model.appUpdates.quitApproval { return .approval(request.id) }
            return nil
        }, set: { value in
            guard value == nil else { return }
            if let sheetID { model.dismissSheet(sheetID) }
            else if let approvalID { model.appUpdates.send(.cancelPrompt(approvalID)) }
        })
    }

    var body: some View {
        ZStack(alignment: .top) {
            HStack(spacing: 0) {
                Sidebar(model: model).frame(width: 222)
                Divider()
                WorkspaceDetail(model: model)
            }.disabled(model.work != nil || model.showCommands)
            if model.showCommands {
                Color.black.opacity(0.22).onTapGesture { model.closePalette() }
                Palette(model: model).padding(.top, 64)
            }
        }
        .background(Color.rail)
        .ignoresSafeArea()
        .tint(.pine)
        .sheet(item: presentation, onDismiss: model.sheetClosed) { modal in
            switch modal {
            case .editor(_, let rule, let screen): RuleEditor(model: screen, original: rule)
            case .restore(_, let backup, let screen): ImportSheet(model: screen, backup: backup)
            case .group(let id, let group):
                GroupEditor(config: model.config, original: group, selection: model.destination == .folder ? model.selection : nil) { draft in
                    try model.saveGroup(draft, presentation: id)
                }
            case .copy(let id, let source, let ruleID):
                CopyRulesSheet(source: source, initial: ruleID,
                               destinations: model.config.folders.filter { $0.id != source.id }) { ids, target in
                    try model.copyRules(ids, to: target, presentation: id)
                }
            case .approval: RunningAppsSheet(model: model.appUpdates)
            }
        }
    }
}

private struct WorkspaceDetail: View {
    let model: AppSession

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
                    AppUpdatesView(model: model.appUpdates, showSettings: model.showSettings,
                                   applicationOperationsAvailable: !model.appCleaner.isMutating && !model.appCleaner.hasPendingApplicationOperation)
                case .appCleaner:
                    AppCleanerView(model: model.appCleaner, icon: model.cleanerIcon, send: model.sendCleanerAction)
                case .folder:
                    if let folder = model.folder {
                        FolderView(model: model.screen(for: folder))
                    } else if model.work == nil {
                        WelcomePane(chooseFolder: model.chooseFolder)
                    } else {
                        Spacer()
                    }
                }
                if let notice = model.notice {
                    Banner(notice: notice) { model.dismissNotice() }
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
    let model: AppSession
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
            Label("Rules check metadata by default. Reading text requires approval.", systemImage: "lock")
                .font(.callout).foregroundStyle(.secondary).padding(.bottom, 26)
        }
    }
}
