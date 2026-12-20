import AppKit
import Carbon.HIToolbox
import SwiftUI
import ServiceManagement
import RuleCore

@main
enum FolderRules {
    @MainActor static func main() {
        let app = NSApplication.shared
        if let identifier = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .contains(where: { $0 != NSRunningApplication.current && !$0.isTerminated }) {
            let alert = NSAlert()
            alert.messageText = "Folder Rules is already running"
            alert.informativeText = "Quit the other copy from its menu bar before opening this version. Only one copy can watch your folders."
            alert.runModal()
            return
        }
        let delegate = AppDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class CommandWindow: NSWindow {
    weak var workspace: Workspace?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, attachedSheet == nil, workspace?.handle(event) == true { return }
        super.sendEvent(event)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var status: NSStatusItem?
    private var hotkey: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private(set) var window: CommandWindow!
    private(set) var model: Workspace!
    #if DEBUG
    private let testMode = CommandLine.arguments.contains("--ui-test")
    #else
    private let testMode = false
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        let files = FileManager.default
        let directory = testMode
            ? files.temporaryDirectory.appendingPathComponent("FolderRulesUITest-\(UUID())")
            : URL.applicationSupportDirectory.appendingPathComponent("Folder Rules")
        model = Workspace(directory: directory, testing: testMode)
        setupMenu()
        if !testMode {
            setupStatusItem()
            model.hotkeyWorks = installHotkey()
        }
        window = CommandWindow(contentRect: NSRect(x: 0, y: 0, width: 916, height: 594),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                               backing: .buffered, defer: false)
        window.workspace = model
        window.title = "Folder Rules"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 810, height: 528)
        let host = NSHostingView(rootView: WorkspaceView(model: model))
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(NSSize(width: 916, height: 594))
        window.center()
        let openedByLogin = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == FourCharCode(keyAELaunchedAsLogInItem)
        if !openedByLogin || testMode { show() }
        Task {
            await model.open()
            if model.failure != nil { show() }
            #if DEBUG
            if testMode { await runKeyboardTest() }
            #endif
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if model != nil && !testMode { model.login = SMAppService.mainApp.status }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model?.work != nil { NSSound.beep(); return .terminateCancel }
        do { try model?.checkpointBeforeQuit() }
        catch {
            show()
            if model.confirm("Couldn’t save watcher state",
                "If you quit now, use Preview next time for files added while the app was closed. Existing files will stay in place in new-files-only mode.",
                "Quit Anyway") { return .terminateNow }
            return .terminateCancel
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    @objc func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
    }

    @objc func commands() { show(); model.palette() }
    @objc func settings() { show(); model.showSettings() }
    @objc func preview() { show(); model.preview() }
    @objc func toggle() { model.toggleWatch() }
    @objc func undoMove() { show(); model.undoLast() }

    // AppKit tries menu shortcuts before sending a key-down to the window.
    // Leave editing undo in the responder chain whenever a field is active.
    @objc private func dispatchUndo(_ sender: NSMenuItem) {
        guard NSApp.keyWindow === window, window.attachedSheet == nil,
              !(window.firstResponder is NSTextView), !model.showCommands, !model.settings else {
            NSApp.sendAction(Selector(("undo:")), to: nil, from: sender)
            return
        }
        if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
        model.undoLast()
    }

    private func setupMenu() {
        let bar = NSMenu()
        let appMenu = NSMenu(title: "Folder Rules")
        appMenu.addItem(withTitle: "Quit Folder Rules", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        bar.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = appMenu
        let file = NSMenu(title: "File")
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        bar.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = file
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: #selector(dispatchUndo(_:)), keyEquivalent: "z").target = self
        for (name, action, key) in [("Redo", "redo:", "Z"), ("Cut", "cut:", "x"),
                                    ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: name, action: Selector(action), keyEquivalent: key)
        }
        bar.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = bar
    }

    private func setupStatusItem() {
        let icon = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status = icon
        let image = NSImage(systemSymbolName: "folder.badge.gearshape", accessibilityDescription: "Folder Rules")
            ?? NSImage(systemSymbolName: "folder", accessibilityDescription: "Folder Rules")
        image?.isTemplate = true
        icon.button?.image = image
        icon.button?.toolTip = "Folder Rules"
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        icon.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func item(_ name: String, _ action: Selector, enabled: Bool = true) {
            let row = menu.addItem(withTitle: name, action: action, keyEquivalent: "")
            row.target = self
            row.isEnabled = enabled
        }
        let ready = !model.busy && model.sheet == nil
        let label = model.failure != nil ? "Storage unavailable" : model.work ??
            (model.issues.isEmpty ? "Watching \(model.active.count) of \(model.config.folders.count) folders" : "Folder access needs attention")
        item(label, #selector(show), enabled: false)
        item("Open Folder Rules", #selector(show))
        item(model.hotkeyWorks ? "Search Commands…     ⌃⌥⌘R" : "Search Commands…", #selector(commands), enabled: ready)
        if let folder = model.folder, model.canPreview {
            menu.addItem(.separator())
            item("Preview \(folder.title)", #selector(preview), enabled: ready)
            let actionTitle = model.active.contains(folder.id) ? "Pause " :
                (folder.includeExisting == true ? "Auto-Move Existing and New in " : "Watch New Files in ")
            item(actionTitle + folder.title, #selector(toggle), enabled: ready && model.canWatch)
        }
        if let folder = model.folder, !model.latestBatch.isEmpty {
            item("Undo Last Move in " + folder.title, #selector(undoMove), enabled: ready)
        }
        menu.addItem(.separator())
        item(model.updates.newer ? "Settings…  •  Update available" : "Settings…", #selector(settings), enabled: ready)
        menu.addItem(withTitle: "Quit Folder Rules", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            .isEnabled = model.work == nil
    }

    private func installHotkey() -> Bool {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                  key.signature == 0x4652554C, key.id == 1 else { return OSStatus(eventNotHandledErr) }
            Task { @MainActor in (NSApp.delegate as? AppDelegate)?.commands() }
            return noErr
        }, 1, &spec, nil, &eventHandler)
        guard result == noErr else { return false }
        let id = EventHotKeyID(signature: 0x4652554C, id: 1)
        return RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(cmdKey | optionKey | controlKey), id,
                                   GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &hotkey) == noErr
    }
}
