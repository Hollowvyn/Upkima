import AppKit
import UserNotifications
import HomebrewUpdate
import Carbon.HIToolbox
import SwiftUI
import ServiceManagement

public enum UpkimaApplication {
    @MainActor public static func launch() {
        #if DEBUG
        if CommandLine.arguments.contains("--ui-test") || CommandLine.arguments.contains("--ui-test-updates") {
            let directory = URL.temporaryDirectory.appending(component: "UpkimaUITest-\(UUID())")
            run(.shared, model: AppSession(directory: directory, testing: true))
            return
        }
        #endif

        guard let lock = UpdateLock(bundleIdentifier: AppBuild.bundleIdentifier) else { return }
        defer { lock.unlock() }
        let app = NSApplication.shared
        if let identifier = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .contains(where: { $0 != NSRunningApplication.current && !$0.isTerminated }) {
            let alert = NSAlert()
            alert.messageText = "\(AppBuild.name) is already running"
            alert.informativeText = "Quit the other copy from its menu bar before opening this build."
            alert.runModal()
            return
        }
        let directory = URL.applicationSupportDirectory.appending(component: AppBuild.storageDirectoryName)
        run(app, model: AppSession(directory: directory, testing: false))
    }

    @MainActor private static func run(_ app: NSApplication, model: AppSession) {
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate(model: model)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class CommandWindow: NSWindow {
    private let workspace: AppSession

    init(workspace: AppSession) {
        self.workspace = workspace
        let size = NSSize(width: 916, height: 594)
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = AppBuild.name
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        minSize = NSSize(width: 810, height: 528)
        let host = NSHostingView(rootView: WorkspaceView(model: workspace))
        host.sizingOptions = []
        contentView = host
        setContentSize(size)
        center()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, attachedSheet == nil, workspace.handle(event) { return }
        super.sendEvent(event)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var status: NSStatusItem?
    private var folderAlertRouting: FolderAlertRouting?
    private var hotkey: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    let model: AppSession
    private(set) var window: CommandWindow?
    private var lastFrame: NSRect?

    init(model: AppSession) {
        self.model = model
    }

    @objc private func volumeChanged(_ note: Notification) {
        if note.name == NSWorkspace.didWakeNotification {
            model.runtime?.reconcileAfterWake()
            #if DEBUG
            if model.testing { print("Observed macOS didWake") }
            #endif
        }
        if note.name == NSWorkspace.willUnmountNotification,
           let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
            model.volumesChanged(ejecting: url.path)
            // An eject can be cancelled without another mount notification.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                self?.model.volumesChanged()
            }
        } else { model.volumesChanged() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        for name in [NSWorkspace.willUnmountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didMountNotification, NSWorkspace.didWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(volumeChanged(_:)),
                                                               name: name, object: nil)
        }
        setupMenu()
        if !model.testing {
            AppUpdateServices.prepareNotifications()
            if Bundle.main.bundleURL.pathExtension == "app" {
                folderAlertRouting = FolderAlertRouting(center: .current())
            }
            setupStatusItem()
            model.hotkeyWorks = installHotkey()
        }
        let openedByLogin = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == FourCharCode(keyAELaunchedAsLogInItem)
        if !openedByLogin || model.testing { show() }
        Task {
            await model.open()
            if model.failure != nil { show() }
            #if DEBUG
            if model.testing {
                if CommandLine.arguments.contains("--ui-test-updates") { showAppUpdates() }
                else { await runKeyboardTest() }
            }
            #endif
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if !model.testing { model.login = SMAppService.mainApp.status }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.canQuit else {
            if model.appUpdates.isInstalling { showAppUpdates() }
            else if model.appCleaner.isMutating { showAppCleaner() }
            NSSound.beep()
            return .terminateCancel
        }
        do { try model.checkpointBeforeQuit() }
        catch {
            show()
            if model.pendingUpdate != nil {
                model.runtime?.resumeAfterCancelledQuit()
                model.pendingUpdate = nil
                model.tell("Couldn’t save watcher state. Upkima stayed open. Try again.", error: true)
                model.completed()
                return .terminateCancel
            }
            if model.confirm("Couldn’t save watcher state",
                "If you quit now, use Preview next time for files added while the app was closed. Existing files will stay in place in new-files-only mode.",
                "Quit Anyway") { return .terminateNow }
            model.runtime?.resumeAfterCancelledQuit()
            return .terminateCancel
        }
        if let release = model.pendingUpdate {
            do { try Updates.startHelper(release) }
            catch {
                try? model.repository?.saveCheckpoints([])
                model.runtime?.resumeAfterCancelledQuit()
                model.pendingUpdate = nil
                model.tell("Couldn’t start the updater. Upkima stayed open. Try again.", error: true)
                model.completed()
                show()
                return .terminateCancel
            }
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.cancelSmartDeleteForTermination()
        model.cancelDuplicateSize()
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    @objc func show() {
        NSApp.activate(ignoringOtherApps: true)
        if window == nil {
            let created = CommandWindow(workspace: model)
            created.delegate = self
            if let lastFrame, NSScreen.screens.contains(where: { $0.visibleFrame.contains(lastFrame) }) {
                created.setFrame(lastFrame, display: false)
            }
            window = created
        }
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidEndSheet(_ notification: Notification) {
        // Wait for AppKit to finish detaching the sheet. Do not activate the app,
        // take another window's responder or present a window after it closed.
        guard let parent = notification.object as? CommandWindow else { return }
        Task { @MainActor [weak self, weak parent] in
            guard let self, let parent, parent === window, parent.isVisible,
                  NSApp.isActive, NSApp.keyWindow == nil, parent.attachedSheet == nil,
                  !model.hasPresentation else { return }
            parent.makeKey()
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // A draft belongs to its sheet until the user saves or dismisses it.
        !model.hasPresentation && sender.attachedSheet == nil
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? CommandWindow, closing === window else { return }
        lastFrame = closing.frame
        model.cancelDuplicateSize()
        // ARC owns the window. Detach SwiftUI even if AppKit retains the
        // window temporarily. The workspace keeps watching and processing.
        closing.contentView = nil
        window = nil
    }

    @objc func commands() { show(); model.palette() }
    @objc func showAppUpdates() {
        show()
        model.appUpdates.send(.tabChanged(false))
        model.appUpdates.send(.searchChanged(""))
        model.showAppUpdates()
    }
    @objc func showAppCleaner() { show(); model.showAppCleaner() }
    @objc func showSmartDelete() { show(); model.showSmartDelete() }
    @objc func settings() { show(); model.showSettings() }
    @objc func preview() { show(); model.preview() }
    @objc func toggle() { model.toggleWatch() }
    @objc func undoMove() { show(); model.undoLast() }

    // AppKit tries menu shortcuts before sending a key-down to the window.
    // Leave editing undo in the responder chain whenever a field is active.
    @objc private func dispatchUndo(_ sender: NSMenuItem) {
        guard let window, NSApp.keyWindow === window, window.attachedSheet == nil,
              !(window.firstResponder is NSTextView), !model.showCommands, model.destination == .folder else {
            NSApp.sendAction(Selector(("undo:")), to: nil, from: sender)
            return
        }
        if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
        model.undoLast()
    }

    private func setupMenu() {
        let bar = NSMenu()
        let appMenu = NSMenu(title: AppBuild.name)
        appMenu.addItem(withTitle: "Quit \(AppBuild.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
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
        let symbol = AppBuild.isDebug ? "ladybug.fill" : "folder.badge.gearshape"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: AppBuild.name)
            ?? NSImage(systemSymbolName: "folder", accessibilityDescription: AppBuild.name)
        image?.isTemplate = true
        icon.button?.image = image
        if AppBuild.isDebug { icon.button?.contentTintColor = .systemPurple }
        icon.button?.toolTip = AppBuild.name
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        icon.menu = menu
    }

    @objc private func reviewWatch(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        show()
        model.select(id)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func item(_ name: String, _ action: Selector, enabled: Bool = true) {
            let row = menu.addItem(withTitle: name, action: action, keyEquivalent: "")
            row.target = self
            row.isEnabled = enabled
        }
        let ready = !model.busy && !model.hasPresentation
        let label = model.failure != nil ? "Storage unavailable" : model.progress ?? model.work ??
            (model.issues.isEmpty ? "Watching \(model.active.count) of \(model.config.folders.count) folders" : "Folder access needs attention")
        item(label, #selector(show), enabled: false)
        item("Open \(AppBuild.name)", #selector(show))
        item(model.hotkeyWorks ? "Search Commands…     \(AppBuild.shortcut)" : "Search Commands…", #selector(commands), enabled: ready)
        let watches = NSMenu()
        for folder in model.config.folders {
            guard let sample = model.runtime?.health(folder.id) else { continue }
            let row = watches.addItem(withTitle: "\(folder.title) — \(sample.summary(at: Date()))",
                                      action: #selector(reviewWatch(_:)), keyEquivalent: "")
            row.target = self
            row.representedObject = folder.id
            row.isEnabled = ready
        }
        if watches.numberOfItems > 0 {
            watches.autoenablesItems = false
            menu.addItem(withTitle: "Review Watches", action: nil, keyEquivalent: "").submenu = watches
        }
        if model.destination == .folder, let folder = model.folder, model.canPreview {
            menu.addItem(.separator())
            item("Preview \(folder.title)", #selector(preview), enabled: ready)
            let actionTitle = folder.watching ? "Pause " :
                (folder.includeExisting == true ? "Auto-Move Existing and New in " : "Watch New Files in ")
            item(actionTitle + folder.title, #selector(toggle), enabled: ready && model.canWatch)
        }
        if model.destination == .folder, let folder = model.folder, model.latestBatchID != nil {
            item("Undo Last Move in " + folder.title, #selector(undoMove), enabled: ready)
        }
        menu.addItem(.separator())
        let count = model.appUpdates.updateCount
        item(count > 0 ? "App Updates (\(count))" : "App Updates", #selector(showAppUpdates), enabled: ready)
        item("App Cleaner", #selector(showAppCleaner), enabled: ready)
        let leftovers = model.appCleaner.smartDeleteProposals.count
        if leftovers > 0 { item("Review Leftovers (\(leftovers))", #selector(showSmartDelete), enabled: ready) }
        item(model.updates.newer ? "Settings…  •  Update available" : "Settings…", #selector(settings), enabled: ready)
        menu.addItem(withTitle: "Quit \(AppBuild.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            .isEnabled = model.canQuit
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
        let key = AppBuild.isDebug ? kVK_ANSI_D : kVK_ANSI_R
        return RegisterEventHotKey(UInt32(key), UInt32(cmdKey | optionKey | controlKey), id,
                                   GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &hotkey) == noErr
    }
}
