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
import SwiftUI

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
            if ProcessInfo.processInfo.environment["TEST_CLEANER_LIST_ONLY"] == "1" {
                try await checkLazyCleanerList()
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_HEALTH_ONLY"] == "1" {
                guard let fixture = model.cleanerFixtureRoot else { throw TestFailure(message: "Missing Health fixture") }
                try await AppSession.prepareCleanerFixture(fixture)
                try await checkApplicationHealth()
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_ARCHIVES_ONLY"] == "1" {
                guard let fixture = model.cleanerFixtureRoot else { throw TestFailure(message: "Missing backup fixture") }
                try await AppSession.prepareCleanerFixture(fixture)
                try await checkExistingApplicationArchives()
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
                try await checkExistingApplicationArchives()
                try await checkApplicationHealth()
                try await checkLazyCleanerList()
                status = 0
                return
            }
            let folder = directory.deletingLastPathComponent().appendingPathComponent("Inbox-\(UUID())")
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: folder) }
            if ProcessInfo.processInfo.environment["TEST_DATE_FOLDERS_ONLY"] == "1" {
                try await checkDateFolders(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_CONFLICTS_ONLY"] == "1" {
                try await checkConflictPolicy(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_TRANSFERS_ONLY"] == "1" {
                try await checkSlowTransfer(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_RETRIES_ONLY"] == "1" {
                try await checkAutomaticRetry(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_VOLUME_ONLY"] == "1" {
                try await checkVolume(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_WATCH_HEALTH_ONLY"] == "1" {
                try await checkWatchHealth(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_FOLDER_ALERTS_ONLY"] == "1" {
                try await checkFolderAlerts(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_RESTORE_CONFIG_ONLY"] == "1" {
                try await checkConfigurationRestore(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_NESTED_ONLY"] == "1" {
                try await checkNestedFolders(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_ACTIONS_ONLY"] == "1" {
                try await checkActions(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_TEXT_MATCH_ONLY"] == "1" {
                try await checkTextMatch(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_INVOICE_FIELDS_ONLY"] == "1" {
                try await checkInvoiceFields(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_WAKE_ACCESS_ONLY"] == "1" {
                try await checkWakeAccess(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_RENAME_ONLY"] == "1" {
                try await checkOrdinaryRename(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_PATTERNS_ONLY"] == "1" {
                try await checkFilenamePatterns(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_DATE_LOGIC_ONLY"] == "1" {
                try await checkDateConditions(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_DECISIONS_ONLY"] == "1" {
                try await checkDecisionTrace(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_GROUP_LOGIC_ONLY"] == "1" {
                try await checkConditionGroups(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_CONDITIONS_ONLY"] == "1" {
                try await checkConditionRows(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_ORGANIZATION_ONLY"] == "1" {
                try await checkRuleCopy(in: folder)
                try await checkFolderGroups()
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_LIFECYCLE_ONLY"] == "1" {
                try await checkLifecycle(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_CLEANUP_ONLY"] == "1" {
                try await checkCleanup(in: folder)
                try await checkProtectedApplication(in: folder)
                status = 0
                return
            }
            if ProcessInfo.processInfo.environment["TEST_FOLDER_RULES_ONLY"] == "1" {
                try await checkFolderRules(in: folder)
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
            try await checkRuleCopy(in: folder)
            try await checkFolderGroups()
            try await checkFolderRules(in: folder)
            try await checkAppCleaner()
            try await checkSmartDelete()
            try await checkComponents()
            try await checkDuplicates()
            try await checkExistingApplicationArchives()
            try await checkApplicationHealth()
            try await checkLazyCleanerList()
            status = 0
        } catch {
            print("FAIL · \(error.localizedDescription)")
        }
    }

    /// A grouped list must not resolve every app icon on its first layout.
    /// Render actual rows in an isolated window, then search for an offscreen copy.
    private func checkLazyCleanerList() async throws {
        let cleaner = AppCleanerViewModel()
        let fixture = model.directory.appendingPathComponent("LargeCleanerList")
        let apps = (0..<120).map { index in
            let name = String(format: "Fixture App %03d", index)
            return InstalledApplication(url: fixture.appendingPathComponent(name + ".app"),
                bundleID: "org.fixture.largecleaner.\(index)", name: name, version: "1.0",
                source: .manual, isUserControlledCopy: true)
        }
        cleaner.replaceInventory(InstalledAppsSnapshot(applications: apps))
        var requestedIcons = Set<URL>()
        let host = NSHostingView(rootView: AppCleanerView(model: cleaner, icon: { url in
            requestedIcons.insert(url)
            return nil
        }, send: { _ in }).background(Color.canvas))
        host.sizingOptions = []
        let probe = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 694, height: 594),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
        probe.isReleasedWhenClosed = false
        probe.contentView = host
        probe.center()
        probe.makeKeyAndOrderFront(nil)
        defer {
            probe.contentView = nil
            probe.close()
            window?.makeKeyAndOrderFront(nil)
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while requestedIcons.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(750))
        let initialCount = requestedIcons.count
        guard let last = apps.last, initialCount > 0, initialCount < apps.count / 2,
              !requestedIcons.contains(last.url), cleaner.visibleApps.count == apps.count else {
            throw TestFailure(message: "Cleaner rendered \(initialCount) of \(apps.count) applications in the first viewport; offscreen rows must remain lazy.")
        }
        try snapshot("cleaner-lazy-first-viewport", target: probe)
        cleaner.search = last.name
        let searchDeadline = ContinuousClock.now + .seconds(5)
        while !requestedIcons.contains(last.url) && ContinuousClock.now < searchDeadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard cleaner.visibleApps.map(\.id) == [last.id], requestedIcons.contains(last.url) else {
            throw TestFailure(message: "An offscreen application did not render when reached through search.")
        }
        try snapshot("cleaner-lazy-filtered-row", target: probe)
        print("PASS · App Cleaner grouped list → \(initialCount) of \(apps.count) icon providers initially → offscreen app renders through search")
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

    private func checkDateFolders(in root: URL) async throws {
        let folder = root.appending(component: "Statements")
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        for (name, stamp) in [("December.pdf", "2025-12-20T12:00:00Z"), ("January.pdf", "2026-01-15T12:00:00Z")] {
            let file = folder.appending(component: name)
            try Data([1]).write(to: file)
            guard let modified = ISO8601DateFormatter().date(from: stamp) else { throw TestFailure(message: "Invalid test date") }
            try files.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        }
        model.add(folder)
        var rule = Rule(name: "File monthly statements", extensions: ["pdf"], destination: "Receipts")
        guard model.changeRules({ $0 = [rule] }) else { throw TestFailure(message: "Could not set flat destination") }
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard model.review?.plans.map(\.displayDestination) == ["Receipts/December.pdf", "Receipts/January.pdf"]
        else { throw TestFailure(message: "Expected two flat destinations") }
        try await Task.sleep(for: .seconds(4))
        rule.dateFolders = DateFolders()
        try await saveLifecycleDraft(rule)
        try key("r", 15, .command)
        try await settle()
        let expected = ["Receipts/2025/12/December.pdf", "Receipts/2026/01/January.pdf"]
        guard model.review?.plans.map(\.displayDestination) == expected, model.review?.selectedCount == 2,
              !files.fileExists(atPath: folder.appending(component: "Receipts").path)
        else { throw TestFailure(message: "Monthly preview was incorrect or wrote to disk") }
        try await Task.sleep(for: .seconds(6))
        try key("\r", 36, .command)
        try await settle()
        guard expected.allSatisfy({ files.fileExists(atPath: folder.appending(path: $0).path) })
        else { throw TestFailure(message: "Expected both monthly folders on disk") }
        try await Task.sleep(for: .seconds(5))
        print("PASS · Flat preview → read-only year/month preview → both months filed")
    }

    private func checkFolderRules(in folder: URL) async throws {
        try await checkConditionRows(in: folder)
        try await checkConditionGroups(in: folder)
        try await checkDecisionTrace(in: folder)
        try await checkDateConditions(in: folder)
        try await checkFilenamePatterns(in: folder)
        try await checkOrdinaryRename(in: folder)
        try await checkDateFolders(in: folder)
        try await checkConflictPolicy(in: folder)
        try await checkSlowTransfer(in: folder)
        try await checkAutomaticRetry(in: folder)
        try await checkWatchHealth(in: folder)
        try await checkFolderAlerts(in: folder)
        try await checkNestedFolders(in: folder)
        try await checkActions(in: folder)
        try await checkTextMatch(in: folder)
        try await checkInvoiceFields(in: folder)
        try await checkCleanup(in: folder)
        try await checkLifecycle(in: folder)
        try await checkProtectedApplication(in: folder)
    }

    private func checkConflictPolicy(in root: URL) async throws {
        let folder = root.appending(component: "Collisions")
        let output = folder.appending(component: "Filed")
        let files = FileManager.default
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        for item in ["North.pdf", "South.pdf"] {
            try Data([1]).write(to: folder.appending(component: item))
        }
        let existing = output.appending(component: "Report.pdf")
        try Data([2]).write(to: existing)
        model.add(folder)
        var rule = Rule(name: "File reports", extensions: ["pdf"], destination: "Filed")
        rule.renamePattern = "Report"
        guard model.changeRules({ $0 = [rule] }) else { throw TestFailure(message: "Could not set conflict fixture") }
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard model.review?.blockedCount == 2 else { throw TestFailure(message: "Expected default block") }
        try await Task.sleep(for: .seconds(4))
        rule.conflictPolicy = .skip
        try await saveLifecycleDraft(rule)
        try key("r", 15, .command)
        try await settle()
        guard model.review?.plans.isEmpty == true, model.review?.unmatched.count == 2
        else { throw TestFailure(message: "Expected two skipped files") }
        model.review?.displayUnmatched(true)
        try await Task.sleep(for: .seconds(4))
        rule.conflictPolicy = .unique
        model.sheet = .editor(rule)
        try await Task.sleep(for: .seconds(4))
        guard let editor = window?.attachedSheet else { throw TestFailure(message: "Conflict editor missing") }
        try key("\r", 36, target: editor)
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard model.review?.plans.map(\.displayDestination) == ["Filed/Report 2.pdf", "Filed/Report 3.pdf"],
              model.review?.selectedCount == 2, try Data(contentsOf: existing) == Data([2])
        else { throw TestFailure(message: "Expected two unique targets and unchanged original") }
        try await Task.sleep(for: .seconds(6))
        print("PASS · Block two conflicts → skip → two numbered targets without overwrite")
    }

    private func checkSlowTransfer(in root: URL) async throws {
        let folder = root.appending(component: "Transfers")
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        let source = folder.appending(component: "Lecture.pdf")
        let target = folder.appending(path: "Reading/Lecture.pdf")
        try Data("first chunk".utf8).write(to: source)
        model.add(folder)
        let rule = Rule(name: "File lecture notes", extensions: ["pdf"], destination: "Reading")
        guard model.changeRules({ $0 = [rule] }) else { throw TestFailure(message: "Missing transfer rule") }
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard model.review?.selectedCount == 1 else { throw TestFailure(message: "Expected initial manual match") }
        try await Task.sleep(for: .seconds(4))
        model.toggleWatch(includingExisting: true)
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard model.review?.blockedCount == 1 else { throw TestFailure(message: "Pending transfer was selectable") }
        try await Task.sleep(for: .seconds(3))
        guard files.fileExists(atPath: source.path), !files.fileExists(atPath: target.path)
        else { throw TestFailure(message: "Moved before the final chunk") }
        let writer = try FileHandle(forWritingTo: source)
        try writer.seekToEnd()
        try writer.write(contentsOf: Data(" + final chunk".utf8))
        try writer.close()
        try await Task.sleep(for: .milliseconds(900))
        try key("r", 15, .command)
        try await settle()
        guard model.review?.plans.first?.blockedReason?.contains("8 seconds") == true
        else { throw TestFailure(message: "Missing extended wait after another chunk") }
        try snapshot("pending-transfer")
        let deadline = ContinuousClock.now + .seconds(12)
        while !files.fileExists(atPath: target.path) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        try await settle()
        guard try Data(contentsOf: target) == Data("first chunk + final chunk".utf8),
              model.history.filter({ $0.source == "Lecture.pdf" }).count == 1
        else { throw TestFailure(message: "Expected one complete file in Reading") }
        if let id = model.folder?.id { model.router.select(id, page: .activity) }
        try await Task.sleep(for: .seconds(5))
        model.toggleWatch()
        try await settle()
        print("PASS · Unmarked slow transfer waits for the final chunk and moves once")
    }

    private func checkAutomaticRetry(in root: URL) async throws {
        let fixture = RetryWorkflowFixture(failures: 3)
        await model.open(files: fixture)
        let folder = root.appending(component: "Incoming")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        model.add(folder)
        let rule = Rule(name: "File statements", extensions: ["pdf"], destination: "Statements")
        guard model.changeRules({ $0 = [rule] }) else { throw TestFailure(message: "Missing retry rule") }
        try await settle()
        let source = folder.appending(component: "March.pdf")
        try Data([42]).write(to: source)
        try key("r", 15, .command)
        try await settle()
        guard model.review?.selectedCount == 1 else { throw TestFailure(message: "Missing preview") }
        try await Task.sleep(for: .seconds(3))
        model.toggleWatch(includingExisting: true)
        try await settle()
        let deadline = ContinuousClock.now + .seconds(22)
        while fixture.count < 3 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        guard model.history.allSatisfy({ $0.source != "March.pdf" }), FileManager.default.fileExists(atPath: source.path)
        else { throw TestFailure(message: "Retry published an intermediate operation") }
        try await settle()
        try snapshot("retrying")
        while !model.history.contains(where: { $0.source == "March.pdf" }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard fixture.count == 4, model.history.filter({ $0.source == "March.pdf" }).count == 1,
              try Data(contentsOf: folder.appending(path: "Statements/March.pdf")) == Data([42])
        else { throw TestFailure(message: "Expected a single successful automatic retry") }
        if let id = model.folder?.id { model.router.select(id, page: .activity) }
        try await Task.sleep(for: .seconds(5))
        model.toggleWatch()
        try await settle()
        await model.open()
        print("PASS · Simulated busy destination → three retries → one live move")
    }

    private func checkVolume(in root: URL) async throws {
        let fm = FileManager.default
        let name = "Field-" + UUID().uuidString.prefix(8)
        let mount = URL(filePath: "/Volumes/\(name)", directoryHint: .isDirectory)
        let folder = mount.appending(component: "Camera")
        let source = folder.appending(component: "Portrait.jpg")
        let original = root.appending(component: "original.dmg")
        let replacement = root.appending(component: "replacement.dmg")
        let local = root.appending(component: "Local")
        try fm.createDirectory(at: local, withIntermediateDirectories: false)
        model.add(local)
        let rule = Rule(name: "Collect photos", extensions: ["jpg"], destination: "Photos")
        guard let other = model.folder?.id, model.changeRules({ $0 = [rule] }) else {
            throw TestFailure(message: "Missing local watch")
        }
        model.toggleWatch(includingExisting: false)
        try await settle()
        for image in [original, replacement] {
            try await disk(["create", "-quiet", "-size", "64m", "-fs", "APFS", "-volname", String(name), image.path])
        }
        guard !fm.fileExists(atPath: mount.path) else { throw TestFailure(message: "Mount already exists") }
        try await disk(["attach", "-nobrowse", "-noautoopen", replacement.path])
        do {
            // Mount notifications can arrive before hdiutil exits. Prepare
            // the lookalike first so both paths already exist at validation.
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data([2]).write(to: source)
            try await disk(["detach", mount.path])
            try await disk(["attach", "-nobrowse", "-noautoopen", original.path])
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            model.add(folder)
            guard let watched = model.folder, watched.volumeMount == mount.path,
                  model.changeRules({ $0 = [rule] }) else { throw TestFailure(message: "No verified volume") }
            let id = watched.id
            model.toggleWatch(includingExisting: false)
            try await settle()
            try Data([1]).write(to: source)
            try await Task.sleep(for: .seconds(2))
            guard model.runtime?.pendingTransfers(in: id)["Portrait.jpg"] != nil else {
                throw TestFailure(message: "Expected pending photo before eject")
            }
            try snapshot("pending")
            try await disk(["detach", mount.path])
            try await Task.sleep(for: .seconds(5))
            try snapshot("disconnected")
            guard model.runtime?.health(id)?.disconnected == true else {
                throw TestFailure(message: "Missing drive health")
            }
            guard model.runtime?.waiting.contains(id) == true, model.active.contains(other),
                  !fm.fileExists(atPath: mount.path), try model.repository?.checkpoint(for: id) != nil else {
                throw TestFailure(message: "Missing waiting state or checkpoint")
            }
            try await disk(["attach", "-nobrowse", "-noautoopen", original.path])
            let deadline = ContinuousClock.now + .seconds(18)
            while !model.history.contains(where: { $0.folderID == id }), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            guard model.active.isSuperset(of: [other, id]),
                  try Data(contentsOf: folder.appending(path: "Photos/Portrait.jpg")) == Data([1]),
                  !fm.fileExists(atPath: source.path) else { throw TestFailure(message: "Failed to resume original") }
            model.router.select(id, page: .activity)
            try await Task.sleep(for: .seconds(5))
            try snapshot("recovered")
            try await disk(["detach", mount.path])
            try await Task.sleep(for: .seconds(1))
            try await disk(["attach", "-nobrowse", "-noautoopen", replacement.path])
            try await Task.sleep(for: .seconds(7))
            try snapshot("replacement")
            guard model.active.contains(other), !model.active.contains(id), model.folder?.watching == false,
                  model.history.filter({ $0.folderID == id }).count == 1,
                  try Data(contentsOf: source) == Data([2]),
                  !fm.fileExists(atPath: folder.appending(component: "Photos").path) else {
                throw TestFailure(message: "Replacement should be paused and untouched")
            }
            try await disk(["detach", mount.path])
        } catch {
            model.runtime?.shutdown()
            if fm.fileExists(atPath: mount.path) { try? await disk(["detach", mount.path]) }
            throw error
        }
        print("PASS · Pending photo → unmount → original resumes once → same-name replacement blocked")
    }

    private func disk(_ arguments: [String]) async throws {
        let status = try await Task.detached {
            let task = Process()
            task.executableURL = URL(filePath: "/usr/bin/hdiutil")
            task.arguments = arguments
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus
        }.value
        if status != 0 { throw TestFailure(message: "hdiutil failed \(arguments): \(status)") }
    }

    private func checkWatchHealth(in root: URL) async throws {
        let folder = root.appending(component: "Watch Inbox")
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        model.add(folder)
        let rule = Rule(name: "File receipts", extensions: ["pdf"], destination: "Receipts")
        guard let id = model.folder?.id, model.changeRules({ $0 = [rule] }) else {
            throw TestFailure(message: "Missing watch health rule")
        }
        model.toggleWatch(includingExisting: false)
        try await settle()
        try await Task.sleep(for: .seconds(4))
        let marker = folder.appending(component: "Ticket.pdf.part")
        try Data([42]).write(to: marker)
        try await Task.sleep(for: .seconds(4))
        let menu = NSMenu()
        menuNeedsUpdate(menu)
        guard let state = model.runtime?.health(id), state.transfers == 1,
              let row = menu.item(withTitle: "Review Watches")?.submenu?.items.first(where: { $0.representedObject as? UUID == id }),
              row.title.contains("Waiting for transfer"), row.title.contains("1 pending"),
              state.lastCheck != nil else { throw TestFailure(message: "Missing transfer in watch health") }
        try snapshot("transfer")
        let source = folder.appending(component: "Ticket.pdf")
        try fm.moveItem(at: marker, to: source)
        try await Task.sleep(for: .seconds(3))
        guard model.runtime?.health(id)?.settling == 1, fm.fileExists(atPath: source.path)
        else { throw TestFailure(message: "Expected settling file") }
        try snapshot("settling")
        let deadline = ContinuousClock.now + .seconds(10)
        while !model.history.contains(where: { $0.folderID == id }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        model.select(id, page: .activity)
        try await Task.sleep(for: .seconds(5))
        guard model.runtime?.health(id)?.pending == 0, model.history.filter({ $0.folderID == id }).count == 1,
              try Data(contentsOf: folder.appending(path: "Receipts/Ticket.pdf")) == Data([42]) else {
            throw TestFailure(message: "Health did not return to watching")
        }
        try snapshot("watching")
        model.toggleWatch()
        try await settle()
        print("PASS · Watching → transfer marker → settling → one receipt in Activity")
    }

    private func checkFolderAlerts(in root: URL) async throws {
        let folder = root.appending(component: "Invoice Intake")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        model.add(folder)
        let rule = Rule(name: "File invoices", extensions: ["pdf"], destination: "Invoices")
        guard let id = model.folder?.id, model.changeRules({ $0 = [rule] }) else {
            throw TestFailure(message: "Missing alert fixture")
        }
        model.toggleWatch(includingExisting: false)
        try await settle()
        model.showSettings()
        try await Task.sleep(for: .seconds(4))
        guard !model.folderAlerts.enabled else { throw TestFailure(message: "Alerts should start off") }
        try snapshot("alerts-off")
        await model.folderAlerts.setEnabled(true)
        model.folderAlerts.monitor(model)
        for name in ["April.pdf", "May.pdf"] {
            try Data([1]).write(to: folder.appending(component: name))
        }
        try await Task.sleep(for: .seconds(3))
        try snapshot("alerts-enabled")
        let deadline = ContinuousClock.now + .seconds(16)
        while model.folderAlerts.latest == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let alert = model.folderAlerts.latest, alert.folder == id,
              alert.body == "2 completed · 0 failed" else { throw TestFailure(message: "Missing private summary") }
        try await Task.sleep(for: .seconds(4))
        try snapshot("alerts-summary")
        model.openAlert(alert.identifier)
        try await settle()
        guard model.destination == .folder, model.page == .activity, model.selection == id,
              model.activityModel.rows.count == 2 else { throw TestFailure(message: "Missing Activity route") }
        try await Task.sleep(for: .seconds(4))
        try snapshot("alert-activity")
        await model.folderAlerts.setEnabled(false)
        model.toggleWatch()
        print("PASS · Opt in with simulated permission → two real moves → one private alert → Activity")
    }

    private func checkConfigurationRestore(in root: URL) async throws {
        let files = FileManager.default
        let local = root.appending(component: "Unsorted")
        let incoming = root.appending(component: "Receipts")
        let second = root.appending(component: "Contracts")
        for path in [local, incoming, second] {
            try files.createDirectory(at: path, withIntermediateDirectories: false)
        }
        model.add(local)
        try await settle()
        let original = model.config
        var portable = Configuration()
        for url in [incoming, second] {
            var folder = try WatchedFolder.selected(path: url.path)
            folder.watching = true
            folder.rules = [Rule(name: "File signed PDFs", extensions: ["pdf"], destination: "Filed")]
            portable.folders.append(folder)
        }
        try portable.setGroup(FolderGroup(name: "Business", members: Set(portable.folders.map(\.id))))
        let data = try Backup(portable, wholeConfiguration: true).encoded()
        try await Task.sleep(for: .seconds(3))
        model.showSettings()
        try await Task.sleep(for: .seconds(2))
        let draft = try ConfigurationReview(data: data, current: original, protectedPath: model.directory.path)
        model.restoreReview = draft
        try await Task.sleep(for: .seconds(4))
        guard let sheet = window?.attachedSheet else { throw TestFailure(message: "Missing restore sheet") }
        try snapshot("restore-review", target: sheet)
        for path in draft.paths {
            try draft.approve(path, selected: URL(filePath: path))
            try await Task.sleep(for: .seconds(2))
        }
        try snapshot("restore-approved", target: sheet)
        try model.applyConfiguration(draft)
        try await Task.sleep(for: .seconds(5))
        guard model.config.folders.count == 2, model.config.sidebarGroups.first?.name == "Business",
              model.active.isEmpty, try model.repository?.load() == model.config else {
            throw TestFailure(message: "Configuration did not restore paused")
        }
        try snapshot("restore-paused")
        model.showSettings()
        try await Task.sleep(for: .seconds(3))
        try model.undoConfiguration()
        try await Task.sleep(for: .seconds(4))
        guard model.config == original else { throw TestFailure(message: "Restore undo failed") }
        print("PASS · Review removed folder → approve two local folders → paused group → undo restore")
    }

    private func checkNestedFolders(in root: URL) async throws {
        let inbox = root.appending(component: "Clients")
        let client = inbox.appending(component: "Atlas")
        let files = FileManager.default
        try files.createDirectory(at: client.appending(component: "Drafts"), withIntermediateDirectories: true)
        try Data([1]).write(to: client.appending(component: "Invoice.pdf"))
        try Data([2]).write(to: client.appending(path: "Drafts/Private.pdf"))
        model.add(inbox)
        let rule = Rule(name: "File invoices", extensions: ["pdf"], destination: "Filed")
        guard model.changeRules({ $0 = [rule] }) else { throw TestFailure(message: "Missing nested rule") }
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard model.review?.plans.isEmpty == true else { throw TestFailure(message: "Depth should default to zero") }
        try await Task.sleep(for: .seconds(4))
        try snapshot("direct-only")
        model.changeDepth(1)
        try await settle()
        guard model.review?.plans.map(\.displaySource) == ["Atlas/Invoice.pdf"],
              model.review?.plans.first?.displayDestination == "Atlas/Filed/Invoice.pdf" else {
            throw TestFailure(message: "Expected exactly one nested source and destination")
        }
        try await Task.sleep(for: .seconds(5))
        try snapshot("one-level")
        try key("\r", 36, .command)
        try await settle()
        guard try Data(contentsOf: client.appending(path: "Filed/Invoice.pdf")) == Data([1]),
              model.history.first?.source == "Atlas/Invoice.pdf" else { throw TestFailure(message: "Nested move failed") }
        try await Task.sleep(for: .seconds(4))
        try snapshot("nested-move")
        try key("z", 6, .command)
        try await settle()
        guard try Data(contentsOf: client.appending(component: "Invoice.pdf")) == Data([1]),
              try Data(contentsOf: client.appending(path: "Drafts/Private.pdf")) == Data([2]) else {
            throw TestFailure(message: "Nested undo or depth limit failed")
        }
        try await Task.sleep(for: .seconds(4))
        print("PASS · Direct files only → depth one → relative preview → file and undo a nested PDF")
    }

    private func checkActions(in root: URL) async throws {
        let folder = root.appending(component: "Action sequence")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let source = folder.appending(component: "Invoice.pdf")
        let target = folder.appending(path: "Copies/Filed-Invoice.pdf")
        let bytes = Data("Invoice".utf8)
        try bytes.write(to: source)
        model.add(folder)
        var rule = Rule(name: "File a second copy", extensions: ["pdf"], destination: "Copies")
        guard model.changeRules({ $0 = [rule] }) else { throw TestFailure(message: "Could not seed move rule") }
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard model.review?.plans.first?.displayDestination == "Copies/Invoice.pdf"
        else { throw TestFailure(message: "Expected original move preview") }
        try snapshot("before")
        try await Task.sleep(for: .seconds(5))
        rule.destination = ""
        rule.orderedActions = [.init(.copy, "Copies"), .init(.rename, "Filed-")]
        model.sheet = .editor(rule)
        try await Task.sleep(for: .seconds(5))
        guard let editor = window?.attachedSheet else { throw TestFailure(message: "Missing sequence editor") }
        try key("\r", 36, target: editor)
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard let plan = model.review?.plans.first, plan.blockedReason == nil, plan.actionPreview.count == 2,
              plan.displayDestination == "Copies/Filed-Invoice.pdf" else { throw TestFailure(message: "Missing steps") }
        try snapshot("steps")
        try await Task.sleep(for: .seconds(5))
        try key("\r", 36, .command)
        try await settle()
        try snapshot("history")
        guard model.latestBatch.count == 2, try Data(contentsOf: target) == bytes, try Data(contentsOf: source) == bytes
        else { throw TestFailure(message: "Missing verified outputs · \(model.history.first?.error ?? "no error")") }
        try await Task.sleep(for: .seconds(5))
        try key("z", 6, .command)
        try await settle()
        try snapshot("undo")
        guard model.history.prefix(2).allSatisfy({ $0.undoneAt != nil }), try Data(contentsOf: source) == bytes,
              !FileManager.default.fileExists(atPath: target.path),
              !FileManager.default.fileExists(atPath: plan.destination.path)
        else { throw TestFailure(message: "Sequence undo failed · \(model.history.prefix(2).compactMap(\.undoError))") }
        try await Task.sleep(for: .seconds(5))
        print("PASS · Preview copy → prefix → verify both files → undo in reverse")
    }

    private func checkTextMatch(in root: URL) async throws {
        let inbox = root.appending(component: "Local notes")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: false)
        try Data("Invoice 104".utf8).write(to: inbox.appending(component: "April.txt"))
        try Data("Meeting notes".utf8).write(to: inbox.appending(component: "May.txt"))
        model.add(inbox)
        var rule = Rule(name: "File invoices", extensions: ["txt"], destination: "Invoices")
        guard model.changeRules({ $0 = [rule] }) else { throw TestFailure(message: "Could not seed text rule") }
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard model.review?.plans.count == 2 else { throw TestFailure(message: "Expected two metadata matches") }
        try snapshot("before")
        try await Task.sleep(for: .seconds(5))
        rule.documentMatch = DocumentMatch(term: "invoice")
        rule.documentMatch?.approval = model.folder?.selection
        model.sheet = .editor(rule)
        try await Task.sleep(for: .seconds(6))
        guard let editor = window?.attachedSheet else { throw TestFailure(message: "Missing text editor") }
        try key("\r", 36, target: editor)
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard model.review?.plans.isEmpty == true else { throw TestFailure(message: "Read while paused") }
        try snapshot("paused")
        try await Task.sleep(for: .seconds(4))
        model.toggleWatch(includingExisting: false)
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard model.review?.plans.map(\.displaySource) == ["April.txt"] else { throw TestFailure(message: "Wrong text filter") }
        try snapshot("filtered")
        try await Task.sleep(for: .seconds(5))
        try key("\r", 36, .command)
        try await settle()
        guard try Data(contentsOf: inbox.appending(path: "Invoices/April.txt")) == Data("Invoice 104".utf8),
              try Data(contentsOf: inbox.appending(component: "May.txt")) == Data("Meeting notes".utf8)
        else { throw TestFailure(message: "Wrong text action") }
        try snapshot("result")
        try await Task.sleep(for: .seconds(4))
        model.toggleWatch()
        try await settle()
        print("PASS · Metadata → pause blocks reads → approved text match → file only April")
    }

    private func checkInvoiceFields(in root: URL) async throws {
        let inbox = root.appending(component: "Invoice names")
        let source = inbox.appending(component: "April.txt")
        let target = inbox.appending(path: "2026-04-15/INV-104-April.txt")
        let bytes = Data("Invoice number: INV-104\nInvoice date: 2026-04-15".utf8)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: false)
        try bytes.write(to: source)
        model.add(inbox)
        var rule = Rule(name: "Name invoices", extensions: ["txt"], destination: "Invoices")
        rule.documentMatch = DocumentMatch(term: "invoice")
        rule.documentMatch?.approval = model.folder?.selection
        guard model.changeRules({ $0 = [rule] }) else { throw TestFailure(message: "Could not seed invoice rule") }
        try await settle()
        model.toggleWatch(includingExisting: false)
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard model.review?.plans.first?.displayDestination == "Invoices/April.txt"
        else { throw TestFailure(message: "Expected fixed invoice destination") }
        try snapshot("before")
        try await Task.sleep(for: .seconds(5))
        rule.documentMatch?.fields = [.date, .number]
        rule.documentMatch?.allowNames = true
        rule.destination = "{invoice_date}"
        rule.renamePattern = "{invoice_number}-{name}"
        model.sheet = .editor(rule)
        try await Task.sleep(for: .seconds(6))
        guard let editor = window?.attachedSheet else { throw TestFailure(message: "Missing invoice editor") }
        try key("\r", 36, target: editor)
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard let plan = model.review?.plans.first, plan.blockedReason == nil,
              plan.displayDestination == "2026-04-15/INV-104-April.txt", plan.captures.count == 2
        else { throw TestFailure(message: "Missing resolved invoice fields") }
        try snapshot("resolved")
        try await Task.sleep(for: .seconds(6))
        try key("\r", 36, .command)
        try await settle()
        guard try Data(contentsOf: target) == bytes else { throw TestFailure(message: "Missing invoice") }
        try snapshot("filed")
        try await Task.sleep(for: .seconds(5))
        try key("z", 6, .command)
        try await settle()
        guard try Data(contentsOf: source) == bytes else { throw TestFailure(message: "Invoice undo failed") }
        try await Task.sleep(for: .seconds(4))
        model.toggleWatch()
        try await settle()
        print("PASS · Fixed folder → approved date and invoice number → resolved preview → move and undo")
    }

    /// A direct reconciliation or a suspended VM alone cannot prove an OS wake.
    @MainActor
    private final class SleepObservation: NSObject {
        private var start: (ContinuousClock.Instant, SuspendingClock.Instant)?
        private(set) var asleep: Duration?

        @objc func willSleep(_ notification: Notification) {
            start = (.now, .now)
        }

        @objc func didWake(_ notification: Notification) {
            guard let (elapsed, awake) = start else { return }
            asleep = elapsed.duration(to: .now) - awake.duration(to: .now)
            start = nil
        }
    }

    private func awaitSystemWake() async throws {
        let observation = SleepObservation()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(observation, selector: #selector(SleepObservation.willSleep(_:)),
                           name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(observation, selector: #selector(SleepObservation.didWake(_:)),
                           name: NSWorkspace.didWakeNotification, object: nil)
        defer { center.removeObserver(observation) }

        // The external operator controls sleep. Never change machine power settings here.
        let marker = URL(filePath: FileManager.default.currentDirectoryPath).appending(component: "pending-arrivals")
        try Data().write(to: marker, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: marker) }
        let deadline = SuspendingClock.now + .seconds(5)
        while observation.asleep == nil && SuspendingClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25), clock: .suspending)
        }
        guard let asleep = observation.asleep, asleep >= .seconds(8) else {
            throw TestFailure(message: "No verified macOS sleep and wake lasting at least eight seconds while files were pending.")
        }
        print("Observed macOS sleep and wake lasting \(asleep)")
    }

    private func checkWakeAccess(in root: URL) async throws {
        let manager = FileManager.default
        let first = root.appending(component: "Project inbox")
        let second = root.appending(component: "Other inbox")
        func start(_ url: URL) async throws -> UUID {
            try manager.createDirectory(at: url, withIntermediateDirectories: false)
            model.add(url)
            let rule = Rule(name: "File reports", extensions: ["pdf"], destination: "Filed")
            guard model.changeRules({ $0 = [rule] }), let id = model.folder?.id else {
                throw TestFailure(message: "Could not seed both watches")
            }
            try await settle()
            model.toggleWatch(includingExisting: false)
            try await settle()
            return id
        }
        func wait(_ message: String, until ready: () -> Bool) async throws {
            for _ in 0..<150 {
                if ready() { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw TestFailure(message: message)
        }
        let other = try await start(second)
        let id = try await start(first)
        let transfer = first.appending(component: "Transfer.pdf")
        try Data("Ready".utf8).write(to: first.appending(component: "Ready.pdf"))
        try Data("First".utf8).write(to: transfer)
        try await wait("Missing pending arrivals") { model.runtime?.pendingTransfers(in: id).count == 2 }
        try key("r", 15, .command)
        try await settle()
        try snapshot("pending")
        guard model.review?.blockedCount == 2 else { throw TestFailure(message: "Expected both files held") }
        if ProcessInfo.processInfo.environment["TEST_GUEST_SLEEP"] == "1" {
            try await awaitSystemWake()
        } else {
            try await Task.sleep(for: .seconds(2))
            model.runtime?.reconcileAfterWake()
        }
        guard model.runtime?.pendingTransfers(in: id).count == 2,
              try Data(contentsOf: transfer) == Data("First".utf8),
              try Data(contentsOf: first.appending(component: "Ready.pdf")) == Data("Ready".utf8)
        else { throw TestFailure(message: "A pending file moved too early") }
        let writer = try FileHandle(forWritingTo: transfer)
        try writer.seekToEnd()
        let lastWrite = SuspendingClock.now
        try writer.write(contentsOf: Data(" and last".utf8))
        try writer.close()
        try await wait("Did not extend transfer") { model.runtime?.pendingTransfers(in: id)["Transfer.pdf"] == 8 }
        try key("r", 15, .command)
        try await settle()
        try snapshot("extended")
        try await wait("Transfer did not finish") {
            model.history.contains { $0.folderID == id && $0.source == "Transfer.pdf" && $0.canUndo }
        }
        guard lastWrite.duration(to: .now) >= .seconds(8) else {
            throw TestFailure(message: "Transfer moved before the extended quiet interval")
        }
        try await wait("Missed a pending file") {
            model.history.filter { $0.folderID == id && $0.canUndo }.count == 2
        }
        guard try Data(contentsOf: first.appending(path: "Filed/Transfer.pdf")) == Data("First and last".utf8),
              try Data(contentsOf: first.appending(path: "Filed/Ready.pdf")) == Data("Ready".utf8)
        else { throw TestFailure(message: "Incomplete bytes after reconciliation") }
        model.router.select(id, page: .activity)
        try await Task.sleep(for: .seconds(4))
        try snapshot("settled")
        let mode = try manager.attributesOfItem(atPath: first.path)[.posixPermissions] as? NSNumber ?? 448
        defer { try? manager.setAttributes([.posixPermissions: mode], ofItemAtPath: first.path) }
        try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: first.path)
        model.runtime?.reconcileAfterWake()
        try await wait("Revoked access did not pause the watch") { model.folder?.watching == false }
        guard model.runtime?.active.contains(other) == true else { throw TestFailure(message: "Unrelated folder stopped") }
        try snapshot("denied")
        try Data("Other".utf8).write(to: second.appending(component: "Other.pdf"))
        try await wait("Other watch lost its arrival") { model.history.contains { $0.folderID == other && $0.canUndo } }
        try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: first.path)
        model.toggleWatch(includingExisting: false)
        try await settle()
        try Data("Back".utf8).write(to: first.appending(component: "Restored.pdf"))
        try await wait("Restored watch missed a new arrival") { model.history.contains { $0.folderID == id && $0.source == "Restored.pdf" && $0.canUndo } }
        model.runtime?.reconcileAfterWake()
        try await Task.sleep(for: .seconds(4))
        try snapshot("recovered")
        guard model.history.filter({ $0.folderID == id || $0.folderID == other }).count == 4,
              try Data(contentsOf: second.appending(path: "Filed/Other.pdf")) == Data("Other".utf8),
              try Data(contentsOf: first.appending(path: "Filed/Restored.pdf")) == Data("Back".utf8)
        else { throw TestFailure(message: "Missed or repeated a move") }
        model.toggleWatch()
        model.select(other)
        model.toggleWatch()
        try await settle()
        print("PASS · Pending arrival and transfer → reconcile → deny and restore folder access → four moves once")
    }

    private func checkOrdinaryRename(in root: URL) async throws {
        let folder = root.appending(component: "Reports")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let source = folder.appending(component: "Résumé.pdf")
        let target = folder.appending(component: "Reviewed-Résumé.pdf")
        let bytes = Data("Report".utf8)
        try bytes.write(to: source)
        model.add(folder)
        var rule = Rule(name: "Mark reviewed reports", extensions: ["pdf"], destination: "Filed", prefix: "Reviewed-")
        guard model.changeRules({ $0 = [rule] }) else { throw TestFailure(message: "Could not seed move rule") }
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard model.review?.plans.first?.displayDestination == "Filed/Reviewed-Résumé.pdf"
        else { throw TestFailure(message: "Expected original move preview") }
        try await Task.sleep(for: .seconds(4))
        rule.renameInPlace = true
        rule.destination = ""
        model.sheet = .editor(rule)
        try await Task.sleep(for: .seconds(4))
        guard let editor = window?.attachedSheet else { throw TestFailure(message: "Missing rename editor") }
        try key("\r", 36, target: editor)
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard let plan = model.review?.plans.first, plan.blockedReason == nil,
              plan.displayDestination == target.lastPathComponent,
              plan.destination.deletingLastPathComponent().path == plan.source.deletingLastPathComponent().path
        else { throw TestFailure(message: "Expected in-place rename, got \(model.review?.plans.first?.displayDestination ?? "no plan") · \(model.review?.plans.first?.blockedReason ?? "no block")") }
        try await Task.sleep(for: .seconds(4))
        try key("\r", 36, .command)
        try await settle()
        guard model.history.first?.canUndo == true, try Data(contentsOf: target) == bytes,
              !FileManager.default.fileExists(atPath: source.path) else { throw TestFailure(message: "Rename failed") }
        try await Task.sleep(for: .seconds(4))
        try key("z", 6, .command)
        try await settle()
        guard model.history.first?.undoneAt != nil, try Data(contentsOf: source) == bytes,
              !FileManager.default.fileExists(atPath: target.path) else { throw TestFailure(message: "Rename undo failed") }
        try await Task.sleep(for: .seconds(4))
        print("PASS · Rename an ordinary PDF in place → Activity → undo")
    }

    private func checkFilenamePatterns(in root: URL) async throws {
        let folder = root.appending(component: "Invoices")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in ["Invoice-Atlas-042.pdf", "Invoice-Metro-205.pdf"] {
            try Data([1]).write(to: folder.appending(component: name))
        }
        model.add(folder)
        var rule = Rule(name: "File invoices", extensions: ["pdf"], destination: "Finance")
        guard model.changeRules({ $0 = [rule] }) else { throw TestFailure(message: "Failed to set initial rule") }
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard model.review?.plans.map(\.displayDestination) == ["Finance/Invoice-Atlas-042.pdf", "Finance/Invoice-Metro-205.pdf"]
        else { throw TestFailure(message: "Expected plain filenames before extraction") }
        try await Task.sleep(for: .seconds(4))
        rule.filenamePattern = FilenamePattern("Invoice-{project}-{number}")
        rule.destination = "{project}"
        rule.renamePattern = "{number}-{project}"
        model.sheet = .editor(rule)
        try await Task.sleep(for: .seconds(5))
        guard let editor = window?.attachedSheet else { throw TestFailure(message: "Missing pattern editor") }
        try key("\r", 36, target: editor)
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard let review = model.review, review.selectedCount == 2,
              review.plans.first?.captures == ["project": "Atlas", "number": "042"],
              review.plans.map(\.displayDestination) == ["Atlas/042-Atlas.pdf", "Metro/205-Metro.pdf"]
        else { throw TestFailure(message: "Expected two separate project folders and filenames") }
        try await Task.sleep(for: .seconds(6))
        print("PASS · Extract two fields → reuse them in the filename and subfolder")
    }

    private func checkDateConditions(in root: URL) async throws {
        let folder = root.appending(component: "Reading")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in ["Notes.pdf", "Unopened.pdf"] {
            try Data([1]).write(to: folder.appending(component: name))
        }
        let notes = folder.appending(component: "Notes.pdf")
        var date = timespec(tv_sec: 1_735_732_800, tv_nsec: 0)
        guard setxattr(notes.path, "com.apple.lastuseddate#PS", &date, MemoryLayout<timespec>.size, 0, 0) == 0 else {
            throw TestFailure(message: "Could not create date evidence for the fixture")
        }
        model.add(folder)
        var opened = RuleCondition(.date)
        opened.date = DateCondition(source: .opened, comparison: .before, value: "2026-01-01")
        var schedule = RuleCondition(.date)
        schedule.date = DateCondition(source: .current, comparison: .later, value: "00:00")
        var rule = Rule(name: "Archive past reading", extensions: ["pdf"], destination: "Books")
        guard model.changeRules({ $0 = [rule] }) else { throw TestFailure(message: "Failed to set initial PDF rule") }
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard model.review?.selectedCount == 2 else { throw TestFailure(message: "Expected two PDFs before date filters") }
        try await Task.sleep(for: .seconds(3))
        rule.additionalConditions = [opened, schedule]
        try await settle()
        model.sheet = .editor(rule)
        try await Task.sleep(for: .milliseconds(5200))
        guard let editor = window?.attachedSheet else { throw TestFailure(message: "Date editor did not open") }
        try snapshot("date-checks", target: editor)
        try key("\r", 36, target: editor)
        try await settle()
        try key("r", 15, .command)
        try await settle()
        guard let review = model.review, review.selectedCount == 1, review.plans.first?.displaySource == "Notes.pdf",
              let skipped = review.unmatched.first, skipped.name == "Unopened.pdf", skipped.stoppedBy == rule.id else {
            throw TestFailure(message: "Expected one known date and one unavailable date")
        }
        try await Task.sleep(for: .milliseconds(3500))
        review.displayUnmatched(true)
        try await settle()
        try key("i", 34, .command)
        try await Task.sleep(for: .milliseconds(4900))
        guard let trace = window?.attachedSheet else { throw TestFailure(message: "Missing date explanation") }
        try key("\r", 36, target: trace)
        try await settle()
        print("PASS · Opened before a date + local time → missing last-opened date held for review")
    }

    private func checkDecisionTrace(in root: URL) async throws {
        let folder = root.appending(component: "Paperwork")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let source = folder.appending(component: "Invoice-May.pdf")
        try Data([42]).write(to: source)
        model.add(folder)
        var group = RuleCondition(.group)
        group.match = .any
        group.children = [RuleCondition(.filename, text: "Invoice"), RuleCondition(.filename, text: "Receipt")]
        var invoices = Rule(name: "File invoices and receipts", extensions: ["pdf"], destination: "Finance")
        invoices.additionalConditions = [group]
        let photos = Rule(name: "Photos", extensions: ["jpg"], destination: "Pictures")
        let fallback = Rule(name: "Other PDFs", extensions: ["pdf"], destination: "Other")
        guard model.changeRules({ $0 = [photos, invoices, fallback] }) else {
            throw TestFailure(message: "Could not prepare trace rules")
        }
        try await settle()
        try key("r", 15, .command)
        try await settle()
        try await Task.sleep(for: .milliseconds(1400))
        guard let review = model.review, let plan = review.plans.first, plan.ruleID == invoices.id else {
            throw TestFailure(message: "Expected a winning invoice rule")
        }
        try key("i", 34, .command)
        try await Task.sleep(for: .milliseconds(1300))
        guard let details = window?.attachedSheet else { throw TestFailure(message: "Why did not open") }
        try snapshot("rule-decisions", target: details)
        try await Task.sleep(for: .milliseconds(3500))
        try key("\r", 36, target: details)
        try await settle()
        guard model.review === review, review.isSelected(plan), try Data(contentsOf: source) == Data([42]) else {
            throw TestFailure(message: "Opening a trace must not change selections or move files")
        }
        try await Task.sleep(for: .milliseconds(850))
        print("PASS · Preview → Why → winning and skipped rules → unchanged selection and source")
    }

    private func checkConditionGroups(in root: URL) async throws {
        let folder = root.appending(component: "Finance")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in ["Invoice.pdf", "Receipt.pdf", "Notes.pdf", "Invoice.txt"] {
            try Data([1]).write(to: folder.appending(component: name))
        }
        model.add(folder)
        var rule = Rule(name: "Invoices or receipts", extensions: ["pdf"], destination: "Filed")
        rule.additionalConditions = [RuleCondition(.filename, text: "Invoice"), RuleCondition(.filename, text: "Receipt")]
        try await settle()
        model.sheet = .editor(rule)
        try await Task.sleep(for: .milliseconds(2500))
        guard let editor = window?.attachedSheet else { throw TestFailure(message: "Group editor did not open") }
        try key("g", 5, [.shift, .command], target: editor)
        try await Task.sleep(for: .milliseconds(2400))
        try snapshot("condition-groups", target: editor)
        try key("\r", 36, target: editor)
        try await settle()
        guard let group = model.folder?.rules.first?.additionalConditions?.first,
              group.match == .any, group.children == rule.additionalConditions else {
            throw TestFailure(message: "Group as Any did not preserve the two comparisons")
        }
        try key("r", 15, .command)
        try await settle()
        guard model.review?.selectedCount == 2,
              model.review?.unmatched.map(\.name) == ["Invoice.txt", "Notes.pdf"] else {
            throw TestFailure(message: "Group did not preserve extension and any-of semantics")
        }
        try await Task.sleep(for: .milliseconds(1800))
        print("PASS · Group as Any → save → both PDFs matched while other files stayed out")
    }

    private func checkConditionRows(in root: URL) async throws {
        let folder = root.appending(component: "Receipts")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in ["Invoice-April.pdf", "Invoice-May.pdf", "Notes-May.pdf"] {
            try Data([1]).write(to: folder.appending(component: name))
        }
        model.add(folder)
        var rule = Rule(name: "May invoices", extensions: ["pdf"], destination: "Filed")
        rule.additionalConditions = [RuleCondition(.filename, text: "Invoice")]
        try await settle()
        model.sheet = .editor(rule)
        try await Task.sleep(for: .milliseconds(1400))
        guard let editor = window?.attachedSheet else { throw TestFailure(message: "Condition editor did not open") }
        try key("n", 45, [.shift, .command], target: editor)
        try await Task.sleep(for: .milliseconds(650))
        for (letter, code) in [("m", 46), ("a", 0), ("y", 16)] {
            try key(letter, UInt16(code), target: editor)
            try await Task.sleep(for: .milliseconds(160))
        }
        try await Task.sleep(for: .milliseconds(1300))
        try snapshot("condition-rows", target: editor)
        try key("\r", 36, target: editor)
        try await settle()
        guard model.folder?.rules.first?.additionalConditions?.map(\.text) == ["Invoice", "may"] else {
            throw TestFailure(message: "Adding a second filename condition did not preserve the first")
        }
        try key("r", 15, .command)
        try await settle()
        guard model.review?.selectedCount == 1,
              model.review?.unmatched.map(\.name) == ["Invoice-April.pdf", "Notes-May.pdf"] else {
            throw TestFailure(message: "The preview did not combine both filename conditions")
        }
        try await Task.sleep(for: .milliseconds(1500))
        print("PASS · Add a repeated filename condition → save → one matching invoice in Preview")
    }

    private func checkRuleCopy(in root: URL) async throws {
        let work = root.appending(component: "Work")
        let source = root.appending(component: "Personal")
        for path in [work, source] {
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
            model.add(path)
        }
        let originals = [RuleTemplate.invoices, .screenshots].map { $0.draft(existing: []) }
        guard model.changeRules({ $0 = originals }), let target = model.config.folders.first else {
            throw TestFailure(message: "Could not prepare the rule copy")
        }
        try await settle()
        try key("k", 40, .command)
        try await settle()
        for (letter, code) in [("c", 8), ("o", 31), ("p", 35), ("y", 16)] {
            try key(letter, UInt16(code))
        }
        try await settle()
        try key("\r", 36)
        try await Task.sleep(for: .milliseconds(750))
        guard let sheet = window?.attachedSheet, case .copyRules = model.sheet else {
            throw TestFailure(message: "Copy Rules command did not open the sheet")
        }
        try snapshot("copy-rules", target: sheet)
        try key("\r", 36, target: sheet)
        try await settle()
        guard model.selection == target.id, let rules = model.folder?.rules,
              Array(rules.prefix(target.rules.count)) == target.rules,
              rules.count == target.rules.count + 2, rules.suffix(2).allSatisfy({ !$0.enabled }),
              rules.suffix(2).map(\.name) == originals.map(\.name),
              model.config.folders.last?.rules == originals else {
            throw TestFailure(message: "Direct copy changed the source, order or enabled state")
        }
        try snapshot("copied-rules")
        print("PASS · ⌘K → Copy Rules → review → disabled copies in source order")
    }

    private func checkFolderGroups() async throws {
        let folders = model.config.folders
        guard let selected = model.selection else { throw TestFailure(message: "No folder selected for grouping") }
        try key("k", 40, .command)
        try await settle()
        for (letter, code) in [("n", 45), ("e", 14), ("w", 13), (" ", 49), ("f", 3), ("o", 31)] {
            try key(letter, UInt16(code))
        }
        try await settle()
        try key("\r", 36)
        try await Task.sleep(for: .milliseconds(750))
        guard let editor = window?.attachedSheet, case .group(nil) = model.sheet else {
            throw TestFailure(message: "New folder group did not open")
        }
        try key("S", 1, .shift, target: editor)
        for (letter, code) in [("t", 17), ("u", 32), ("d", 2), ("i", 34), ("o", 31)] {
            try key(letter, UInt16(code), target: editor)
        }
        try await Task.sleep(for: .milliseconds(350))
        try key("\r", 36, target: editor)
        try await settle()
        guard let group = model.config.sidebarGroups.first, group.name == "Studio", group.members == [selected] else {
            throw TestFailure(message: "Creating a group lost its name or selected folder")
        }
        try snapshot("folder-group")
        try await searchAndRun([("c", 8), ("o", 31), ("l", 37), ("l", 37)])
        guard model.config.sidebarGroups.first?.collapsed == true else {
            throw TestFailure(message: "Collapse Group failed")
        }
        try snapshot("collapsed-group")
        try await searchAndRun([("e", 14), ("x", 7), ("p", 35), ("a", 0), ("n", 45)])
        try await settle()
        guard model.config.sidebarGroups == [group], model.config.folders == folders, model.selection == selected else {
            throw TestFailure(message: "Expanding a group changed the folders or selection")
        }
        print("PASS · ⌘K → create group → collapse → expand with unchanged folders")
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

    private func checkExistingApplicationArchives() async throws {
        let cleaner = model.appCleaner
        let files = FileManager.default
        guard let fixture = model.cleanerFixtureRoot else { throw TestFailure(message: "Missing legacy archive fixture") }
        let original = fixture.appending(path: "Applications/Archive Probe.app")
        let bundleID = "org.fixture.archive"
        let contents = original.appending(component: "Contents")
        let executable = contents.appending(path: "MacOS/ArchiveProbe")
        let executableBytes = Data("#!/bin/sh\nexit 0\n".utf8)
        try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListEncoder().encode(["CFBundleIdentifier": bundleID, "CFBundleName": "Archive Probe",
            "CFBundleShortVersionString": "1.2", "CFBundleVersion": "7", "CFBundleExecutable": "ArchiveProbe"])
            .write(to: contents.appending(component: "Info.plist"))
        try executableBytes.write(to: executable)
        try files.setAttributes([.posixPermissions: 0o750], ofItemAtPath: executable.path)
        let support = fixture.appending(path: "Home/Library/Application Support/" + bundleID)
        try files.createDirectory(at: support, withIntermediateDirectories: true)
        let database = support.appending(component: "History.db")
        let personalBytes = Data("Separate personal database".utf8)
        try personalBytes.write(to: database)
        cleaner.cancelReview()
        cleaner.dismissDropWarnings()
        cleaner.mode = .applications
        cleaner.search = ""
        model.showAppCleaner()
        model.refreshAppCleaner()
        try await waitForCleaner("archive fixture inventory") {
            !cleaner.isBusy && cleaner.apps.contains { $0.bundleID == bundleID }
        }
        guard !cleaner.archiveSectionAvailable, !cleaner.availableModes.contains(.backups),
              !model.commandChoices.contains(where: { $0.title == "Existing Archives" }),
              let application = cleaner.apps.first(where: { $0.bundleID == bundleID }) else {
            throw TestFailure(message: "A fresh installation exposed archive management, or the synthetic app is missing")
        }
        try snapshot("cleaner-without-archive-section")
        let entry = try await model.seedLegacyArchiveFixture(application)
        guard cleaner.archiveSectionAvailable, entry.isVerified, files.fileExists(atPath: entry.archiveURL.path),
              model.config.applicationBackupProtectedRoots.contains(entry.root.url.path) else {
            throw TestFailure(message: "An existing verified v2.7 archive was not recognized or protected")
        }
        try await searchAndRun([("a", 0), ("r", 15), ("c", 8), ("h", 4), ("i", 34), ("v", 9), ("e", 14), ("s", 1)])
        try await waitForCleaner("existing archives view") { cleaner.mode == .backups && !cleaner.isBusy }
        try snapshot("existing-archives")
        model.sendCleanerAction(.verifyBackup(entry.id))
        try await waitForCleaner("existing archive integrity verification") {
            !cleaner.isBusy && cleaner.backupCatalog?.entries.first?.isVerified == true && cleaner.message == "Archive verification passed."
        }
        model.sendCleanerAction(.reviewBackupRestore(entry.id))
        try await waitForCleaner("occupied existing archive restore preview") { self.window?.attachedSheet != nil && cleaner.backupReview != nil && !cleaner.isBusy }
        guard let blocked = cleaner.backupReview, case .restore(let blockedReview) = blocked.action,
              !blockedReview.canRestore, let blockedSheet = window?.attachedSheet else {
            throw TestFailure(message: "Restoration offered to overwrite an existing application")
        }
        try snapshot("existing-archive-restore-conflict", target: blockedSheet)
        try key("\u{1b}", 53, target: blockedSheet)
        try await waitForCleaner("close occupied restore preview") { self.window?.attachedSheet == nil && cleaner.backupReview == nil }
        let detached = fixture.appending(component: ".Detached Archive Probe.app")
        try files.moveItem(at: original, to: detached)
        model.sendCleanerAction(.reviewBackupRestore(entry.id))
        try await waitForCleaner("vacant existing archive restore preview") { self.window?.attachedSheet != nil && cleaner.backupReview != nil && !cleaner.isBusy }
        guard let restore = cleaner.backupReview, case .restore(let restoreReview) = restore.action,
              restoreReview.canRestore, SmartDeleteTrashRoot.sameLocation(restoreReview.destination, original),
              let restoreSheet = window?.attachedSheet, let restoreSize = restoreSheet.contentView?.bounds.size else {
            throw TestFailure(message: "The old archive did not offer restoration to the original vacant path")
        }
        try snapshot("existing-archive-restore", target: restoreSheet)
        try click(NSPoint(x: restoreSize.width - 98, y: 34), target: restoreSheet)
        try await waitForCleaner("existing application restoration") {
            !cleaner.isBusy && cleaner.backupCatalog?.history.contains { $0.kind == .restore && $0.outcome == .committed } == true
        }
        let permissions = try files.attributesOfItem(atPath: executable.path)[.posixPermissions] as? NSNumber
        guard try Data(contentsOf: executable) == executableBytes, permissions?.intValue == 0o750,
              files.fileExists(atPath: entry.archiveURL.path), files.fileExists(atPath: detached.path),
              try Data(contentsOf: database) == personalBytes else {
            throw TestFailure(message: "Restoration changed metadata, retained archive or personal data")
        }
        model.sendCleanerAction(.reviewBackupRemoval(entry.id))
        try await waitForCleaner("legacy archive removal preview") { self.window?.attachedSheet != nil && cleaner.backupReview != nil && !cleaner.isBusy }
        guard let removal = cleaner.backupReview, case .remove(let removeReview) = removal.action,
              removeReview.entry.id == entry.id, let removeSheet = window?.attachedSheet,
              let removeSize = removeSheet.contentView?.bounds.size else { throw TestFailure(message: "Missing exact archive removal preview") }
        try snapshot("existing-archive-removal", target: removeSheet)
        try click(NSPoint(x: removeSize.width - 111, y: 34), target: removeSheet)
        try await waitForCleaner("last archive removed and section closed") {
            !cleaner.isBusy && cleaner.backupCatalog?.entries.first?.isRemoved == true && !cleaner.archiveSectionAvailable && cleaner.mode == .activity
        }
        guard !cleaner.availableModes.contains(.backups), !files.fileExists(atPath: entry.directoryURL.path),
              files.fileExists(atPath: removeReview.trashURL.path), try Data(contentsOf: executable) == executableBytes,
              try Data(contentsOf: database) == personalBytes, model.config.applicationBackupProtectedRoots.contains(entry.root.url.path) else {
            throw TestFailure(message: "Removing the old archive affected the installed application, data, or retained root protection")
        }
        try snapshot("existing-archive-activity")
        print("PASS · fresh Cleaner hides Archives → legacy record restores Archives → verify → occupied restore blocked → exact restore preserves metadata and personal data → reviewed removal hides empty section")
    }

    private func checkApplicationHealth() async throws {
        let cleaner = model.appCleaner
        let files = FileManager.default
        guard let fixture = model.cleanerFixtureRoot, let processes = model.healthFixtureProcesses else {
            throw TestFailure(message: "Missing isolated Health process fixture")
        }
        defer { processes.stop() }
        let bundleID = "org.healthfixture.probe"
        let app = fixture.appending(path: "Applications/Health Probe.app")
        let info = app.appending(path: "Contents/Info.plist")
        let executable = app.appending(path: "Contents/MacOS/sqlite3")
        try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: URL(fileURLWithPath: "/usr/bin/sqlite3"), to: executable)
        try PropertyListEncoder().encode(["CFBundleIdentifier": bundleID, "CFBundleName": "Health Probe",
            "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1", "CFBundleExecutable": "sqlite3"])
            .write(to: info)
        let library = fixture.appending(path: "Home/Library")
        let support = library.appending(path: "Application Support/" + bundleID)
        try files.createDirectory(at: support, withIntermediateDirectories: true)
        let database = support.appending(component: "History.db")
        let fact = try processes.start(app: app, executable: executable, database: database, bundleID: bundleID)
        let deadline = ContinuousClock.now + .seconds(12)
        var openDatabase = false
        while ContinuousClock.now < deadline && !openDatabase {
            if files.fileExists(atPath: database.path) {
                let evidence = try await ApplicationOpenFileInspector.inspect(processIDs: [fact.processID], authorizedRoots: [support])
                openDatabase = evidence.paths.contains { SmartDeleteTrashRoot.sameLocation($0, database) }
            }
            if !openDatabase { try await Task.sleep(for: .milliseconds(150)) }
        }
        guard openDatabase, files.fileExists(atPath: database.path + "-wal"), files.fileExists(atPath: database.path + "-shm") else {
            throw TestFailure(message: "The synthetic SQLite process did not hold a real database and its WAL/SHM files open")
        }
        let trash = fixture.appending(component: ".Trash")
        let trashed = trash.appending(component: bundleID)
        try files.moveItem(at: support, to: trashed)
        let trashedDatabase = trashed.appending(component: "History.db")
        let historical = trash.appending(path: "Unrelated History/" + bundleID)
        try files.createDirectory(at: historical, withIntermediateDirectories: true)
        let unrelated = historical.appending(component: "History.db")
        let unrelatedBytes = Data("Unrelated historical fixture".utf8)
        try unrelatedBytes.write(to: unrelated)
        try await searchAndRun([("a", 0), ("p", 35), ("p", 35), (" ", 49), ("h", 4), ("e", 14), ("a", 0), ("l", 37), ("t", 17), ("h", 4)])
        try await waitForCleaner("Health application inventory") { !cleaner.isBusy && cleaner.apps.contains { $0.bundleID == bundleID && $0.running } }
        guard let target = cleaner.apps.first(where: { $0.bundleID == bundleID }) else { throw TestFailure(message: "Running Health fixture is missing") }
        model.sendCleanerAction(.inspectHealth(target))
        try await waitForCleaner("initial scoped Health scan") { !cleaner.isBusy && cleaner.healthScan != nil }
        guard let unapproved = cleaner.healthScan, unapproved.scope.library == nil, unapproved.scope.trashRoots.isEmpty,
              unapproved.recoveryCandidates.isEmpty,
              !unapproved.findings.contains(where: { $0.kind == .activeTrashDatabase || $0.kind == .activeTrashData }) else {
            throw TestFailure(message: "App Health observed Trash activity without session approval")
        }
        try snapshot("health-unapproved")
        model.approveHealthLibrary(library)
        try await waitForCleaner("explicit Health Library approval") { !cleaner.isBusy && cleaner.healthScan?.scope.library != nil }
        model.approveHealthTrash([trash])
        try await waitForCleaner("active database in approved Trash") {
            !cleaner.isBusy && cleaner.healthScan?.findings.contains { $0.kind == .activeTrashDatabase || $0.kind == .activeTrashData } == true
        }
        try snapshot("health-active-database")
        guard let scan = cleaner.healthScan, scan.recoveryCandidates.count == 1,
              let candidate = scan.recoveryCandidates.first,
              SmartDeleteTrashRoot.sameLocation(candidate.sourceURL, trashed),
              SmartDeleteTrashRoot.sameLocation(candidate.destinationURL, support),
              candidate.openedPaths.contains(where: { path in
                  [trashedDatabase, URL(fileURLWithPath: trashedDatabase.path + "-wal"), URL(fileURLWithPath: trashedDatabase.path + "-shm")]
                      .contains { SmartDeleteTrashRoot.sameLocation($0, path) }
              }),
              !cleaner.preferences.smartDeleteEnabled else {
            let scan = cleaner.healthScan
            let direct = try await ApplicationOpenFileInspector.inspect(processIDs: [fact.processID], authorizedRoots: [trash])
            print("Health fixture scan complete: " + String(describing: scan?.complete) + "; candidate count: " + String(scan?.recoveryCandidates.count ?? 0))
            for finding in scan?.findings ?? [] { print("Health fixture finding: " + finding.kind.rawValue + " · " + finding.explanation + " · " + finding.evidence.joined(separator: ", ")) }
            for candidate in scan?.recoveryCandidates ?? [] { print("Candidate: " + candidate.sourceURL.path + " → " + candidate.destinationURL.path + " · " + candidate.openedPaths.map(\.path).joined(separator: ", ")) }
            print("Direct fixture lsof status: " + String(describing: direct.status) + " · paths: " + direct.paths.map(\.path).sorted().joined(separator: ", "))
            throw TestFailure(message: "Health did not identify only the actively used, exact missing application data destination")
        }
        try await checkHealthRecovery(candidate: candidate, support: support, trashed: trashed,
                                      database: database, unrelated: unrelated, unrelatedBytes: unrelatedBytes, fixture: fixture)
        print("PASS · App Health → separate Library and Trash approval → real SQLite database active in Trash → normal quit → explicit original path confirmation → conflict blocked → exact whole-directory recovery and Activity")
    }

    private func checkHealthRecovery(candidate: ApplicationHealthRecoveryCandidate, support: URL, trashed: URL,
                                     database: URL, unrelated: URL, unrelatedBytes: Data, fixture: URL) async throws {
        let cleaner = model.appCleaner
        let files = FileManager.default
        guard let healthWindow = window, let healthSize = healthWindow.contentView?.bounds.size else {
            throw TestFailure(message: "Missing App Health window")
        }
        try click(NSPoint(x: healthSize.width - 104, y: healthSize.height - 345), target: healthWindow)
        try await waitForCleaner("Health recovery while database is open") { self.window?.attachedSheet != nil && cleaner.healthReview != nil && !cleaner.isBusy }
        guard let running = cleaner.healthReview, running.value.requiresQuit, running.value.canQuit, !running.value.canRestore,
              let runningSheet = window?.attachedSheet else { throw TestFailure(message: "Active database was not protected by the restore preview") }
        try snapshot("health-recovery-running", target: runningSheet)
        try click(NSPoint(x: 94, y: 34), target: runningSheet)
        try await waitForCleaner("normal quit and reviewed destination") {
            self.window?.attachedSheet != nil && !cleaner.isBusy && cleaner.healthReview?.id != running.id
        }
        if let sheet = window?.attachedSheet { try snapshot("health-recovery-after-quit", target: sheet) }
        guard let ready = cleaner.healthReview, ready.value.canRestore, let readySheet = window?.attachedSheet,
              let readySize = readySheet.contentView?.bounds.size, ready.id != running.id,
              model.healthFixtureProcesses?.current().isEmpty == true else {
            throw TestFailure(message: "App Health failed to re-review the exact directory after the synthetic app quit. " + (cleaner.healthReview?.value.protectionReason ?? cleaner.message ?? "No feedback"))
        }
        try snapshot("health-recovery-confirm-location", target: readySheet)
        try click(NSPoint(x: readySize.width - 74, y: 34), target: readySheet)
        try await Task.sleep(for: .milliseconds(250))
        guard window?.attachedSheet === readySheet, files.fileExists(atPath: trashed.path), cleaner.healthCatalog?.pending == nil else {
            throw TestFailure(message: "Recovery continued without explicit confirmation of the original location")
        }

        try files.createDirectory(at: support, withIntermediateDirectories: false)
        let newer = Data("Newer configuration must survive".utf8)
        try newer.write(to: database)
        try click(NSPoint(x: 34, y: 70), target: readySheet)
        try await Task.sleep(for: .milliseconds(150))
        try click(NSPoint(x: readySize.width - 74, y: 34), target: readySheet)
        try await waitForCleaner("new original destination conflict") { self.window?.attachedSheet == nil && !cleaner.isBusy && cleaner.healthReview == nil }
        guard try Data(contentsOf: database) == newer, files.fileExists(atPath: trashed.path),
              cleaner.healthCatalog?.history.contains(where: { $0.outcome == .restored }) != true else {
            throw TestFailure(message: "Late destination conflict overwrote existing data or moved the Trash source")
        }
        let conflict = fixture.appending(component: "Preserved Newer Configuration")
        try files.moveItem(at: support, to: conflict)
        let expectedNames = try files.contentsOfDirectory(atPath: trashed.path).sorted()
        let expectedBytes = try Dictionary(uniqueKeysWithValues: expectedNames.map { name in
            (name, try Data(contentsOf: trashed.appending(component: name)))
        })
        model.sendCleanerAction(.reviewHealthRecovery(candidate))
        try await waitForCleaner("review same quiescent candidate after conflict") {
            self.window?.attachedSheet != nil && !cleaner.isBusy && cleaner.healthReview?.value.canRestore == true
        }
        guard let finalSheet = window?.attachedSheet, let finalSize = finalSheet.contentView?.bounds.size else {
            throw TestFailure(message: "Missing confirmed original path recovery sheet")
        }
        try click(NSPoint(x: 34, y: 70), target: finalSheet)
        try await Task.sleep(for: .milliseconds(150))
        try click(NSPoint(x: finalSize.width - 74, y: 34), target: finalSheet)
        try await waitForCleaner("whole application data recovery") {
            !cleaner.isBusy && cleaner.healthCatalog?.history.contains { $0.outcome == .restored } == true
        }
        guard !files.fileExists(atPath: trashed.path), try files.contentsOfDirectory(atPath: support.path).sorted() == expectedNames,
              try Data(contentsOf: conflict.appending(component: "History.db")) == newer,
              try Data(contentsOf: unrelated) == unrelatedBytes,
              let activity = cleaner.healthCatalog?.history.first(where: { $0.outcome == .restored }),
              activity.confirmedOriginalLocation, SmartDeleteTrashRoot.sameLocation(activity.plan.destinationURL, support),
              activity.receipt != nil else { throw TestFailure(message: "Recovery moved the wrong directory, lost a related file, or lacked a verified receipt") }
        for (name, bytes) in expectedBytes {
            guard try Data(contentsOf: support.appending(component: name)) == bytes else {
                throw TestFailure(message: "Recovery changed database or companion-file bytes")
            }
        }
        let query = Process()
        let output = Pipe()
        query.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        query.arguments = ["-readonly", database.path, "SELECT value FROM records;"]
        query.standardOutput = output
        query.standardError = FileHandle.nullDevice
        try query.run()
        query.waitUntilExit()
        guard query.terminationStatus == 0,
              String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "health fixture" else {
            throw TestFailure(message: "Recovered SQLite data was unreadable")
        }
        try snapshot("health-recovery-activity")
        model.showAppHealth()
        try await waitForCleaner("post-recovery App Health") { !cleaner.isBusy && cleaner.healthScan != nil }
        model.revokeHealthTrash(candidate.trashRoot)
        try await waitForCleaner("Health Trash revocation") { !cleaner.isBusy && cleaner.healthScope?.trashRoots.isEmpty == true }
        model.revokeHealthLibrary()
        try await waitForCleaner("Health Library revocation") { !cleaner.isBusy && cleaner.healthScope?.library == nil }
        guard cleaner.healthScan?.recoveryCandidates.isEmpty == true else { throw TestFailure(message: "Revoking diagnostic access retained a recovery candidate") }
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


    private func checkLifecycle(in root: URL) async throws {
        let manager = FileManager.default
        let shots = root.appending(component: "CaptureFixture")
        try manager.createDirectory(at: shots, withIntermediateDirectories: false)
        let provisional = shots.appending(component: "fixture.png")
        let bytes = Data("Synthetic capture fixture".utf8)
        try bytes.write(to: provisional)
        let attributes = try manager.attributesOfItem(atPath: provisional.path)
        guard let creation = attributes[.creationDate] as? Date else {
            throw TestFailure(message: "Capture fixture has no original creation time.")
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let original = shots.appending(component: "Screenshot " + formatter.string(from: creation) + ".png")
        try manager.moveItem(at: provisional, to: original)
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        let canonical = shots.appending(component: formatter.string(from: creation) + "_screenshot.png")

        model.add(shots)
        try await settle()
        var rename = Rule(name: "Name captures", extensions: ["png"], destination: "")
        rename.renameInPlace = true
        rename.captureKind = .screenshot
        try await saveLifecycleDraft(rename)
        guard model.folder?.rules.first?.renameInPlace == true, model.active.isEmpty else {
            throw TestFailure(message: "Capture naming was not saved paused.")
        }
        try key("r", 15, .command)
        try await settle()
        guard model.review?.selectedPlans.map(\.displayDestination) == [canonical.lastPathComponent],
              manager.fileExists(atPath: original.path), !manager.fileExists(atPath: canonical.path) else {
            let details = model.review?.unmatched.map(\.reason).joined(separator: "\n") ?? ""
            throw TestFailure(message: "Capture rename did not appear in read-only Preview. \(details)")
        }
        try key("\r", 36, .command)
        try await settle()
        guard try Data(contentsOf: canonical) == bytes, !manager.fileExists(atPath: original.path),
              model.history.first?.canUndo == true else {
            throw TestFailure(message: "Selected capture did not rename safely.")
        }
        try key("z", 6, .command)
        try await settle()
        guard try Data(contentsOf: original) == bytes, !manager.fileExists(atPath: canonical.path),
              model.history.first?.undoneAt != nil else {
            throw TestFailure(message: "Capture rename could not be undone.")
        }
        print("PASS · capture rename editor → paused save → preview → rename → undo")

        let intake = root.appending(component: "IntakeFixture")
        try manager.createDirectory(at: intake, withIntermediateDirectories: false)
        let download = intake.appending(component: "OldDocument.pdf")
        try bytes.write(to: download)
        try manager.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -90 * 86_400)],
                                  ofItemAtPath: download.path)
        model.add(intake)
        try await settle()
        var archive = Rule(name: "Archive intake", extensions: ["pdf"], destination: "Archive")
        var age = Conditions()
        age.ageBasis = .arrival
        age.age = .older
        age.days = "60"
        archive.conditions = age
        archive.datedArchive = true
        try await saveLifecycleDraft(archive)
        try key("r", 15, .command)
        try await settle()
        guard model.review?.plans.isEmpty == true, manager.fileExists(atPath: download.path) else {
            throw TestFailure(message: "An old document became immediately eligible after arrival.")
        }
        age.age = .within
        age.days = "1"
        archive.conditions = age
        try await saveLifecycleDraft(archive)
        model.changeArchiveRetention(30)
        guard model.folder?.archiveRetentionDays == 30 && model.active.isEmpty else {
            throw TestFailure(message: "Archive review was not saved paused.")
        }
        formatter.dateFormat = "yyyy-MM-dd"
        let relative = "Archive/\(formatter.string(from: Date()))/OldDocument.pdf"
        let output = intake.appending(path: relative)
        try key("r", 15, .command)
        try await settle()
        guard model.review?.selectedPlans.map(\.displayDestination) == [relative],
              !manager.fileExists(atPath: intake.appending(component: "Archive").path) else {
            let details = model.review?.unmatched.map(\.reason).joined(separator: "\n") ?? ""
            throw TestFailure(message: "Arrival preview did not plan a dated transfer. \(details)")
        }
        try key("\r", 36, .command)
        try await settle()
        guard try Data(contentsOf: output) == bytes, !manager.fileExists(atPath: download.path),
              model.history.first?.canUndo == true else {
            throw TestFailure(message: "Dated archive transfer did not complete.")
        }
        try key("z", 6, .command)
        try await settle()
        guard try Data(contentsOf: download) == bytes, !manager.fileExists(atPath: output.path),
              model.history.first?.undoneAt != nil else {
            throw TestFailure(message: "Dated archive transfer could not be undone.")
        }
        print("PASS · arrival-age editor → paused archive review → dated preview → transfer → undo")
    }

    private func saveLifecycleDraft(_ rule: Rule) async throws {
        model.sheet = .editor(rule)
        try await Task.sleep(for: .milliseconds(850))
        guard let editor = window?.attachedSheet else {
            throw TestFailure(message: "Lifecycle rule editor did not open.")
        }
        try key("\r", 36, target: editor)
        try await Task.sleep(for: .milliseconds(600))
        guard window?.attachedSheet == nil else {
            throw TestFailure(message: "Return did not save the lifecycle rule.")
        }
        try await settle()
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
