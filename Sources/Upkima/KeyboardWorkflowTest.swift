#if DEBUG
import AppKit
import AppCleanerFeature
import InstalledApps
import AppUpdates
import AppUpdatesFeature
import FolderFeatures
import MacFileSystem
import RuleApplication
import RuleCore
import SharedUI

/// Run in a separate debug process on the macOS WindowServer. Input is delivered
/// only to this app's own window. No global event tap or Accessibility grant.
extension AppDelegate {
    private struct TestFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func runKeyboardTest() async {
        let directory = model.directory
        let files = FileManager.default
        var status: Int32 = 1
        defer {
            model.runtime?.shutdown()
            model.store = nil
            try? files.removeItem(at: directory)
            exit(status)
        }
        do {
            guard model.testing, model.failure == nil else { throw TestFailure(message: "Test store failed to open") }
            try await settle()
            try snapshot("welcome")
            if ProcessInfo.processInfo.environment["TEST_BACKUPS_ONLY"] == "1" {
                guard let fixture = model.cleanerFixtureRoot else { throw TestFailure(message: "Missing backup fixture") }
                try await AppSession.prepareCleanerFixture(fixture)
                try await checkApplicationBackups()
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_DUPLICATES_ONLY"] == "1" {
                guard let fixture = model.cleanerFixtureRoot else { throw TestFailure(message: "Missing duplicate fixture") }
                try await AppSession.prepareCleanerFixture(fixture)
                try await checkDuplicates()
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_COMPONENTS_ONLY"] == "1" {
                guard let fixture = model.cleanerFixtureRoot else { throw TestFailure(message: "Missing component fixture") }
                try await AppSession.prepareCleanerFixture(fixture)
                try await checkComponents()
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_CLEANER_ONLY"] == "1" {
                try await checkAppCleaner()
                try await checkSmartDelete()
                try await checkComponents()
                try await checkDuplicates()
                try await checkApplicationBackups()
                status = 0
                return
            }
            let folder = directory.deletingLastPathComponent().appendingPathComponent("Inbox-\(UUID())")
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: folder) }
            if ProcessInfo.processInfo.environment["TEST_CLEANUP_ONLY"] == "1" {
                try await checkCleanup(in: folder)
                try await checkProtectedApplication(in: folder)
                status = 0
                return
            }
            let inbox = folder.appendingPathComponent("Downloads")
            try files.createDirectory(at: inbox, withIntermediateDirectories: false)
            let original = inbox.appendingPathComponent("Invoice-042.pdf")
            let output = inbox.appendingPathComponent("Invoices/Filed-Invoice-042.pdf")
            let bytes = Data("Upkima test fixture".utf8)
            try bytes.write(to: original)
            try bytes.write(to: inbox.appendingPathComponent("Unrelated.txt"))
            model.add(inbox)
            try await settle()
            try snapshot("templates")
            guard model.changeRules({ rules in
                rules = [
                    Rule(name: "File invoices", extensions: ["pdf"], contains: "invoice",
                         destination: "Invoices", prefix: "Filed-"),
                    Rule(name: "Sort screenshots", extensions: ["png", "jpg"], contains: "Screenshot",
                         destination: "Screenshots")
                ]
            }) else { throw TestFailure(message: "Could not set up test folder") }
            try await settle()
            try snapshot("rules")
            model.sheet = .editor(model.folder?.rules.first)
            try await Task.sleep(for: .milliseconds(850))
            guard let draft = window?.attachedSheet else { throw TestFailure(message: "Editor did not open") }
            guard window.map({ windowShouldClose($0) }) == false else {
                throw TestFailure(message: "Closing the window could discard an editor draft")
            }
            try snapshot("live-preview", target: draft)
            try key("\u{1b}", 53, target: draft)
            try await settle()
            try key("n", 45, .command)
            try await Task.sleep(for: .milliseconds(550))
            guard let sheet = window?.attachedSheet else {
                throw TestFailure(message: "⌘N did not present the editor")
            }
            try snapshot("editor", target: sheet)
            try key("\u{1b}", 53, target: sheet)
            try await settle()
            guard model.sheet == nil else { throw TestFailure(message: "Escape did not cancel the new rule") }
            try key("k", 40, .command)
            try await settle()
            guard model.showCommands, window?.firstResponder is NSTextView else {
                throw TestFailure(message: "⌘K failed to focus the search field. First responder: \(String(describing: window?.firstResponder))")
            }
            for (letter, code) in [("p", 35), ("r", 15), ("e", 14), ("v", 9)] {
                try key(letter, UInt16(code))
            }
            try await settle()
            guard model.search == "prev", model.commands.count == 1 else {
                throw TestFailure(message: "Keyboard search did not filter commands. Query: \(model.search)")
            }
            try snapshot("commands")
            try key("\r", 36)
            try await settle()
            guard model.page == .preview, model.review?.selectedCount == 1,
                  files.fileExists(atPath: original.path), !files.fileExists(atPath: output.path),
                  model.history.isEmpty else { throw TestFailure(message: "Return did not produce a read-only preview") }
            try snapshot("preview")
            guard model.review?.unmatched.map(\.name) == ["Unrelated.txt"] else {
                throw TestFailure(message: "No explanation for the unmatched file")
            }
            model.review?.displayUnmatched(true)
            try await settle()
            try snapshot("unmatched")
            model.review?.toggleAll()
            try await closeWindow()
            show()
            try await settle()
            guard model.review?.showUnmatched == true, model.review?.selectedCount == 0 else {
                throw TestFailure(message: "Reopening the window changed the pending selection")
            }
            model.review?.toggleAll()
            try key("\r", 36, .command)
            try await settle()
            guard model.history.isEmpty, model.review?.selectedCount == 1 else {
                throw TestFailure(message: "The read-only list changed the pending batch")
            }
            model.review?.displayUnmatched(false)
            try await checkAppUpdates()
            try key("\r", 36, .command)
            try await settle()
            guard model.page == .activity, model.history.count == 1, model.history.first?.error == nil,
                  !files.fileExists(atPath: original.path), try Data(contentsOf: output) == bytes,
                  files.fileExists(atPath: inbox.appendingPathComponent("Unrelated.txt").path),
                  try model.repository?.history() == model.history
            else { throw TestFailure(message: "⌘Return failed to move and record the selected file") }
            try snapshot("activity")
            showAppUpdates()
            try await settle()
            try key("z", 6, .command)
            try await settle()
            guard model.destination == .appUpdates, model.history.first?.undoneAt == nil,
                  files.fileExists(atPath: output.path), let selectedID = model.selection
            else { throw TestFailure(message: "App Updates allowed folder undo") }
            model.openFolder(selectedID)
            try await settle()
            try key("f", 3, .command)
            try await settle()
            guard window?.firstResponder is NSTextView else { throw TestFailure(message: "⌘F failed to focus Activity") }
            try key("x", 7)
            try await settle()
            try key("z", 6, .command)
            try await settle()
            guard model.history.first?.undoneAt == nil, files.fileExists(atPath: output.path)
            else { throw TestFailure(message: "Typing in Activity should use text undo") }
            try key("\u{1b}", 53)
            try key(",", 43, .command)
            try await settle()
            guard model.destination == .settings else { throw TestFailure(message: "⌘, failed to open settings") }
            try snapshot("settings")
            model.updates.status = "Upkima 1.3.0 is available."
            model.updates.offer = .homebrew("1.3.0")
            try await settle()
            try snapshot("update-available")
            model.updates.stop()
            try key("1", 18, .command)
            try await settle()
            try await searchAndRun([("w", 13), ("a", 0), ("t", 17), ("c", 8), ("h", 4)])
            guard model.active.count == 1 else { throw TestFailure(message: "Watcher didn’t start") }
            try await closeWindow()
            let next = inbox.appendingPathComponent("Invoice-043.pdf")
            try bytes.write(to: next)
            let end = ContinuousClock.now + .seconds(12)
            while model.history.count < 2 && ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(100))
            }
            guard model.history.first?.source == next.lastPathComponent, model.history.first?.error == nil,
                  try Data(contentsOf: inbox.appendingPathComponent("Invoices/Filed-Invoice-043.pdf")) == bytes
            else { throw TestFailure(message: "New arrival didn’t move automatically") }
            guard window == nil, model.active.count == 1 else {
                throw TestFailure(message: "Automation stopped or reopened the closed window")
            }
            show()
            try await settle()
            print("PASS · closed window released SwiftUI, kept preview choices and processed a background move")
            try key("z", 6, .command)
            try await settle()
            guard model.history.first?.automatic == true, model.history.first?.undoneAt != nil,
                  try Data(contentsOf: next) == bytes, model.active.count == 1,
                  !files.fileExists(atPath: inbox.appendingPathComponent("Invoices/Filed-Invoice-043.pdf").path)
            else { throw TestFailure(message: "⌘Z did not restore the automatic move. \(model.notice?.text ?? "No feedback"). Undoable: \(model.latestBatch.count).") }
            try snapshot("undo")
            let pauseKeys: [(String, UInt16)] = [("p", 35), ("a", 0), ("u", 32), ("s", 1), ("e", 14)]
            try await searchAndRun(pauseKeys)
            guard model.active.isEmpty, try model.repository?.load().folders.first?.watching == false
            else { throw TestFailure(message: "Pause did not persist") }
            // Full mode processes a backlog and must respect the earlier undo
            // even after restarting the watcher and editing its destination.
            let archive = folder.appendingPathComponent("Archive")
            try files.createDirectory(at: archive, withIntermediateDirectories: false)
            let target = try Destination.selected(path: archive.path)
            guard model.changeRules({ rules in
                rules[0].externalDestination = target
                rules[0].destination = ""
                rules[0].prefix = ""
                rules[0].renamePattern = "Paid-{name}"
            }) else { throw TestFailure(message: "Could not choose a separate destination") }
            let batch = ["Invoice-044", "Invoice-045"]
            for stem in batch { try bytes.write(to: inbox.appendingPathComponent(stem + ".pdf")) }
            let stress = ProcessInfo.processInfo.environment["TEST_LARGE_FOLDER"] == "1"
            if stress {
                try await Task.detached {
                    for index in 0..<9_995 {
                        try Data().write(to: inbox.appending(component: "Unmatched-\(index).txt"))
                    }
                }.value
                guard try files.contentsOfDirectory(atPath: inbox.path).count == 10_000 else {
                    throw TestFailure(message: "Large test fixture incomplete")
                }
            }
            try await searchAndRun([("e", 14), ("x", 7), ("i", 34), ("s", 1), ("t", 17)])
            if stress {
                try key("k", 40, .command)
                try await settle()
                guard model.showCommands, window?.firstResponder is NSTextView else {
                    throw TestFailure(message: "Could not focus search with 10,000 entries")
                }
                try key("\u{1b}", 53)
                try await settle()
                guard !model.showCommands else { throw TestFailure(message: "Could not dismiss search") }
                print("PASS · command search while checking a 10,000-entry folder")
            }
            let deadline = ContinuousClock.now + .seconds(12)
            while model.history.count < 4 && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            try await settle()
            guard model.history.count == 4, model.latestBatch.count == 2,
                  model.folder?.includeExisting == true, try Data(contentsOf: next) == bytes
            else { throw TestFailure(message: "Full mode missed existing files or repeated an undone move") }
            for stem in batch {
                guard try Data(contentsOf: archive.appendingPathComponent("Paid-" + stem + ".pdf")) == bytes
                else { throw TestFailure(message: "The external destination or rename was incorrect") }
            }
            try snapshot("batch")
            try await searchAndRun([("u", 32), ("n", 45), ("d", 2), ("o", 31)])
            try await Task.sleep(for: .seconds(3))
            guard model.history.count == 4, model.history.filter({ $0.undoneAt != nil }).count == 3,
                  try model.repository?.history() == model.history,
                  try files.contentsOfDirectory(atPath: archive.path).isEmpty,
                  try Data(contentsOf: next) == bytes, model.active.count == 1
            else { throw TestFailure(message: "Batch undo was incomplete or automation moved a restored file") }
            for stem in batch {
                guard try Data(contentsOf: inbox.appendingPathComponent(stem + ".pdf")) == bytes
                else { throw TestFailure(message: "The original filename was not restored") }
            }
            try await searchAndRun(pauseKeys)
            print("PASS · editor → ⌘K preview → ⌘Return move → log → settings → automatic move → ⌘Z → pause → existing files → external folder → batch undo → no repeat")
            try await checkCleanup(in: folder)
            try await checkProtectedApplication(in: folder)
            try await checkAppCleaner()
            try await checkSmartDelete()
            try await checkComponents()
            try await checkDuplicates()
            try await checkApplicationBackups()
            status = 0
        } catch {
            print("FAIL · \(error.localizedDescription)")
        }
    }

    private func checkAppUpdates() async throws {
        let updates = model.appUpdates
        guard let preview = model.review, let folder = model.selection else {
            throw TestFailure(message: "Missing folder preview before reviewing apps")
        }
        try await searchAndRun([("u", 32), ("p", 35), ("d", 2), ("a", 0)])
        try key("\r", 36, .command)
        try await settle()
        guard model.destination == .appUpdates, updates.updateCount == 5, updates.selectedOffers.count == 4,
              model.history.isEmpty, model.review === preview, preview.selectedCount == 1 else {
            throw TestFailure(message: "App Updates lost the preview, moved a file or miscounted the demo")
        }
        let menu = NSMenu()
        menuNeedsUpdate(menu)
        guard menu.item(withTitle: "App Updates (5)") != nil,
              menu.item(withTitle: "Preview Downloads") == nil else {
            throw TestFailure(message: "Menu bar retained an inactive folder action or stale count")
        }
        try snapshot("app-updates")
        if ProcessInfo.processInfo.environment["TEST_SNAPSHOTS"] != nil, let window {
            let original = window.appearance
            defer { window.appearance = original }
            for (appearance, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
                window.appearance = NSAppearance(named: appearance)
                try await settle()
                try snapshot("app-updates-\(name)")
            }
        }
        updates.send(.tabChanged(true))
        try await settle()
        try snapshot("all-apps")
        try await closeWindow()
        showAppUpdates()
        try await settle()
        guard !updates.showingAll, updates.selectedOffers.count == 4 else {
            throw TestFailure(message: "Opening the update notification lost the batch")
        }

        updates.send(.install(updates.selectedOffers))
        let firstPrompt = try await quitPrompt(count: 2)
        try snapshot("app-updates-running", target: firstPrompt)
        try key("\u{1b}", 53, target: firstPrompt)
        try await settle()
        guard !updates.isBusy, updates.results.isEmpty, updates.selectedOffers.count == 4 else {
            throw TestFailure(message: "Cancel changed the approved apps")
        }
        updates.send(.install(updates.selectedOffers))
        _ = try await quitPrompt(count: 2)
        guard let approval = updates.quitApproval,
              let notion = approval.apps.first(where: { $0.name == "Notion" }),
              let discord = approval.apps.first(where: { $0.name == "Discord" }) else {
            throw TestFailure(message: "Expected only the two open demo apps")
        }
        updates.send(.confirmQuit(approval.id, [notion.id]))
        try await settle()
        guard updates.updateCount == 2, updates.results.values.filter({ $0 == .updated }).count == 3,
              case .skipped = updates.results[discord.id], updates.isRunning(discord), updates.isRunning(notion) else {
            throw TestFailure(message: "Batch did not reopen Notion, skip Discord and keep Docker for review")
        }
        try snapshot("app-updates-skipped")
        updates.send(.install([discord]))
        let retry = try await quitPrompt(count: 1)
        try key("\r", 36, target: retry)
        try await settle()
        guard updates.results[discord.id] == .updated, updates.isRunning(discord),
              updates.updateCount == 1, model.canQuit else {
            throw TestFailure(message: "Individual Quit & Update did not verify and reopen Discord")
        }
        model.openFolder(folder)
        try await settle()
        guard model.destination == .folder, model.page == .preview, model.review === preview else {
            throw TestFailure(message: "Returning to the folder lost the selected preview")
        }
        print("PASS · App Updates → menu count → reopen → cancel → selective quit → skipped retry → preview")
    }

    private func quitPrompt(count: Int) async throws -> NSWindow {
        let deadline = ContinuousClock.now + .seconds(4)
        while window?.attachedSheet?.isKeyWindow != true && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let prompt = window?.attachedSheet, model.appUpdates.quitApproval?.apps.count == count, !model.canQuit else {
            throw TestFailure(message: "Expected a quit prompt for \(count) apps and a protected batch")
        }
        try await Task.sleep(for: .milliseconds(300))
        return prompt
    }

    private func checkCleanup(in root: URL) async throws {
        let manager = FileManager.default
        let scratch = root.appending(component: "Scratch")
        try manager.createDirectory(at: scratch, withIntermediateDirectories: false)
        let names = ["Draft.txt", "Keep-Contract.pdf", "Today.txt"]
        for (index, name) in names.enumerated() {
            let url = scratch.appending(component: name)
            try Data("Temporary test".utf8).write(to: url)
            if index != 2 {
                try manager.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -40 * 86_400)],
                                          ofItemAtPath: url.path)
            }
        }
        model.add(scratch)
        try await settle()
        // Save editable drafts through the keyboard, starting with an exception.
        for word in [[("p", 35), ("r", 15), ("o", 31), ("t", 17)],
                     [("c", 8), ("l", 37), ("e", 14), ("a", 0), ("n", 45), ("u", 32), ("p", 35)]] {
            try key("k", 40, .command)
            try await settle()
            for (character, code) in word { try key(character, UInt16(code)) }
            try await settle()
            guard model.commands.count == 1 else { throw TestFailure(message: "Missing template for \(model.search)") }
            try key("\r", 36)
            try await Task.sleep(for: .milliseconds(850))
            guard let draft = window?.attachedSheet else { throw TestFailure(message: "Template didn't open") }
            try snapshot(word.count == 4 ? "protect" : "cleanup", target: draft)
            try key("\r", 36, target: draft)
            try await Task.sleep(for: .milliseconds(600))
            if window?.attachedSheet != nil {
                try snapshot("sheet-after-return", target: draft)
                throw TestFailure(message: "Return did not save the \(word.count)-key template. \(model.notice?.text ?? "")")
            }
            try await settle()
        }
        guard model.folder?.rules.count == 2, model.folder?.rules.first?.ignore == true,
              model.active.isEmpty, model.activityModel.rows.isEmpty else {
            throw TestFailure(message: "A template started watching before approval or failed to save")
        }
        try snapshot("cleanup-rules")
        var bin = model.folder?.rules.last ?? RuleTemplate.cleanup.draft(existing: [])
        bin.name = "Trash old files"
        bin.trash = true
        bin.destination = ""
        model.sheet = .editor(bin)
        try await Task.sleep(for: .milliseconds(800))
        guard let draft = window?.attachedSheet else { throw TestFailure(message: "Trash editor didn't open") }
        try snapshot("trash", target: draft)
        try key("\u{1b}", 53, target: draft)
        try await settle()
        guard model.folder?.rules.count == 2 else { throw TestFailure(message: "Cancel changed rules") }
        try await searchAndRun([("e", 14), ("x", 7), ("i", 34), ("s", 1), ("t", 17)])
        let deadline = ContinuousClock.now + .seconds(12)
        while model.activityModel.rows.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        try await settle()
        guard model.activityModel.rows.count == 1, model.activityModel.rows.first?.source == "Draft.txt",
              manager.fileExists(atPath: scratch.appending(path: "Archive/Draft.txt").path),
              names.dropFirst().allSatisfy({ manager.fileExists(atPath: scratch.appending(component: $0).path) })
        else { throw TestFailure(message: "Self-cleaning didn't respect age and protection") }
        try key("z", 6, .command)
        try await settle()
        guard model.activityModel.rows.first?.undoneAt != nil, manager.fileExists(atPath: scratch.appending(component: names[0]).path)
        else { throw TestFailure(message: "Could not reverse cleanup") }
        model.toggleWatch()
        guard model.changeRules({ $0 = [bin] }) else { throw TestFailure(message: "Could not save a paused Trash rule") }
        model.toggleWatch(includingExisting: true)
        guard model.active.isEmpty, model.work == nil else {
            throw TestFailure(message: "Unapproved automatic Trash should stay off")
        }
        print("PASS · template search → protect → archive older than 30 days → start → undo → deny automatic Trash")
    }

    private func checkProtectedApplication(in root: URL) async throws {
        let files = FileManager.default
        let inbox = root.appending(component: "Mixed Inbox")
        let bundle = inbox.appending(path: "Example.app/Contents")
        try files.createDirectory(at: bundle, withIntermediateDirectories: true)
        let marker = bundle.appending(component: "Info.plist")
        let bytes = Data("synthetic app metadata".utf8)
        try bytes.write(to: marker)
        let document = inbox.appending(component: "Draft.txt")
        try bytes.write(to: document)
        model.add(inbox)
        try await settle()
        guard model.changeRules({ $0 = [Rule(name: "Archive files", extensions: ["app", "txt"], destination: "Archive")] }) else {
            throw TestFailure(message: "Could not save a rule for an ordinary mixed folder")
        }
        try await searchAndRun([("p", 35), ("r", 15), ("e", 14), ("v", 9)])
        guard let review = model.review, model.page == .preview, review.selectedCount == 1,
              review.unmatched.contains(where: { $0.name == "Example.app" && $0.reason.contains("Protected application bundle") }) else {
            throw TestFailure(message: "Preview did not explain why the app bundle was protected")
        }
        review.displayUnmatched(true)
        try await settle()
        try snapshot("protected-app-preview")
        review.displayUnmatched(false)
        try key("\r", 36, .command)
        try await settle()
        guard model.page == .activity, try Data(contentsOf: marker) == bytes,
              !files.fileExists(atPath: inbox.appending(path: "Archive/Example.app").path),
              try Data(contentsOf: inbox.appending(path: "Archive/Draft.txt")) == bytes else {
            throw TestFailure(message: "The ordinary move did not preserve the protected application")
        }
        print("PASS · protected application explained during preview and skipped while ordinary file moved")

        let designated = root.appending(component: "Designated")
        try files.createDirectory(at: designated, withIntermediateDirectories: false)
        let retained = designated.appending(component: "Keep.txt")
        try bytes.write(to: retained)
        model.add(designated)
        try await settle()
        guard model.changeRules({ $0 = [Rule(name: "Archive files", extensions: ["txt"], destination: "Archive")] }),
              model.addProtectedDirectory(designated) else {
            throw TestFailure(message: "Could not protect a user-selected folder with an existing rule")
        }
        try key(",", 43, .command)
        try await settle()
        guard model.destination == .settings,
              model.config.protectedDirectoryPaths.contains(try designated.resolvedDirectoryPath()) else {
            throw TestFailure(message: "Protected folder settings did not retain the selection")
        }
        try snapshot("protected-folder-settings")
        model.closeSettings()
        try await settle()
        try await searchAndRun([("p", 35), ("r", 15), ("e", 14), ("v", 9)])
        guard let protectedReview = model.review, protectedReview.selectedCount == 0,
              protectedReview.unmatched.contains(where: { $0.name == "Keep.txt" }),
              try Data(contentsOf: retained) == bytes else {
            throw TestFailure(message: "The user-protected folder did not block an existing rule")
        }
        print("PASS · protected folder setting prevents an existing rule from selecting its files")
    }

    private func checkAppCleaner() async throws {
        let cleaner = model.appCleaner
        try await searchAndRun([("c", 8), ("l", 37), ("e", 14), ("a", 0), ("n", 45), ("e", 14), ("r", 15)])
        try await waitForCleaner("inventory scan") { cleaner.hasScanned && !cleaner.isBusy }
        guard model.destination == .appCleaner, let fixture = model.cleanerFixtureRoot,
              let old = cleaner.apps.first(where: { $0.name == "Old Launcher" }),
              let newer = cleaner.apps.first(where: { $0.name == "New Launcher" }),
              let notes = cleaner.apps.first(where: { $0.name == "Sample Notes" }) else {
            throw TestFailure(message: "App Cleaner did not open the isolated inventory")
        }
        try snapshot("cleaner-applications")
        try key("f", 3, .command)
        try await settle()
        guard window?.firstResponder is NSTextView else { throw TestFailure(message: "⌘F did not focus Cleaner search") }
        try key("n", 45)
        try key("o", 31)
        try key("t", 17)
        try key("e", 14)
        try key("s", 1)
        try await settle()
        guard cleaner.visibleApps.map(\.id) == [notes.id] else { throw TestFailure(message: "Cleaner search did not filter installed copies") }
        try key("\u{1b}", 53)
        try await settle()
        cleaner.search = ""
        let library = fixture.appending(path: "Home/Library")
        let files = FileManager.default
        let shared = library.appending(path: "Application Support/com.fixture.launcher/History.db")
        let sharedBytes = try Data(contentsOf: shared)
        model.beginCleanerReview(old, library: library)
        try await waitForCleaner("shared application review") { !cleaner.isBusy && cleaner.review != nil }
        guard let duplicate = cleaner.review, duplicate.relatedCopies.contains(where: { $0.id == newer.id }),
              duplicate.candidates.contains(where: { $0.category == .applicationSupport && !$0.canSelect }),
              !cleaner.selectedCandidates.contains(where: { $0.category != .applicationBundle }) else {
            throw TestFailure(message: "The shared launcher data was not protected during review")
        }
        try snapshot("cleaner-shared-review")
        model.sendCleanerAction(.cancelReview)
        model.sendCleanerAction(.select(notes))
        try await settle()
        guard cleaner.selectedApp?.id == notes.id, cleaner.visibleApps.contains(where: { $0.id == notes.id }),
              !cleaner.isBusy else { throw TestFailure(message: "Cleaner selection was not ready for keyboard review") }
        try key("\r", 36, .command)
        try await waitForCleaner("selected app review") { !cleaner.isBusy && cleaner.review != nil }
        guard cleaner.review?.target.id == notes.id else { throw TestFailure(message: "⌘Return did not open the selected app review") }
        model.beginCleanerReview(notes, library: library)
        try await waitForCleaner("related-file review") { !cleaner.isBusy && cleaner.review?.authorizedLibrary != nil }
        guard let review = cleaner.review,
              let preference = review.candidates.first(where: { $0.category == .preferences && $0.canSelect }),
              let support = review.candidates.first(where: { $0.category == .applicationSupport && $0.canSelect }),
              cleaner.selectedIDs.contains(preference.id), cleaner.selectedIDs.contains(support.id) else {
            throw TestFailure(message: "Review did not preselect the exclusively owned mock data")
        }
        cleaner.setSelected(preference, false)
        let reviewID = cleaner.reviewID
        try snapshot("cleaner-removal-review")
        try await closeWindow()
        show()
        try await settle()
        guard cleaner.reviewID == reviewID, !cleaner.selectedIDs.contains(preference.id) else {
            throw TestFailure(message: "Cleaner review selection was lost when the window reopened")
        }
        try key("\r", 36, .command)
        try await waitForCleaner("removal confirmation") { self.window?.attachedSheet != nil && cleaner.confirmation != nil }
        guard let firstSheet = window?.attachedSheet else { throw TestFailure(message: "Cleanup confirmation did not open") }
        try snapshot("cleaner-confirmation", target: firstSheet)
        try key("\u{1b}", 53, target: firstSheet)
        try await waitForCleaner("confirmation cancellation") { cleaner.confirmation == nil && self.window?.attachedSheet == nil }
        guard files.fileExists(atPath: notes.id), cleaner.history.isEmpty else {
            throw TestFailure(message: "Cancel changed the application or activity")
        }
        try key("\r", 36, .command)
        try await waitForCleaner("removal confirmation") { self.window?.attachedSheet != nil && cleaner.confirmation != nil }
        guard let secondSheet = window?.attachedSheet else { throw TestFailure(message: "Cleanup confirmation did not reopen") }
        try key("\r", 36, .command, target: secondSheet)
        try await waitForCleaner("confirmed removal") { !cleaner.isBusy && !cleaner.history.isEmpty }
        guard let result = cleaner.history.first, result.status == .completed, cleaner.pending == nil,
              !files.fileExists(atPath: notes.id), !files.fileExists(atPath: support.id),
              files.fileExists(atPath: preference.id), files.fileExists(atPath: old.id), files.fileExists(atPath: newer.id),
              try Data(contentsOf: shared) == sharedBytes,
              result.items.allSatisfy({ $0.receipt.map { files.fileExists(atPath: $0.trashURL.path) } == true }) else {
            throw TestFailure(message: "Cleanup did not preserve the deselected preference and sibling data. \(cleaner.message ?? "")")
        }
        try snapshot("cleaner-activity")
        print("PASS · App Cleaner keyboard navigation → search → shared-data protection → reviewed selection → cancel → confirm → synthetic Trash and Activity")
    }

    private func checkSmartDelete() async throws {
        let cleaner = model.appCleaner
        guard let fixture = model.cleanerFixtureRoot else { throw TestFailure(message: "Missing SmartDelete fixture") }
        let files = FileManager.default
        let installedDirectory = fixture.appending(path: "Applications/Utilities")
        let app = installedDirectory.appending(component: "Monitor Notes.app")
        let contents = app.appending(component: "Contents")
        let executable = contents.appending(path: "MacOS/Sample")
        let bundleID = "org.fixture.monitor-notes"
        try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListEncoder().encode(["CFBundleIdentifier": bundleID, "CFBundleName": "Monitor Notes",
            "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1", "CFBundleExecutable": "Sample"])
            .write(to: contents.appending(component: "Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let library = fixture.appending(path: "Home/Library")
        let preference = library.appending(path: "Preferences/\(bundleID).plist")
        let bytes = Data("Synthetic SmartDelete preference".utf8)
        try bytes.write(to: preference)
        let trash = fixture.appending(component: ".Trash")
        let trashedDirectory = trash.appending(component: "Utilities")
        let trashedApp = trashedDirectory.appending(component: "Monitor Notes.app")

        guard !cleaner.preferences.smartDeleteEnabled, !cleaner.smartDeleteMonitoring else {
            throw TestFailure(message: "SmartDelete was enabled by default")
        }
        try await closeWindow()
        try files.moveItem(at: installedDirectory, to: trashedDirectory)
        try await Task.sleep(for: .milliseconds(800))
        guard cleaner.smartDeleteProposals.isEmpty, try Data(contentsOf: preference) == bytes else {
            throw TestFailure(message: "Monitoring off produced a proposal or modified data")
        }
        try files.moveItem(at: trashedDirectory, to: installedDirectory)
        show()
        try await settle()
        try key(",", 43, .command)
        try await settle()
        guard model.destination == .settings else { throw TestFailure(message: "Could not open SmartDelete settings") }
        var preferences = cleaner.preferences
        preferences.approvedTrashRoots = [trash]
        preferences.smartDeleteEnabled = true
        model.saveCleanerPreferences(preferences)
        try await waitForCleaner("SmartDelete opt-in") { cleaner.smartDeleteMonitoring && !cleaner.isBusy }
        guard let persisted = try await model.cleanerJournal?.record(), persisted.preferences.smartDeleteEnabled,
              persisted.preferences.approvedTrashRoots == [trash] else { throw TestFailure(message: "SmartDelete settings did not persist") }
        try snapshot("smartdelete-settings")
        model.closeSettings()
        try await settle()
        try await closeWindow()
        try files.moveItem(at: installedDirectory, to: trashedDirectory)
        try await waitForSmartDelete("nested removal while closed") { cleaner.smartDeleteProposals.count == 1 }
        guard window == nil, let proposal = cleaner.smartDeleteProposals.first,
              proposal.target.bundleID == bundleID, proposal.trash.identity == ApplicationFileIdentity.read(at: trashedApp),
              try Data(contentsOf: preference) == bytes else {
            throw TestFailure(message: "SmartDelete did not preserve the exact nested app proof and support data")
        }
        let menu = NSMenu()
        menuNeedsUpdate(menu)
        guard menu.items.contains(where: { $0.title == "Review Leftovers (1)" && $0.isEnabled }) else {
            throw TestFailure(message: "Pending SmartDelete offer was missing from the menu bar")
        }
        show()
        try await settle()
        try await searchAndRun([("l", 37), ("e", 14), ("f", 3), ("t", 17), ("o", 31), ("v", 9), ("e", 14), ("r", 15), ("s", 1)])
        try await waitForCleaner("Leftovers list") { model.destination == .appCleaner && cleaner.mode == .leftovers && !cleaner.isBusy }
        try snapshot("smartdelete-leftovers")
        try key("\r", 36, .command)
        try await waitForCleaner("Leftovers review") { cleaner.smartDeleteReview?.id == proposal.id && !cleaner.isBusy }
        guard cleaner.review?.candidates.isEmpty == true else {
            throw TestFailure(message: "SmartDelete exposed related files before Library authorization")
        }
        model.beginSmartDeleteReview(proposal, library: library)
        try await waitForCleaner("authorized Leftovers review") { cleaner.review?.authorizedLibrary != nil && !cleaner.isBusy }
        guard cleaner.selectedCandidates.map(\.id) == [preference.path] ||
            cleaner.selectedCandidates.map(\.id) == [preference.resolvingSymlinksInPath().path] else {
            throw TestFailure(message: "Leftovers review did not preselect exactly the exclusively owned preference")
        }
        try snapshot("smartdelete-review")
        try key("\r", 36, .command)
        try await waitForCleaner("Leftovers confirmation") { self.window?.attachedSheet != nil && cleaner.confirmation != nil }
        try files.moveItem(at: trashedDirectory, to: installedDirectory)
        try await waitForSmartDelete("restore withdraws review") {
            cleaner.smartDeleteProposals.isEmpty && cleaner.smartDeleteReview == nil && cleaner.confirmation == nil
        }
        try await settle()
        guard files.fileExists(atPath: app.path), try Data(contentsOf: preference) == bytes else {
            throw TestFailure(message: "Restoring an app did not prevent leftover cleanup")
        }

        try files.moveItem(at: installedDirectory, to: trashedDirectory)
        try await waitForSmartDelete("new removal episode") { cleaner.smartDeleteProposals.count == 1 }
        guard let next = cleaner.smartDeleteProposals.first, next.id != proposal.id else {
            throw TestFailure(message: "A new independent removal should start a new proposal")
        }
        model.beginSmartDeleteReview(next, library: library)
        try await waitForCleaner("new authorized review") { cleaner.smartDeleteReview?.id == next.id && !cleaner.isBusy }
        try key("\r", 36, .command)
        try await waitForCleaner("confirmed Leftovers sheet") { self.window?.attachedSheet != nil && cleaner.confirmation != nil }
        guard let sheet = window?.attachedSheet else { throw TestFailure(message: "Missing SmartDelete confirmation sheet") }
        try key("\r", 36, .command, target: sheet)
        try await waitForCleaner("Leftovers cleanup") { !cleaner.isBusy && cleaner.history.first?.kind == .leftovers }
        guard cleaner.history.first?.status == .completed, !files.fileExists(atPath: preference.path), files.fileExists(atPath: trashedApp.path) else {
            throw TestFailure(message: "Confirmed leftover cleanup did not preserve the already trashed application")
        }
        preferences.smartDeleteEnabled = false
        model.saveCleanerPreferences(preferences)
        try await waitForCleaner("SmartDelete opt-out") { !cleaner.preferences.smartDeleteEnabled && !cleaner.smartDeleteMonitoring && !cleaner.isBusy }
        guard cleaner.smartDeleteProposals.isEmpty else { throw TestFailure(message: "Disabling monitoring retained a pending proposal") }
        await model.stopSmartDelete()
        print("PASS · SmartDelete opt-in → nested removal while window closed → menu bar → review → restore invalidates confirmation → later confirmed leftovers → opt-out")
    }

    private func checkComponents() async throws {
        let cleaner = model.appCleaner
        guard let fixture = model.cleanerFixtureRoot else { throw TestFailure(message: "Missing component fixture") }
        let files = FileManager.default
        let library = fixture.appending(path: "Home/Library")
        let widgetRoot = library.appending(component: "Widgets")
        let paneRoot = library.appending(component: "PreferencePanes")
        let widget = widgetRoot.appending(component: "Legacy Clock.wdgt")
        let pane = paneRoot.appending(component: "Fixture Panel.prefPane")
        let host = fixture.appending(path: "Applications/New Launcher.app")
        let embedded = host.appending(path: "Contents/PlugIns/Launcher Widget.appex")
        try files.createDirectory(at: widget, withIntermediateDirectories: true)
        let widgetMetadata = ["CFBundleIdentifier": "org.fixture.legacy-clock", "CFBundleName": "Legacy Clock",
                              "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1", "MainHTML": "index.html"]
        try PropertyListEncoder().encode(widgetMetadata).write(to: widget.appending(component: "Info.plist"))
        try Data("<html><body>Fixture widget</body></html>".utf8).write(to: widget.appending(component: "index.html"))
        for (path, name, id) in [(pane, "Fixture Panel", "org.fixture.panel"), (embedded, "Launcher Widget", "com.fixture.launcher.widget")] {
            let contents = path.appending(component: "Contents")
            let executable = contents.appending(path: "MacOS/Sample")
            try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            var metadata: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": name,
                "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1", "CFBundleExecutable": "Sample"]
            if path == embedded { metadata["NSExtension"] = ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"] }
            else { metadata["NSPrincipalClass"] = "FixturePanel" }
            try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
                .write(to: contents.appending(component: "Info.plist"))
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        }
        try await searchAndRun([("w", 13), ("i", 34), ("d", 2), ("g", 5), ("e", 14), ("t", 17), ("s", 1)])
        try await waitForCleaner("embedded components") { cleaner.mode == .components && cleaner.hasScannedComponents && !cleaner.isBusy }
        guard cleaner.preferences.approvedComponentRoots?.isEmpty != false,
              cleaner.components.contains(where: { $0.bundleID == "com.fixture.launcher.widget" && $0.location == .embedded && $0.protectionReason != nil }),
              !cleaner.components.contains(where: { $0.bundleID == "org.fixture.legacy-clock" || $0.bundleID == "org.fixture.panel" }) else {
            throw TestFailure(message: "Unapproved standalone locations were scanned or the embedded widget was missing")
        }
        try key("l", 37, .command)
        try await waitForCleaner("component location chooser") { self.window?.attachedSheet != nil }
        guard let chooser = window?.attachedSheet else { throw TestFailure(message: "Missing approved-location sheet") }
        try snapshot("component-locations", target: chooser)
        try key("\u{1b}", 53, target: chooser)
        try await waitForCleaner("component approval cancellation") { self.window?.attachedSheet == nil }
        guard cleaner.preferences.approvedComponentRoots?.isEmpty != false else { throw TestFailure(message: "Cancel approved component roots") }
        let allowed = cleaner.componentDirectories.filter {
            $0.location == .userStandalone && ["Widgets", "PreferencePanes"].contains($0.url.lastPathComponent)
        }.map(\.url)
        guard allowed.count == 2 else { throw TestFailure(message: "Missing known component location choices") }
        try key("l", 37, .command)
        try await waitForCleaner("component location approval") { self.window?.attachedSheet != nil }
        guard let approval = window?.attachedSheet else { throw TestFailure(message: "Missing component approval sheet") }
        guard let approvalSize = approval.contentView?.bounds.size else { throw TestFailure(message: "Missing component approval content") }
        // The first two fixed location rows are the Widgets and Preference Panes
        // checkboxes. Deliver real mouse events to the sheet in the test VM.
        try click(NSPoint(x: 31, y: approvalSize.height - 111), target: approval)
        try await Task.sleep(for: .milliseconds(200))
        try click(NSPoint(x: 31, y: approvalSize.height - 175), target: approval)
        try await Task.sleep(for: .milliseconds(250))
        try snapshot("component-locations-selected", target: approval)
        try click(NSPoint(x: approvalSize.width - 78, y: 34), target: approval)
        try await waitForCleaner("component approval committed") {
            self.window?.attachedSheet == nil && cleaner.preferences.approvedComponentRoots == allowed
        }
        try await waitForCleaner("standalone components") {
            cleaner.hasScannedComponents && !cleaner.isBusy && cleaner.components.contains { $0.bundleID == "org.fixture.legacy-clock" }
        }
        guard let widgetCopy = cleaner.components.first(where: { $0.bundleID == "org.fixture.legacy-clock" }),
              let widgetExtension = cleaner.components.first(where: { $0.bundleID == "com.fixture.launcher.widget" }),
              cleaner.components.contains(where: { $0.bundleID == "org.fixture.panel" }), widgetCopy.canReviewRemoval,
              let record = try await model.cleanerJournal?.record(), record.preferences.approvedComponentRoots == allowed else {
            throw TestFailure(message: "Approved standalone component discovery was incomplete. \(cleaner.componentWarning ?? cleaner.message ?? "No feedback.")")
        }
        try snapshot("components-list")
        cleaner.componentFilter = .widgets
        try key("f", 3, .command)
        try await settle()
        for (letter, code) in [("l", 37), ("e", 14), ("g", 5), ("a", 0), ("c", 8), ("y", 16)] { try key(letter, UInt16(code)) }
        try await settle()
        guard cleaner.visibleComponents.map(\.id) == [widgetCopy.id] else { throw TestFailure(message: "Component search/filter failed") }
        try key("\u{1b}", 53)
        try await settle()
        cleaner.componentSearch = ""
        model.sendCleanerAction(.selectComponent(widgetExtension))
        try await settle()
        try key("\r", 36, .command)
        try await waitForCleaner("protected component review") { !cleaner.isBusy && (cleaner.componentReview != nil || cleaner.message != nil) }
        guard !cleaner.canSubmit, files.fileExists(atPath: embedded.path), files.fileExists(atPath: host.path) else {
            throw TestFailure(message: "An embedded host component could be independently removed")
        }
        try snapshot("component-protected-review")
        model.sendCleanerAction(.cancelReview)
        model.sendCleanerAction(.selectComponent(widgetCopy))
        try await settle()
        try key("\r", 36, .command)
        try await waitForCleaner("standalone widget review") { !cleaner.isBusy && cleaner.componentReview != nil }
        guard cleaner.componentReview?.target.id == widgetCopy.id, cleaner.canSubmit else {
            throw TestFailure(message: "The eligible standalone widget was not reviewable. \(cleaner.message ?? "")")
        }
        try snapshot("component-removal-review")
        try key("\r", 36, .command)
        try await waitForCleaner("widget confirmation") { self.window?.attachedSheet != nil && cleaner.confirmation != nil }
        guard let sheet = window?.attachedSheet else { throw TestFailure(message: "Component confirmation did not open") }
        try key("\r", 36, .command, target: sheet)
        try await waitForCleaner("confirmed widget removal") { !cleaner.isBusy && cleaner.history.first?.kind == .componentRemoval }
        guard let activity = cleaner.history.first, activity.status == .completed,
              !files.fileExists(atPath: widget.path), files.fileExists(atPath: pane.path),
              files.fileExists(atPath: embedded.path), files.fileExists(atPath: host.path),
              activity.items.first?.receipt.map({ files.fileExists(atPath: $0.trashURL.path) }) == true else {
            throw TestFailure(message: "Reviewed widget removal did not preserve the separate pane and embedded component")
        }
        try snapshot("component-activity")
        print("PASS · widgets and plug-ins → exact location approval → search/filter → protected host extension → confirmed standalone Trash and Activity")
    }

    private func checkDuplicates() async throws {
        let cleaner = model.appCleaner
        guard let fixture = model.cleanerFixtureRoot else { throw TestFailure(message: "Missing duplicate fixture") }
        let files = FileManager.default
        let older = fixture.appending(path: "Applications/Fixture Duplicate.app")
        let retained = fixture.appending(path: "Applications/Other Install/Fixture Duplicate.app")
        let backupRoot = fixture.appending(path: "Home/Library/Backups/Fixture Archive")
        let backup = backupRoot.appending(component: "Fixture Duplicate.app")
        let bundleID = "org.fixture.duplicate"
        for (path, version) in [(older, "1.0"), (retained, "2.0"), (backup, "0.9")] {
            let contents = path.appending(component: "Contents")
            let executable = contents.appending(path: "MacOS/Sample")
            try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PropertyListEncoder().encode(["CFBundleIdentifier": bundleID, "CFBundleName": "Fixture Duplicate",
                "CFBundleShortVersionString": version, "CFBundleVersion": "1", "CFBundleExecutable": "Sample"])
                .write(to: contents.appending(component: "Info.plist"))
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        }
        let support = fixture.appending(path: "Home/Library/Application Support/\(bundleID)")
        try files.createDirectory(at: support, withIntermediateDirectories: true)
        let database = support.appending(component: "History.db")
        let bytes = Data("Shared database fixture".utf8)
        try bytes.write(to: database)
        try await searchAndRun([("d", 2), ("u", 32), ("p", 35), ("l", 37), ("i", 34), ("c", 8), ("a", 0), ("t", 17), ("e", 14), ("s", 1)])
        try await waitForCleaner("duplicate group") { cleaner.mode == .duplicates && cleaner.hasScannedDuplicates && !cleaner.isBusy }
        guard let initial = cleaner.duplicateGroups.first(where: { $0.copies.contains { $0.application.bundleID == bundleID } }),
              initial.kind == .verifiedCopies, initial.copies.count == 2, cleaner.duplicateSizes.isEmpty else {
            throw TestFailure(message: "Duplicate copies were not verified, backup was scanned without approval, or size was eager")
        }
        model.approveDiscoveryRoots([backupRoot])
        try await waitForCleaner("explicit duplicate discovery root") {
            cleaner.hasScannedDuplicates && !cleaner.isBusy && cleaner.duplicateGroups.contains { group in
                group.copies.contains { $0.application.bundleID == bundleID && $0.role == .possibleBackup }
            }
        }
        guard let group = cleaner.duplicateGroups.first(where: { $0.copies.contains { $0.application.bundleID == bundleID } }),
              group.kind == .verifiedCopies, group.complete, group.copies.count == 3,
              let target = group.copies.first(where: { SmartDeleteTrashRoot.sameLocation($0.application.url, older) }),
              let keeper = group.copies.first(where: { SmartDeleteTrashRoot.sameLocation($0.application.url, retained) }),
              let historical = group.copies.first(where: { $0.role == .possibleBackup }), target.canReviewRemoval,
              keeper.isViableRetainedCopy, !historical.canReviewRemoval, !historical.isViableRetainedCopy,
              group.recommendedRetainedCopyID == nil else {
            throw TestFailure(message: "Installed and historical copies were misclassified, or a version was automatically preferred. \(cleaner.duplicateWarning ?? cleaner.message ?? "")")
        }
        try key("f", 3, .command)
        try await settle()
        for (letter, code) in [("d", 2), ("u", 32), ("p", 35), ("l", 37), ("i", 34), ("c", 8), ("a", 0), ("t", 17), ("e", 14)] { try key(letter, UInt16(code)) }
        try await settle()
        guard cleaner.visibleDuplicateGroups.map(\.id) == [group.id] else { throw TestFailure(message: "Duplicate search failed") }
        model.sendCleanerAction(.estimateDuplicateSize(target.application))
        try await waitForCleaner("lazy duplicate size") {
            if case .bytes(let value) = cleaner.duplicateSizes[target.application.id] { return value > 0 }
            return false
        }
        try snapshot("duplicates-list")
        model.sendCleanerAction(.chooseDuplicateRetention(groupID: group.id, targetID: target.application.id))
        try await waitForCleaner("explicit duplicate retention picker") { self.window?.attachedSheet != nil && cleaner.duplicateRetention != nil }
        guard let picker = window?.attachedSheet, let pickerSize = picker.contentView?.bounds.size,
              cleaner.duplicateRetention?.choices.map(\.application.id) == [keeper.application.id] else {
            throw TestFailure(message: "Duplicate retention picker offered the backup or the removal target")
        }
        try snapshot("duplicate-retention-picker", target: picker)
        try click(NSPoint(x: 31, y: pickerSize.height - 143), target: picker)
        try await Task.sleep(for: .milliseconds(250))
        try snapshot("duplicate-retained-selected", target: picker)
        try click(NSPoint(x: pickerSize.width - 100, y: 34), target: picker)
        try await waitForCleaner("duplicate exact copy review") { self.window?.attachedSheet == nil && !cleaner.isBusy && cleaner.review?.intent == .duplicate }
        guard let review = cleaner.review, review.duplicateProof?.retained.id == keeper.application.id,
              review.duplicateProof?.target.id == target.application.id, cleaner.selectedIDs.isEmpty,
              review.candidates.count == 1, let bundle = review.candidates.first, bundle.category == .applicationBundle,
              bundle.canSelect, !cleaner.canSubmit else {
            throw TestFailure(message: "Duplicate review selected a target automatically or offered shared data")
        }
        try snapshot("duplicate-removal-review")
        cleaner.setSelected(bundle, true)
        try await settle()
        try key("\r", 36, .command)
        try await waitForCleaner("duplicate exact copy confirmation") { self.window?.attachedSheet != nil && cleaner.confirmation != nil }
        guard let confirmation = window?.attachedSheet else { throw TestFailure(message: "Missing duplicate confirmation") }
        try key("\r", 36, .command, target: confirmation)
        try await waitForCleaner("duplicate exact copy removal") { !cleaner.isBusy && cleaner.history.first?.kind == .duplicate }
        guard cleaner.history.first?.status == .completed, !files.fileExists(atPath: older.path),
              files.fileExists(atPath: retained.path), files.fileExists(atPath: backup.path),
              try Data(contentsOf: database) == bytes else {
            throw TestFailure(message: "Duplicate removal did not preserve retained application, backup and shared database")
        }
        model.removeDiscoveryRoot(backupRoot)
        try await waitForCleaner("duplicate root revocation") { !cleaner.isBusy && (cleaner.preferences.additionalDiscoveryApprovals ?? []).isEmpty }
        print("PASS · duplicates → approved backup location → roles and lazy size → explicit retained copy → exact reviewed removal preserves shared database and backup → revocation")
    }

    private func checkApplicationBackups() async throws {
        let cleaner = model.appCleaner
        let files = FileManager.default
        guard let fixture = model.cleanerFixtureRoot else { throw TestFailure(message: "Missing archive fixture") }
        let original = fixture.appending(path: "Applications/Archive Probe.app")
        let bundleID = "org.fixture.archive"
        let executableBytes = Data("#!/bin/sh\nexit 0\n".utf8)
        let personalBytes = Data("Separate personal database".utf8)
        func makeBundle(_ url: URL, version: String) throws {
            let contents = url.appending(component: "Contents")
            let executable = contents.appending(path: "MacOS/ArchiveProbe")
            try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PropertyListEncoder().encode(["CFBundleIdentifier": bundleID, "CFBundleName": "Archive Probe",
                "CFBundleShortVersionString": version, "CFBundleVersion": "7", "CFBundleExecutable": "ArchiveProbe"])
                .write(to: contents.appending(component: "Info.plist"))
            try executableBytes.write(to: executable)
            try files.setAttributes([.posixPermissions: 0o750], ofItemAtPath: executable.path)
        }
        try makeBundle(original, version: "1.2")
        let support = fixture.appending(path: "Home/Library/Application Support/" + bundleID)
        try files.createDirectory(at: support, withIntermediateDirectories: true)
        let database = support.appending(component: "History.db")
        try personalBytes.write(to: database)
        cleaner.cancelReview()
        cleaner.dismissDropWarnings()
        cleaner.mode = .applications
        cleaner.search = ""
        model.showAppCleaner()
        model.refreshAppCleaner()
        try await waitForCleaner("archive candidate inventory") {
            !cleaner.isBusy && cleaner.apps.contains { $0.bundleID == bundleID }
        }
        guard let application = cleaner.apps.first(where: { $0.bundleID == bundleID }) else {
            throw TestFailure(message: "Archive probe application is missing")
        }
        cleaner.select(application)
        try await settle()
        try key("b", 11, .command)
        try await waitForCleaner("keyboard archive review") {
            self.window?.attachedSheet != nil && cleaner.backupReview != nil && !cleaner.isBusy
        }
        guard let initial = cleaner.backupReview, case .create(let initialReview) = initial.action,
              initialReview.source.originalURL.path == application.id, let firstSheet = window?.attachedSheet,
              cleaner.backupCatalog?.entries.isEmpty != false else {
            throw TestFailure(message: "Backup keyboard review changed files or selected another application")
        }
        try snapshot("backup-create-preview", target: firstSheet)
        try key("\u{1b}", 53, target: firstSheet)
        try await waitForCleaner("backup cancellation") { self.window?.attachedSheet == nil && cleaner.backupReview == nil }
        guard files.fileExists(atPath: original.path), cleaner.backupCatalog?.entries.isEmpty != false else {
            throw TestFailure(message: "Cancelling the backup review changed the application or created an archive")
        }

        model.showAppUpdates()
        try await waitForCleaner("updates idle before archive offer") { !self.model.appUpdates.isBusy }
        model.appUpdates.send(.checkNow)
        try await waitForCleaner("synthetic significant upgrade offer") {
            !self.model.appUpdates.isBusy && self.model.appUpdates.apps.contains { $0.bundleID == bundleID && $0.isMajor }
        }
        model.appUpdates.send(.searchChanged("Archive Probe"))
        try await settle()
        try snapshot("backup-update-offer")
        guard let updateWindow = window, let updateSize = updateWindow.contentView?.bounds.size else {
            throw TestFailure(message: "Updates window is missing")
        }
        try click(NSPoint(x: 397, y: updateSize.height - 192.5), target: updateWindow)
        try await waitForCleaner("archive review from major update row") {
            self.window?.attachedSheet != nil && cleaner.backupReview != nil && !cleaner.isBusy
        }
        guard let create = cleaner.backupReview, case .create(let createReview) = create.action,
              createReview.application.matchesReviewedCopy(application), let createSheet = window?.attachedSheet,
              let createSize = createSheet.contentView?.bounds.size else {
            throw TestFailure(message: "Significant upgrade did not review the exact shared-inventory copy")
        }
        try click(NSPoint(x: createSize.width - 112, y: 34), target: createSheet)
        try await waitForCleaner("verified archive creation") {
            !cleaner.isBusy && cleaner.backupCatalog?.entries.count == 1 && cleaner.backupCatalog?.pending == nil
        }
        guard let entry = cleaner.backupCatalog?.entries.first, entry.isVerified,
              entry.archiveURL.pathExtension == "zip", files.fileExists(atPath: entry.archiveURL.path),
              files.fileExists(atPath: entry.manifestURL.path), files.fileExists(atPath: original.path),
              model.config.applicationBackupProtectedRoots.contains(entry.root.url.path),
              try Data(contentsOf: database) == personalBytes else {
            throw TestFailure(message: "Verified backup or archive root protection is incomplete")
        }
        try snapshot("backups-list")
        try await checkApplicationBackupRestoration(entry: entry, original: original, fixture: fixture,
            database: database, personalBytes: personalBytes, executableBytes: executableBytes)
        let historicalRoot = fixture.appending(path: "Home/Library/Backups/Archive Probe Historical")
        let loose = historicalRoot.appending(component: "Archive Probe.app")
        try makeBundle(loose, version: "0.9")
        try await checkLooseBackupMigration(root: historicalRoot, loose: loose, original: original, database: database, bytes: personalBytes, bundleID: bundleID)
        print("PASS · application backup keyboard and major-update row → cancel → verified ZIP → integrity check → occupied restore blocked → exact restore preserves mode and data → explicit archive Trash → reviewed loose-copy migration")
    }

    private func checkApplicationBackupRestoration(entry: ApplicationBackupEntry, original: URL, fixture: URL,
                                                   database: URL, personalBytes: Data, executableBytes: Data) async throws {
        let cleaner = model.appCleaner
        let files = FileManager.default
        guard let backupWindow = window, let backupSize = backupWindow.contentView?.bounds.size else {
            throw TestFailure(message: "Missing archive list window")
        }
        try click(NSPoint(x: 278, y: backupSize.height - 438), target: backupWindow)
        try await waitForCleaner("explicit archive integrity verification") {
            !cleaner.isBusy && cleaner.backupCatalog?.entries.first?.isVerified == true && cleaner.message == "Archive verification passed."
        }
        try click(NSPoint(x: backupSize.width - 88, y: backupSize.height - 376), target: backupWindow)
        try await waitForCleaner("occupied restore preview") { self.window?.attachedSheet != nil && cleaner.backupReview != nil && !cleaner.isBusy }
        guard let blocked = cleaner.backupReview, case .restore(let blockedReview) = blocked.action,
              !blockedReview.canRestore, let blockedSheet = window?.attachedSheet else {
            throw TestFailure(message: "Restoration offered to overwrite an existing application")
        }
        try snapshot("backup-restore-conflict", target: blockedSheet)
        try key("\u{1b}", 53, target: blockedSheet)
        try await waitForCleaner("close occupied restore preview") { self.window?.attachedSheet == nil && cleaner.backupReview == nil }

        let detached = fixture.appending(component: ".Detached Archive Probe.app")
        try files.moveItem(at: original, to: detached)
        model.sendCleanerAction(.reviewBackupRestore(entry.id))
        try await waitForCleaner("vacant restore preview") { self.window?.attachedSheet != nil && cleaner.backupReview != nil && !cleaner.isBusy }
        guard let restore = cleaner.backupReview, case .restore(let restoreReview) = restore.action,
              restoreReview.canRestore, SmartDeleteTrashRoot.sameLocation(restoreReview.destination, original),
              let restoreSheet = window?.attachedSheet, let restoreSize = restoreSheet.contentView?.bounds.size else {
            throw TestFailure(message: "Verified archive did not offer restoration to the original vacant path. " + (cleaner.message ?? ""))
        }
        try snapshot("backup-restore-preview", target: restoreSheet)
        try click(NSPoint(x: restoreSize.width - 98, y: 34), target: restoreSheet)
        try await waitForCleaner("verified application restoration") {
            !cleaner.isBusy && cleaner.backupCatalog?.history.contains { $0.kind == .restore && $0.outcome == .committed } == true
        }
        let restoredExecutable = original.appending(path: "Contents/MacOS/ArchiveProbe")
        let permissions = try files.attributesOfItem(atPath: restoredExecutable.path)[.posixPermissions] as? NSNumber
        guard try Data(contentsOf: restoredExecutable) == executableBytes, permissions?.intValue == 0o750,
              files.fileExists(atPath: entry.archiveURL.path), files.fileExists(atPath: detached.path),
              try Data(contentsOf: database) == personalBytes else {
            throw TestFailure(message: "Restoration changed metadata, the retained archive or personal data")
        }
        model.sendCleanerAction(.setBackupRetention(1))
        try await waitForCleaner("retention preference") { !cleaner.isBusy && cleaner.backupCatalog?.retentionCount == 1 }
        try click(NSPoint(x: backupSize.width - 68, y: backupSize.height - 438), target: backupWindow)
        try await waitForCleaner("archive removal preview") { self.window?.attachedSheet != nil && cleaner.backupReview != nil && !cleaner.isBusy }
        guard let removal = cleaner.backupReview, case .remove(let removeReview) = removal.action,
              removeReview.entry.id == entry.id, let removeSheet = window?.attachedSheet,
              let removeSize = removeSheet.contentView?.bounds.size else { throw TestFailure(message: "Missing exact archive removal preview") }
        try snapshot("backup-removal-preview", target: removeSheet)
        try click(NSPoint(x: removeSize.width - 111, y: 34), target: removeSheet)
        try await waitForCleaner("archive Trash and activity") { !cleaner.isBusy && cleaner.backupCatalog?.entries.first?.isRemoved == true }
        guard !files.fileExists(atPath: entry.directoryURL.path), files.fileExists(atPath: removeReview.trashURL.path),
              try Data(contentsOf: restoredExecutable) == executableBytes, try Data(contentsOf: database) == personalBytes else {
            throw TestFailure(message: "Archive removal touched the restored application or personal data")
        }
    }

    private func checkLooseBackupMigration(root: URL, loose: URL, original: URL, database: URL, bytes: Data, bundleID: String) async throws {
        let cleaner = model.appCleaner
        let files = FileManager.default
        model.showDuplicates()
        try await waitForCleaner("initial duplicate refresh for migration") { !cleaner.isBusy && cleaner.hasScannedDuplicates }
        model.approveDiscoveryRoots([root])
        try await waitForCleaner("explicit loose backup discovery") {
            !cleaner.isBusy && cleaner.duplicateGroups.contains { group in group.copies.contains { $0.role == .possibleBackup && $0.application.bundleID == bundleID } }
        }
        guard let old = cleaner.duplicateGroups.flatMap(\.copies).first(where: { $0.role == .possibleBackup && $0.application.bundleID == bundleID }) else {
            throw TestFailure(message: "The approved historical copy is missing")
        }
        model.sendCleanerAction(.reviewBackupCreate(old.application))
        try await waitForCleaner("historical archive preview") { self.window?.attachedSheet != nil && cleaner.backupReview != nil && !cleaner.isBusy }
        guard let archiveSheet = window?.attachedSheet, let archiveSize = archiveSheet.contentView?.bounds.size else {
            throw TestFailure(message: "Missing historical archive review")
        }
        try click(NSPoint(x: archiveSize.width - 112, y: 34), target: archiveSheet)
        try await waitForCleaner("verified historical archive keeps source") {
            !cleaner.isBusy && cleaner.backupCatalog?.entries.contains { $0.manifest.source.version == "0.9" && $0.isVerified } == true
        }
        guard let migrated = cleaner.backupCatalog?.entries.first(where: { $0.manifest.source.version == "0.9" }),
              files.fileExists(atPath: loose.path), files.fileExists(atPath: migrated.archiveURL.path) else {
            throw TestFailure(message: "Archiving a loose copy moved its source automatically")
        }
        try snapshot("backup-loose-list")
        guard let looseWindow = window, let looseSize = looseWindow.contentView?.bounds.size else {
            throw TestFailure(message: "Missing loose archive list window")
        }
        try click(NSPoint(x: 525, y: looseSize.height - 438), target: looseWindow)
        try await waitForCleaner("independent loose-copy migration review") { self.window?.attachedSheet != nil && cleaner.backupReview != nil && !cleaner.isBusy }
        guard let migration = cleaner.backupReview, case .removeLooseSource(let migrationReview) = migration.action,
              SmartDeleteTrashRoot.sameLocation(migrationReview.sourceURL, loose), let migrationSheet = window?.attachedSheet,
              let migrationSize = migrationSheet.contentView?.bounds.size else { throw TestFailure(message: "Missing independent loose-copy removal review") }
        try snapshot("backup-loose-migration-preview", target: migrationSheet)
        try click(NSPoint(x: migrationSize.width - 111, y: 34), target: migrationSheet)
        try await waitForCleaner("exact loose backup migration") {
            !cleaner.isBusy && cleaner.backupCatalog?.history.contains { $0.kind == .sourceRemoval && $0.outcome == .committed } == true
        }
        guard !files.fileExists(atPath: loose.path), files.fileExists(atPath: migrationReview.trashURL.path),
              files.fileExists(atPath: migrated.archiveURL.path), files.fileExists(atPath: original.path),
              try Data(contentsOf: database) == bytes else { throw TestFailure(message: "Loose migration did not preserve its archive, installed copy and support data") }
        model.removeDiscoveryRoot(root)
        try await waitForCleaner("historical root revocation") { !cleaner.isBusy && (cleaner.preferences.additionalDiscoveryApprovals ?? []).isEmpty }
        cleaner.mode = .activity
        try await settle()
        try snapshot("backup-activity")
    }

    private func waitForSmartDelete(_ description: String, condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        guard condition() else { throw TestFailure(message: "Timed out in SmartDelete (\(description)). \(model.appCleaner.smartDeleteWarning ?? model.appCleaner.message ?? "No feedback.")") }
    }

    private func waitForCleaner(_ description: String, condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(80)) }
        if !condition() { throw TestFailure(message: "Timed out in App Cleaner (\(description)). \(model.appCleaner.message ?? "No feedback.")") }
        if let sheet = window?.attachedSheet {
            let deadline = ContinuousClock.now + .seconds(5)
            while !sheet.isKeyWindow && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(80))
            }
            guard sheet.isKeyWindow else { throw TestFailure(message: "Cleaner sheet did not become key (\(description))") }
            try await Task.sleep(for: .milliseconds(170))
        } else {
            try await settle()
        }
    }

    private func searchAndRun(_ keys: [(String, UInt16)]) async throws {
        try key("k", 40, .command)
        try await settle()
        for (character, code) in keys { try key(character, code) }
        try await settle()
        guard model.commands.count == 1 else { throw TestFailure(message: "No unique command for \(model.search)") }
        try key("\r", 36)
        try await settle()
    }

    private func key(_ string: String, _ keyCode: UInt16, _ mods: NSEvent.ModifierFlags = [], target: NSWindow? = nil) throws {
        guard let destination = target ?? window else { throw TestFailure(message: "No window for key event") }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: destination.windowNumber,
                context: nil, characters: string, charactersIgnoringModifiers: string,
                isARepeat: false, keyCode: keyCode) else { throw TestFailure(message: "Cannot create key event") }
            NSApp.sendEvent(event)
        }
    }

    private func click(_ point: NSPoint, target: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else {
                throw TestFailure(message: "Cannot create mouse event")
            }
            NSApp.postEvent(event, atStart: false)
        }
    }

    private func closeWindow() async throws {
        let hostReleased = { [weak host = window?.contentView] in host == nil }
        guard !hostReleased() else { throw TestFailure(message: "Missing window content") }
        window?.performClose(nil)
        menuNeedsUpdate(NSMenu())
        let deadline = ContinuousClock.now + .seconds(3)
        while !hostReleased() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard window == nil, hostReleased() else {
            throw TestFailure(message: "A closed window or its hosted UI was retained")
        }
    }

    private func settle(line: Int = #line) async throws {
        for attempt in 0..<80 {
            try await Task.sleep(for: .milliseconds(100))
            // AppKit can keep the process active while a replaced window
            // loses key status. Retry only for an existing, visible window.
            if attempt == 9, let window, window.isVisible, !window.isKeyWindow,
               window.attachedSheet == nil, !model.hasPresentation {
                if NSApp.isActive { window.makeKey() }
                else { show() }
            }
            if model.work == nil && window?.isKeyWindow == true {
                try await Task.sleep(for: .milliseconds(170))
                if model.work == nil && window?.isKeyWindow == true { return }
            }
        }
        throw TestFailure(message: "Timed out at line \(line). Work: \(model.work ?? "idle"). Key window: \(window?.isKeyWindow == true). Active: \(NSApp.isActive). Attached sheet: \(window?.attachedSheet != nil). Pending presentation: \(model.hasPresentation). Run on an unlocked Mac with the test window focused.")
    }

    private func snapshot(_ name: String, target: NSWindow? = nil) throws {
        guard let path = ProcessInfo.processInfo.environment["TEST_SNAPSHOTS"],
              let view = (target ?? window)?.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = bitmap.representation(using: .png, properties: [:])
        try data?.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(name).png"))
    }
}
#endif
