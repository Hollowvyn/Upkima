import Foundation
import FolderFeatures
import MacFileSystem
import RuleApplication
import RuleCore

extension AppSession {
    func add(_ url: URL) {
        guard !busy else { return }
        var new: WatchedFolder
        do {
            let path = try url.resolvedDirectoryPath()
            guard path != "/", path.rangeOfCharacter(from: .controlCharacters) == nil,
                  path != directory.path, !path.hasPrefix(directory.path + "/") else {
                tell("Choose a specific folder outside the app’s data directory.", error: true)
                return
            }
            new = try .selected(path: path)
        } catch { fail(error); return }
        let path = new.path
        for (index, old) in config.folders.enumerated() {
            if old.path == path {
                select(old.id)
                guard !old.hasSameSelection(as: new) else { return }
                guard confirm("Use the replacement folder?", "This is a different folder at the same path. Keep your existing rules and start paused.", "Use Folder") else { return }
                var replacement = config
                new.id = old.id
                new.rules = old.rules
                replacement.folders[index] = new
                if save(replacement) {
                    runtime?.stop(old.id)
                    review = nil
                    tell("Folder updated. Preview your rules before starting the watcher.")
                }
                return
            }
            if path.hasPrefix(old.path + "/") || old.path.hasPrefix(path + "/") {
                tell("That folder overlaps \(old.title). Choose a separate folder so a file only runs once.", error: true)
                return
            }
        }
        var next = config
        next.folders.append(new)
        if save(next) { select(new.id) }
    }

    func removeFolder() {
        guard !busy, let folder,
              confirm("Remove \(folder.title)?", "This stops watching and removes its rules. Your files stay where they are. Activity stays in local history until cleared.", "Remove")
        else { return }
        var next = config
        next.folders.removeAll { $0.id == folder.id }
        if save(next) {
            runtime?.stop(folder.id)
            select(next.folders.first?.id)
        }
    }

    @discardableResult
    func changeRules(_ mutate: (inout [Rule]) -> Void) -> Bool {
        guard !busy, let index = config.folders.firstIndex(where: { $0.id == selection }) else { return false }
        var next = config
        mutate(&next.folders[index].rules)
        let edited = next.folders[index]
        let stop = !edited.rules.contains { $0.enabled && $0.ignore != true }
        if !stop && active.contains(edited.id) && edited.rules != config.folders[index].rules,
           !approveAutomaticTrash(edited) {
            tell("No changes saved. Pause automatic moves to edit and preview the rules first.", error: true)
            return false
        }
        if stop { next.folders[index].watching = false }
        guard save(next) else { return false }
        runtime?.didSave(next.folders[index])
        review = nil
        if page != .rules { router.select(edited.id) }
        notice = nil
        return true
    }

    func toggleWatch(includingExisting: Bool? = nil, approved: WatchedFolder? = nil) {
        guard !busy, canWatch, let folder, let runtime,
              let index = config.folders.firstIndex(where: { $0.id == folder.id }) else { return }
        if active.contains(folder.id), includingExisting == nil {
            var next = config
            next.folders[index].watching = false
            if save(next) { runtime.stop(folder.id); tell("Watching paused. Manual previews still work.") }
            return
        }
        var selected = folder
        if let includingExisting { selected.includeExisting = includingExisting }
        selected.watching = true
        guard approved == selected || approveAutomaticTrash(selected) else { return }
        let savedRule = approved != nil
        work = "Starting automatic moves…"
        Task {
            defer { completed() }
            do {
                try await runtime.start(selected, activating: true)
                guard self.runtime === runtime, config.folders.indices.contains(index), config.folders[index] == folder else {
                    runtime.stop(folder.id)
                    return
                }
                var next = config
                next.folders[index] = selected
                guard save(next) else {
                    runtime.failed(folder.id, message: savedRule
                        ? "Rule saved. Watching stayed paused because the watch setting could not be saved."
                        : "Couldn’t save the watch setting. Watching stopped.")
                    return
                }
                tell(selected.includeExisting == true
                     ? "Checking existing files. New matches will also move automatically."
                     : "New matches move automatically, including arrivals while quit. Pause to skip catch-up.")
            } catch {
                let prefix = savedRule ? "Rule saved. Watching stayed paused. " : ""
                runtime.failed(folder.id, message: prefix + error.localizedDescription)
            }
        }
    }
}
