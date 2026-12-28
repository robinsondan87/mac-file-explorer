import AppKit

@MainActor
final class ExplorerApp: NSObject, NSApplicationDelegate {
    let launcher = LauncherControl()
    private let workspaces = Workspaces()
    private var windows: [ExplorerController] = []
    private var current: ExplorerController? { NSApp.mainWindow?.windowController as? ExplorerController ?? windows.last }

    func applicationDidFinishLaunching(_ notification: Notification) {
        TrashStore.start()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        launcher.showExplorer = { [weak self] in self?.reveal() }
        launcher.setup()
        NSApp.servicesProvider = self
        configureMenu()
        if windows.isEmpty {
            for saved in SessionStore.read() { newWindow(restoring: saved) }
            if windows.isEmpty { newWindow() }
        }
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        reveal()
        return true
    }
    private func reveal() {
        if windows.isEmpty { newWindow() }
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        current?.window?.deminiaturize(nil)
        current?.window?.makeKeyAndOrderFront(nil)
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if SFTPBrowser.isBusy { SFTPBrowser.showBusy(); return .terminateCancel }
        if let window = windows.first(where: { $0.busy }) {
            window.alert("File operation in progress", "Wait for the operation to finish before quitting File Explorer.")
            return .terminateCancel
        }
        let ordered = windows.filter { $0 !== current } + [current].compactMap { $0 }
        SessionStore.save(ordered.map(SavedWindow.init))
        return .terminateNow
    }
    @objc private func willSleep() {
        WakeDrives.shared.prepare(windows.flatMap { $0.ui.panes.flatMap { $0.tabs.map { $0.current.folder } } })
    }
    @objc private func didWake() { WakeDrives.shared.wake() }
    func applicationWillTerminate(_ notification: Notification) {
        WakeDrives.shared.cancel()
        windows.forEach { $0.connection?.cancel() }
        TrashStore.shared.flush()
        launcher.stop()
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        receive(urls, revealFolders: FinderBridge.viewer.active)
    }

    func receive(_ urls: [URL], revealFolders: Bool) {
        for group in RevealGroup.groups(for: urls, revealFolders: revealFolders) {
            let controller: ExplorerController
            if let existing = current { controller = existing; controller.newTab(group.folder) }
            else { controller = newWindow(group.folder) }
            // Listing is asynchronous. Set the selection before it returns.
            controller.tab.current.selection = group.files
            controller.showWindow(nil)
            controller.focus()
        }
        NSApp.activate(ignoringOtherApps: true)
    }
    @discardableResult func newWindow(_ url: URL = HomeStore.startup(), restoring saved: SavedWindow? = nil) -> ExplorerController {
        let controller = ExplorerController(folder: saved == nil ? url : Locations.home)
        controller.didClose = { [weak self, weak controller] in self?.windows.removeAll { $0 === controller } }
        if let saved { saved.restore(controller) }
        else if let previous = current?.window {
            controller.window?.cascadeTopLeft(from: NSPoint(x: previous.frame.minX+24, y: previous.frame.maxY-24))
        }
        windows.append(controller)
        controller.showWindow(nil)
        controller.focus()
        return controller
    }

    @objc private func toggleRestore(_ sender: NSMenuItem) {
        SessionStore.enable(!SessionStore.isEnabled())
        sender.state = SessionStore.isEnabled() ? .on : .off
    }

    private func configureMenu() {
        let menu = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let holder = NSMenuItem()
            menu.addItem(holder)
            let sub = NSMenu(items)
            sub.title = title
            holder.submenu = sub
            return sub
        }
        func command(_ title: String, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command,
                     _ action: @escaping (ExplorerController) -> Void) -> NSMenuItem {
            ActionItem(title, key: key, modifiers: flags) { [weak self] in
                guard let current = self?.current,
                      NSApp.keyWindow == nil || NSApp.keyWindow === current.window else { return }
                action(current)
            }
        }
        let restore = NSMenuItem(title: "Reopen Tabs and Panes on Launch", action: #selector(toggleRestore(_:)), keyEquivalent: "")
        restore.target = self
        restore.state = SessionStore.isEnabled() ? .on : .off
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services")
        NSApp.servicesMenu = services.submenu
        let viewer = NSMenuItem(title: "Handle Show in Finder Requests…", action: #selector(toggleViewer(_:)), keyEquivalent: "")
        viewer.target = self
        viewer.state = FinderBridge.viewer.active ? .on : .off
        _ = submenu("File Explorer", [
            ActionItem("About File Explorer") { NSApp.orderFrontStandardAboutPanel(nil) },
            .separator(),
            ActionItem("Keyboard Shortcuts…", key: ",") { [weak self] in
                if let self { Shortcuts.edit(launcher: self.launcher) }
            },
            HomeStore.startupMenuItem(), restore, viewer
        ] + launcher.commands() + [
            .separator(), services,
            .separator(),
            ActionItem("Hide File Explorer", key: "h") { NSApp.hide(nil) },
            ActionItem("Hide Others", key: "h", modifiers: [.command,.option]) { NSApp.hideOtherApplications(nil) },
            ActionItem("Show All") { NSApp.unhideAllApplications(nil) },
            .separator(),
            ActionItem("Quit File Explorer", key: "q") { NSApp.terminate(nil) }
        ])
        _ = submenu("File", [
            ActionItem("New Window", key: "n") { [weak self] in self?.newWindow() },
            ActionItem("New Tab", key: "t") { [weak self] in
                if let current = self?.current { current.newTab() } else { self?.newWindow() }
            },
            command("Reopen Closed Tab", "t", [.command, .shift]) { $0.reopenClosedTab() },
            command("Open Folder…", "o") { $0.openFolder() },
            command("New Folder…", "n", [.command, .shift]) { $0.editName() },
            command("New Text Document…") { $0.editName(nil, folder: false) },
            .separator(),
            command("Extract All…") { $0.chooseExtractionFolder(all: true) },
            command("Transfer Manager…") { $0.transfers.show() },
            command("Map Network Drive…") { $0.showNetwork() },
            command("SFTP Browser…") { _ in SFTPBrowser.open() },
            command("Eject Drive…") { $0.chooseDriveToEject() },
            command("Compare Folders…") { $0.compareFolders() },
            command("Copy to Other Pane") { $0.sendAcross(move: false) },
            command("Move to Other Pane") { $0.sendAcross(move: true) },
            command("Add to Shelf") { $0.stage() },
            command("File Shelf…") { FileShelf.shared.show(in: $0) },
            command("Open in Terminal") { $0.openTerminal() },
            command("Edit Finder Tags and Comments…") { $0.editMetadata() },
            command("Rename") { $0.rename() },
            command("Batch Rename…", "r", [.command, .shift]) { $0.batchRename() },
            command("Properties", "i") { $0.properties() },
            command("Move to Trash…", "\u{8}") { $0.trashSelected() },
            .separator(),
            command("Close Tab", "w") { $0.closeTab($0.index) },
            command("Close Window", "w", [.command,.shift]) { $0.window?.performClose(nil) }
        ])
        _ = submenu("Edit", [
            command("Undo", "z") { $0.editCommand("z") },
            command("Redo", "z", [.command, .shift]) { $0.editCommand("y") },
            .separator(),
            command("Cut", "x") { $0.editCommand("x") },
            command("Copy", "c") { $0.editCommand("c") },
            command("Paste", "v") { $0.editCommand("v") },
            command("Copy as Path", "c", [.shift,.command]) { $0.copyPath() },
            command("Select All", "a") { $0.editCommand("a") },
            .separator(),
            command("Find", "f") { $0.find() },
            command("Search Options and Saved Searches…") { $0.showSearchOptions() }
        ])
        _ = submenu("View", [
            ExplorerTheme.menuItem(), .separator(),
            command("Large Icons", "1") { $0.displayGrid(true) },
            command("List") { $0.displayMode(.list) },
            command("Details", "2") { $0.displayGrid(false) },
            command("Tiles") { $0.displayMode(.tiles) },
            command("Content") { $0.displayMode(.content) },
            command("Toggle Dual Panes", "s", [.command, .shift]) { $0.toggleSplit() },
            command("Switch Pane") { $0.activate($0.ui.other) },
            command("Toggle Preview Pane", "p", .option) { $0.togglePreview() },
            command("Toggle Details Pane", "p", [.option, .shift]) { $0.toggleDetails() },
            command("Show Hidden Items", ".", [.command,.shift]) { $0.toggleHidden() },
            command("Folder View Options…") { $0.showFolderOptions() },
            command("Refresh", "r") { $0.refresh() }
        ])
        _ = submenu("Go", [
            command("Back", "[") { $0.back() },
            command("Forward", "]") { $0.forward() },
            command("Up") { $0.up() },
            command("Address", "l") { $0.nav.address.edit() },
            .separator(),
            command("Home") { $0.navigate(Locations.home) },
            command("Gallery") { $0.showGallery() },
            command("This Mac") { $0.navigate(Locations.computer) },
            command("Network…") { $0.showNetwork() },
            command("Trash") { $0.showTrash() },
            command("User Folder", "h", [.command, .shift]) { $0.navigate(Locations.user) },
            command("Downloads", "l", [.command, .option]) { $0.navigate(Locations.user.appendingPathComponent("Downloads", isDirectory: true)) }
        ])
        let spaces = submenu("Workspaces", [])
        spaces.delegate = workspaces
        workspaces.snapshot = { [weak self] all in
            guard let self, let active = current else { return [] }
            let others = all ? windows.filter { $0 !== active } : []
            return (others + [active]).map(SavedWindow.init)
        }
        workspaces.restore = { [weak self] list in
            for saved in list { self?.newWindow(restoring: saved) }
        }
        workspaces.menuNeedsUpdate(spaces)
        NSApp.windowsMenu = submenu("Window", [
            command("Minimize", "m") { $0.window?.miniaturize(nil) },
            command("Zoom") { $0.window?.zoom(nil) },
            command("Next Tab", "\t", .control) { $0.chooseTab(($0.index+1)%$0.tabs.count) },
            command("Previous Tab", "\t", [.control,.shift]) { $0.chooseTab(($0.index+$0.tabs.count-1)%$0.tabs.count) }
        ])
        NSApp.helpMenu = submenu("Help", [
            ActionItem("File Explorer Guide", key: "/") { GuideController.shared.open() }
        ])
        NSApp.mainMenu = menu
        Shortcuts.updateMenu(menu)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = ExplorerApp()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
}
