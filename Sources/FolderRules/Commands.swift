import AppKit
import RuleCore

struct Command: Identifiable {
    var id: String { title + detail }
    let title: String
    let detail: String
    let symbol: String
    let shortcut: String
    let action: @MainActor () -> Void

    init(_ title: String, _ symbol: String, _ shortcut: String = "", detail: String = "",
         perform: @escaping @MainActor () -> Void) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.shortcut = shortcut
        action = perform
    }
}

extension Workspace {
    var commands: [Command] {
        var result: [Command] = []
        if let folder {
            if canPreview {
                result.append(Command("Preview matches", "eye", "⌘R", detail: folder.title) { self.preview() })
                if page == .preview && !showUnmatched && !settings && !selectedPlans.isEmpty {
                    result.append(Command("Move \(selectedPlans.count) selected", "folder", "⌘↩") { self.applySelection() })
                }
            }
            if canWatch {
                let watching = active.contains(folder.id)
                result.append(Command(watching ? "Pause watching" : "Watch new arrivals",
                                      watching ? "pause.circle" : "play.circle", detail: folder.title) {
                    if watching { self.toggleWatch() }
                    else { self.toggleWatch(includingExisting: false) }
                })
                if !watching || folder.includeExisting != true {
                    result.append(Command("Auto-move existing and new files", "bolt.fill", detail: folder.title) {
                        self.toggleWatch(includingExisting: true)
                    })
                }
            }
            if !latestBatch.isEmpty {
                result.append(Command("Undo last move", "arrow.uturn.backward", "⌘Z",
                                      detail: latestBatch.count == 1 ? latestBatch[0].source : "\(latestBatch.count) files") {
                    self.undoLast()
                })
            }
            result += [
                Command("New rule", "plus", "⌘N", detail: folder.title) { self.newRule() },
                Command("Show rules", "list.bullet", "⌘1") { self.select(folder.id) },
                Command("Show activity", "clock", "⌘3") { self.select(folder.id, page: .activity) },
                Command("Import rules", "square.and.arrow.down", detail: folder.title) { self.importRules() }
            ]
            for template in RuleTemplate.allCases {
                let suffix = template == .cleanup ? "Cleanup" : "Template"
                result.append(Command(template.title, template.symbol, detail: suffix) {
                    self.startTemplate(template)
                })
            }
            for rule in folder.rules {
                result.append(Command("Edit \(rule.name)", "pencil", detail: rule.destinationLabel) {
                    self.settings = false
                    self.sheet = .editor(rule)
                })
            }
        }
        result += [
            Command("Add folder", "folder.badge.plus", "⌘O") { self.chooseFolder() },
            Command("Settings", "gearshape", "⌘,") { self.showSettings() },
            Command("Export configuration", "square.and.arrow.up") { self.export(diagnostics: false) },
            Command("Export diagnostics", "stethoscope") { self.export(diagnostics: true) }
        ]
        for item in config.folders {
            result.append(Command("Open \(item.title)", "folder", detail: item.path) { self.select(item.id) })
        }
        return result.filter { search.isEmpty || ($0.title + " " + $0.detail).localizedCaseInsensitiveContains(search) }
    }

    func newRule() {
        guard !busy, folder != nil else { return }
        settings = false
        sheet = .editor(nil)
    }

    func palette() {
        guard !busy, sheet == nil else { return }
        search = ""
        commandIndex = 0
        showCommands = true
    }

    func runCommand(_ index: Int) {
        let matches = commands
        guard matches.indices.contains(index), !busy else { return }
        showCommands = false
        matches[index].action()
    }

    /// Called only for key-down events delivered to our own command window.
    func handle(_ event: NSEvent) -> Bool {
        guard sheet == nil else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if showCommands {
            switch event.keyCode {
            case 53: showCommands = false
            case 125: commandIndex = min(commandIndex + 1, max(0, commands.count - 1))
            case 126: commandIndex = max(0, commandIndex - 1)
            case 36, 76: if !event.isARepeat { runCommand(commandIndex) }
            default:
                if flags == .command && event.charactersIgnoringModifiers == "k" { showCommands = false }
                else { return false }
            }
            return true
        }
        guard flags == .command, !busy, !event.isARepeat else { return false }
        switch event.charactersIgnoringModifiers {
        case "z" where !settings && !(NSApp.keyWindow?.firstResponder is NSTextView): undoLast()
        case "k": palette()
        case "o": chooseFolder()
        case "n": newRule()
        case "r": preview()
        case "\r", "\u{3}": applySelection()
        case ",": showSettings()
        case "1": select(selection)
        case "2": select(selection, page: .preview)
        case "3": select(selection, page: .activity)
        default: return false
        }
        return true
    }
}
