import FolderFeatures
import AppCleanerFeature
import AppKit
import RuleCore

struct Command: Identifiable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    let shortcut: String
    let action: @MainActor () -> Void

    init(_ title: String, _ symbol: String, _ shortcut: String = "", detail: String = "",
         id: String? = nil, perform: @escaping @MainActor () -> Void) {
        self.id = id ?? title
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.shortcut = shortcut
        action = perform
    }
}

extension AppSession {
    var commands: [Command] { matchingCommands(in: commandChoices) }

    func matchingCommands(in choices: [Command]) -> [Command] {
        let query = search
        guard !query.isEmpty else { return choices }
        return choices.filter { ($0.title + " " + $0.detail).localizedCaseInsensitiveContains(query) }
    }

    var commandChoices: [Command] {
        var result: [Command] = []
        if destination == .folder, let folder {
            let title = folder.title
            let id = folder.id
            if canPreview {
                result.append(Command("Preview matches", "eye", "⌘R", detail: title) { self.preview() })
                if page == .preview, let review, !review.showUnmatched, review.selectedCount > 0 {
                    result.append(Command("Move \(review.selectedCount) selected", "folder", "⌘↩") { self.applySelection() })
                }
            }
            if canWatch {
                let watching = active.contains(id)
                result.append(Command(watching ? "Pause watching" : "Watch new arrivals",
                                      watching ? "pause.circle" : "play.circle", detail: title) {
                    if watching { self.toggleWatch() }
                    else { self.toggleWatch(includingExisting: false) }
                })
                if !watching || folder.includeExisting != true {
                    result.append(Command("Auto-move existing and new files", "bolt.fill", detail: title) {
                        self.toggleWatch(includingExisting: true)
                    })
                }
            }
            let batch = latestBatch
            if let latest = batch.first {
                let detail = batch.count == 1 ? latest.source : "\(batch.count) files"
                result.append(Command("Undo last move", "arrow.uturn.backward", "⌘Z", detail: detail,
                                      id: "undo-\(latest.id)") {
                    self.undoLast()
                })
            }
            result += [
                Command("New rule", "plus", "⌘N", detail: title) { self.newRule() },
                Command("Show rules", "list.bullet", "⌘1") { self.select(id) },
                Command("Show activity", "clock", "⌘3") { self.select(id, page: .activity) },
                Command("Import rules", "square.and.arrow.down", detail: title) { self.importRules() }
            ]
            if !folder.rules.isEmpty {
                result.append(Command("Copy rules to folder", "doc.on.doc", detail: title) {
                    self.beginRuleCopy(nil)
                })
            }
            for template in RuleTemplate.allCases {
                let suffix = template == .cleanup ? "Cleanup" : "Template"
                result.append(Command(template.title, template.symbol, detail: suffix) {
                    self.startTemplate(template)
                })
            }
            for rule in folder.rules {
                result.append(Command("Edit \(rule.name)", "pencil", detail: rule.destinationLabel, id: "rule-\(rule.id)") {
                    self.editRule(rule, in: id)
                })
            }
        }
        result += [
            Command("New folder group", "folder.badge.plus") { self.editGroup() },
            Command("Add folder", "folder.badge.plus", "⌘O") { self.chooseFolder() },
            Command("App Updates", "arrow.triangle.2.circlepath") { self.showAppUpdates() },
            Command("App Cleaner", "sparkles.rectangle.stack") { self.showAppCleaner() },
            Command("Widgets & Plug-ins", "puzzlepiece.extension") { self.showAppComponents() },
            Command("Duplicates", "square.on.square") { self.showDuplicates() },
            Command("App Health", "stethoscope") { self.showAppHealth() },
            Command("Settings", "gearshape", "⌘,") { self.showSettings() },
            Command("Export configuration", "square.and.arrow.up") { self.export(diagnostics: false) },
            Command("Export diagnostics", "stethoscope") { self.export(diagnostics: true) }
        ]
        if appCleaner.archiveSectionAvailable {
            result.append(Command("Existing Archives", "archivebox") { self.showBackups() })
        }
        if !appCleaner.smartDeleteProposals.isEmpty {
            result.append(Command("Review Leftovers", "trash") { self.showSmartDelete() })
        }
        for (index, group) in config.sidebarGroups.enumerated() {
            let key = "group-\(group.id)"
            result.append(Command("Edit group \(group.name)", "pencil", id: "\(key)-edit") {
                self.editGroup(group)
            })
            let toggle = group.collapsed ? "Expand" : "Collapse"
            result.append(Command("\(toggle) group \(group.name)", "sidebar.left", id: "\(key)-toggle") {
                self.changeGroup(group, .toggle)
            })
            if index > 0 {
                result.append(Command("Move group \(group.name) up", "arrow.up", id: "\(key)-up") {
                    self.changeGroup(group, .up)
                })
            }
            if index + 1 < config.sidebarGroups.count {
                result.append(Command("Move group \(group.name) down", "arrow.down", id: "\(key)-down") {
                    self.changeGroup(group, .down)
                })
            }
            result.append(Command("Ungroup \(group.name)", "folder", id: "\(key)-ungroup") {
                self.changeGroup(group, .ungroup)
            })
        }
        for item in config.folders {
            let id = item.id
            result.append(Command("Open \(item.title)", "folder", detail: item.path, id: "folder-\(id)") { self.openFolder(id) })
        }
        return result
    }

    func palette() {
        guard !busy, !hasPresentation else { return }
        search = ""
        showCommands = true
    }

    func closePalette() { showCommands = false }

    func searchCommands(_ query: String) {
        guard showCommands else { return }
        search = query
    }

    func highlightFirst(_ id: Command.ID) {
        guard showCommands, selectedCommandID == nil, commands.first?.id == id else { return }
        selectedCommandID = id
    }

    func moveCommandSelection(by step: Int) {
        let matches = commands
        guard !matches.isEmpty else { return }
        let current = matches.firstIndex { $0.id == selectedCommandID } ?? 0
        let next = min(max(0, current + step), matches.count - 1)
        selectedCommandID = matches[next].id
    }

    func runCommand(id: Command.ID? = nil) {
        guard showCommands, !busy, !hasPresentation else { return }
        let matches = commands
        guard let target = id ?? selectedCommandID ?? matches.first?.id,
              let command = matches.first(where: { $0.id == target }) else { return }
        showCommands = false
        command.action()
    }

    /// Called only for key-down events delivered to our own command window.
    func handle(_ event: NSEvent) -> Bool {
        guard !hasPresentation else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if showCommands {
            switch event.keyCode {
            case 53: showCommands = false
            case 125: moveCommandSelection(by: 1)
            case 126: moveCommandSelection(by: -1)
            case 36, 76: if !event.isARepeat { runCommand() }
            default:
                if flags == .command && event.charactersIgnoringModifiers == "k" { showCommands = false }
                else { return false }
            }
            return true
        }
        guard flags == .command, !busy, !event.isARepeat else { return false }
        switch event.charactersIgnoringModifiers {
        case "z" where destination == .folder && !(NSApp.keyWindow?.firstResponder is NSTextView): undoLast()
        case "k": palette()
        case "o": chooseFolder()
        case "n" where destination == .folder: newRule()
        case "r" where destination == .appUpdates:
            if !appUpdates.isBusy { appUpdates.send(.checkNow) }
        case "r" where destination == .appCleaner:
            if appCleaner.mode == .leftovers { refreshSmartDelete() }
            else if appCleaner.mode == .components { refreshComponents() }
            else if appCleaner.mode == .duplicates { refreshDuplicates() }
            else if appCleaner.mode == .backups { refreshBackups() }
            else if appCleaner.mode == .health { refreshHealth() }
            else { refreshAppCleaner() }
        case "r" where destination == .folder: preview()
        case "\r", "\u{3}":
            switch destination {
            case .appCleaner:
                guard !appCleaner.isBusy else { return true }
                if appCleaner.mode == .components {
                    if appCleaner.componentReview != nil {
                        if appCleaner.canSubmit { prepareComponentRemoval() }
                    } else if let component = appCleaner.selectedComponent, appCleaner.visibleComponents.contains(where: { $0.id == component.id }) {
                        beginComponentReview(component)
                    }
                } else if appCleaner.mode == .duplicates {
                    if appCleaner.review?.intent == .duplicate && appCleaner.canSubmit { sendCleanerAction(.prepareRemoval) }
                } else if appCleaner.mode == .backups || appCleaner.mode == .health {
                    return false
                } else if appCleaner.review != nil && ((appCleaner.mode == .applications && appCleaner.smartDeleteReview == nil && appCleaner.review?.intent != .duplicate) ||
                    (appCleaner.mode == .leftovers && appCleaner.smartDeleteReview != nil)) {
                    if appCleaner.canSubmit { sendCleanerAction(.prepareRemoval) }
                } else if appCleaner.mode == .applications, let app = appCleaner.selectedApp, appCleaner.visibleApps.contains(where: { $0.id == app.id }) {
                    beginCleanerReview(app)
                } else if appCleaner.mode == .leftovers, appCleaner.smartDeleteProposals.count == 1,
                          let proposal = appCleaner.smartDeleteProposals.first {
                    beginSmartDeleteReview(proposal)
                }
            case .folder: applySelection()
            default: return false
            }
        case ",": showSettings()
        case "1": select(selection)
        case "2": select(selection, page: .preview)
        case "3": select(selection, page: .activity)
        default: return false
        }
        return true
    }
}
