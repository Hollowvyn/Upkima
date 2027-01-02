import RuleApplication
import AppKit
import RuleCore
import ServiceManagement
import UniformTypeIdentifiers

extension NSOpenPanel {
    static func chooseDirectory(prompt: String, message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }
}

extension URL {
    func resolvedDirectoryPath() throws -> String {
        guard let path = realpath(self.path, nil) else {
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSLocalizedDescriptionKey: "Couldn’t open that folder. Check access and try again."
            ])
        }
        defer { free(path) }
        return String(cString: path)
    }
}

extension AppSession {
    func confirm(_ title: String, _ reason: String, _ action: String) -> Bool {
        let dialog = NSAlert()
        dialog.messageText = title
        dialog.informativeText = reason
        dialog.addButton(withTitle: action)
        dialog.addButton(withTitle: "Cancel")
        return dialog.runModal() == .alertFirstButtonReturn
    }

    func approveAutomaticTrash(_ folder: WatchedFolder) -> Bool {
        let rules = folder.rules.filter { $0.enabled && $0.trash == true }
        let archiveDays = folder.archiveRetentionDays
        guard !rules.isEmpty || archiveDays != nil else { return true }
        let scope = folder.includeExisting == true ? "existing and new files" : "new arrivals"
        let list = rules.prefix(5).map(\.name).joined(separator: ", ")
        let more = rules.count > 5 ? " and \(rules.count - 5) more" : ""
        var details: [String] = []
        if !rules.isEmpty {
            details.append("These rules can send \(scope) to macOS Trash without another prompt, including as files age.\n\n\(list)\(more)")
        }
        if let archiveDays {
            details.append("Tracked, unchanged dated archive transfers can move to macOS Trash after \(archiveDays) days in the archive.")
        }
        return approveTrash("Allow automatic moves to Trash in \(folder.title)?",
            details.joined(separator: "\n\n"),
            "Allow Automatic Trash")
    }

    func approveTrash(_ title: String, _ detail: String, _ action: String) -> Bool {
        // A debug UI test must never grant permission to use the real Trash.
        guard !testing else { return false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail + "\n\nUpkima never empties Trash. Undo needs the original item to remain there. macOS or another app may empty it."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: action)
        return alert.runModal() == .alertSecondButtonReturn
    }

    func chooseFolder() {
        guard !busy else { return }
        let message = "Upkima checks names and metadata and moves matches to destinations you choose. Watching starts paused. Reading local text requires separate approval for each rule."
        if let url = NSOpenPanel.chooseDirectory(prompt: "Add Folder", message: message) { add(url) }
    }

    func chooseProtectedDirectory() {
        guard canChangeProtectedDirectories else { return }
        let message = "Folder rules and application cleanup cannot move or remove files in protected directories."
        if let url = NSOpenPanel.chooseDirectory(prompt: "Protect Folder", message: message) {
            addProtectedDirectory(url)
        }
    }

    @discardableResult
    func addProtectedDirectory(_ url: URL) -> Bool {
        guard canChangeProtectedDirectories else { return false }
        do {
            let path = try url.resolvedDirectoryPath()
            // Only the chosen directory is stored; this does not grant any
            // additional permission to scan or read its files.
            guard !config.protectedDirectoryPaths.contains(path) else { return true }
            var next = config
            next.protectedDirectoryPaths = (next.protectedDirectoryPaths + [path]).sorted()
            guard save(next) else { return false }
            review = nil
            tell("Protected \(URL(fileURLWithPath: path).lastPathComponent).")
            return true
        } catch { fail(error); return false }
    }

    func removeProtectedDirectory(_ path: String) {
        guard canChangeProtectedDirectories, config.protectedDirectoryPaths.contains(path),
              confirm("Remove folder protection?",
                      "Enabled rules and application cleanup may be able to move files in this folder again.", "Remove Protection") else { return }
        var next = config
        next.protectedDirectoryPaths.removeAll { $0 == path }
        if save(next) {
            review = nil
            tell("Folder protection removed. Review any rules targeting this location.")
        }
    }

    func requestFileSettings() {
        guard confirm("Review file access?", "If macOS denied access, allow Upkima to list and move files in the selected folder under Privacy & Security → Files & Folders. Then try again. Full Disk Access isn’t required.", "Open System Settings") else { return }
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"),
              NSWorkspace.shared.open(url) else {
            tell("Open Privacy & Security → Files & Folders in System Settings, then try again.", error: true)
            return
        }
    }

    func setLogin(_ value: Bool) {
        guard !testing else { return }
        do {
            if value { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            tell("Couldn’t change login settings. Run the bundled app from a stable location and try again. \(error.localizedDescription)", error: true)
        }
        login = SMAppService.mainApp.status
    }

    func requestLoginSettings() {
        if confirm("Allow launch at login?", "Allow Upkima under Login Items so it can watch your enabled folders after you sign in.", "Open System Settings") {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    func setUpdates(_ value: Bool) {
        guard !testing else { return }
        var next = config
        next.checkUpdates = value
        if save(next) {
            if value { updates.check() } else { updates.stop() }
        }
    }

    func export(diagnostics: Bool) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(AppBuild.name) \(diagnostics ? "Diagnostics" : "Backup").json"
        panel.message = diagnostics
            ? "Includes versions, counts, scan timings and service status only. No names, paths, file contents or activity entries."
            : "This plain JSON includes folder paths, rules and preferences. Save it somewhere private outside a watched folder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data: Data
            if diagnostics {
                var info: [String: Any] = [
                    "version": Updates.version, "macOS": ProcessInfo.processInfo.operatingSystemVersionString,
                    "folders": config.folders.count, "watching": active.count,
                    "watchIssues": issues.count, "rules": config.folders.reduce(0) { $0 + $1.rules.count },
                    "historyCount": history.count, "failedActions": history.filter { $0.error != nil }.count,
                    "hotkeyRegistered": hotkeyWorks, "loginItemStatus": login.rawValue,
                    "checksEnabled": config.checkUpdates
                ]
                info["watchHealth"] = WatchHealth.diagnostics(config.folders.compactMap { runtime?.health($0.id) })
                data = try JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys])
            } else { data = try Backup(config, wholeConfiguration: true).encoded() }
            try data.write(to: url, options: .atomic)
            tell("Saved \(url.lastPathComponent).")
        } catch { fail(error) }
    }

    func importRules() {
        guard folder != nil else { tell("Choose a destination folder first.", error: true); return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "Select a Upkima backup. You’ll choose which rules to add to \(folder?.title ?? ""). Imported rules start off."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw Backup.Invalid.format }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: Backup.maximumBytes + 1) ?? Data()
            sheet = .restore(try Backup.decode(data))
        } catch { fail(error) }
    }

    func clearHistory() {
        guard confirm("Clear all activity?", "Clearing the log removes undo history for every folder. Files and rules stay in place.", "Clear Activity") else { return }
        do {
            try repository?.clearHistory()
            history = []
            tell("Activity cleared.")
        } catch { fail(error) }
    }
}
