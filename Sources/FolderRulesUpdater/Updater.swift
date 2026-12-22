import AppKit
import HomebrewUpdate

/// Runs only for the duration of a user-requested update. Never install over a running copy.
@main @MainActor
enum Updater {
    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count == 3, let parent = pid_t(arguments[1]), parent > 1,
              arguments[2].wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil else { return }
        let app = URL(fileURLWithPath: arguments[0]).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        Task {
            await update(app: app, parent: parent, release: arguments[2])
            application.terminate(nil)
        }
        application.run()
    }

    private static func update(app: URL, parent: pid_t, release: String) async {
        let panel = progressPanel()
        defer { panel.orderOut(nil) }
        let deadline = ContinuousClock.now + .seconds(30)
        while kill(parent, 0) == 0 && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard kill(parent, 0) == -1, errno == ESRCH,
              let lock = UpdateLock(updating: true),
              NSRunningApplication.runningApplications(withBundleIdentifier: "local.FolderRules.app")
                .allSatisfy({ $0.isTerminated || $0 == .current }) else {
            alert("Update stopped", "Folder Rules is still running. Close any other copies and try again.")
            return
        }
        guard let install = HomebrewInstall.detect(app: app) else {
            alert("Update stopped", "Homebrew couldn’t confirm this copy. Open Folder Rules from Applications.")
            return
        }
        do {
            defer { lock.unlock() }
            try await install.upgrade(to: release)
        } catch {
            panel.orderOut(nil)
            guard let current = install.current, current.version == install.version || current.version == release else {
                alert("Couldn’t verify Folder Rules", "Check Applications for Folder Rules before trying to open it again.")
                return
            }
            alert("Homebrew reported a problem", "\(error.localizedDescription)\n\nFolder Rules \(current.version) will reopen.")
        }
        do {
            _ = try await NSWorkspace.shared.openApplication(at: app, configuration: .init())
        } catch {
            panel.orderOut(nil)
            NSWorkspace.shared.activateFileViewerSelecting([app])
            alert("Folder Rules couldn’t reopen", "Open Folder Rules in Finder. If macOS blocks the app, review the warning in System Settings → Privacy & Security.")
        }
    }

    private static func progressPanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 352, height: 84),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "Folder Rules"
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.startAnimation(nil)
        let label = NSTextField(labelWithString: "Installing the update with Homebrew…")
        let stack = NSStackView(views: [spinner, label])
        stack.spacing = 14
        stack.frame = panel.contentView!.bounds.insetBy(dx: 20, dy: 20)
        panel.contentView?.addSubview(stack)
        panel.center()
        panel.orderFrontRegardless()
        return panel
    }

    private static func alert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
