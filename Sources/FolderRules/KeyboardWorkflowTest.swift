#if DEBUG
import AppKit
import RuleCore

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
        do {
            guard model.testing, model.failure == nil else { throw TestFailure(message: "Test store failed to open") }
            try await settle()
            try snapshot("welcome")
            let folder = directory.deletingLastPathComponent().appendingPathComponent("Inbox-\(UUID())")
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: folder) }
            let inbox = folder.appendingPathComponent("Downloads")
            try files.createDirectory(at: inbox, withIntermediateDirectories: false)
            let original = inbox.appendingPathComponent("Invoice-042.pdf")
            let output = inbox.appendingPathComponent("Invoices/Filed-Invoice-042.pdf")
            let bytes = Data("Folder Rules test fixture".utf8)
            try bytes.write(to: original)
            try bytes.write(to: inbox.appendingPathComponent("Unrelated.txt"))
            model.add(inbox)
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
            try key("n", 45, .command)
            try await Task.sleep(for: .milliseconds(550))
            guard let sheet = window.attachedSheet else {
                throw TestFailure(message: "⌘N did not present the editor")
            }
            try snapshot("editor", target: sheet)
            try key("\u{1b}", 53, target: sheet)
            try await settle()
            guard model.sheet == nil else { throw TestFailure(message: "Escape did not cancel the new rule") }
            try key("k", 40, .command)
            try await settle()
            guard model.showCommands, window.firstResponder is NSTextView else {
                throw TestFailure(message: "⌘K failed to focus the search field. First responder: \(String(describing: window.firstResponder))")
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
            guard model.page == .preview, model.selectedPlans.count == 1,
                  files.fileExists(atPath: original.path), !files.fileExists(atPath: output.path),
                  model.history.isEmpty else { throw TestFailure(message: "Return did not produce a read-only preview") }
            try snapshot("preview")
            try key("\r", 36, .command)
            try await settle()
            guard model.page == .activity, model.history.count == 1, model.history.first?.error == nil,
                  !files.fileExists(atPath: original.path), try Data(contentsOf: output) == bytes,
                  files.fileExists(atPath: inbox.appendingPathComponent("Unrelated.txt").path),
                  try model.store?.history() == model.history
            else { throw TestFailure(message: "⌘Return failed to move and record the selected file") }
            try snapshot("activity")
            try key(",", 43, .command)
            try await settle()
            guard model.settings else { throw TestFailure(message: "⌘, failed to open settings") }
            try snapshot("settings")
            try key("1", 18, .command)
            try await settle()
            try await searchAndRun([("w", 13), ("a", 0), ("t", 17), ("c", 8), ("h", 4)])
            guard model.active.count == 1 else { throw TestFailure(message: "Watcher didn’t start") }
            let next = inbox.appendingPathComponent("Invoice-043.pdf")
            try bytes.write(to: next)
            let end = ContinuousClock.now + .seconds(12)
            while model.history.count < 2 && ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(100))
            }
            guard model.history.first?.source == next.lastPathComponent, model.history.first?.error == nil,
                  try Data(contentsOf: inbox.appendingPathComponent("Invoices/Filed-Invoice-043.pdf")) == bytes
            else { throw TestFailure(message: "New arrival didn’t move automatically") }
            try await searchAndRun([("p", 35), ("a", 0), ("u", 32), ("s", 1), ("e", 14)])
            guard model.active.isEmpty, try model.store?.load().folders.first?.watching == false
            else { throw TestFailure(message: "Pause did not persist") }
            print("PASS · ⌘N → Escape → ⌘K → type prev → Return → preview → ⌘Return → move & log → ⌘, → watch → automatic move → pause")
            status = 0
        } catch {
            print("FAIL · \(error.localizedDescription)")
        }
        model.store = nil
        try? files.removeItem(at: directory)
        exit(status)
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
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: (target ?? window).windowNumber,
                context: nil, characters: string, charactersIgnoringModifiers: string,
                isARepeat: false, keyCode: keyCode) else { throw TestFailure(message: "Cannot create key event") }
            NSApp.sendEvent(event)
        }
    }

    private func settle() async throws {
        for _ in 0..<80 {
            try await Task.sleep(for: .milliseconds(100))
            if model.work == nil && window.isKeyWindow {
                try await Task.sleep(for: .milliseconds(170))
                return
            }
        }
        throw TestFailure(message: "Timed out. Run the test with an unlocked Mac desktop and allow it to focus its window.")
    }

    private func snapshot(_ name: String, target: NSWindow? = nil) throws {
        guard let path = ProcessInfo.processInfo.environment["TEST_SNAPSHOTS"],
              let view = (target ?? window).contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = bitmap.representation(using: .png, properties: [:])
        try data?.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(name).png"))
    }
}
#endif
