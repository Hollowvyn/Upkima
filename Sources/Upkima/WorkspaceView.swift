import SharedUI
import FolderFeatures
import AppUpdatesFeature
import AppCleanerFeature
import SwiftUI

private enum Modal: Identifiable {
    case folder(UUID, Sheet, FolderScreen)
    case approval(UUID)
    var id: UUID {
        switch self {
        case .folder(let id, _, _), .approval(let id): id
        }
    }
}

struct WorkspaceView: View {
    let model: AppSession

    private var presentation: Binding<Modal?> {
        let sheetID = model.presentedSheet?.id
        let approvalID = model.appUpdates.quitApproval?.id
        return Binding(get: {
            if let sheet = model.presentedSheet, let folder = model.folder {
                return .folder(sheet.id, sheet.value, model.screen(for: folder))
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
            case .folder(_, .editor(let rule), let screen): RuleEditor(model: screen, original: rule)
            case .folder(_, .restore(let backup), let screen): ImportSheet(model: screen, backup: backup)
            case .folder(let id, .copyRules(let source, let ruleID), _):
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
            Label("Only file names and metadata are checked.", systemImage: "lock")
                .font(.callout).foregroundStyle(.secondary).padding(.bottom, 26)
        }
    }
}
