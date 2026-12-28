import AppKit

extension ExplorerController {
    func setUpCommands() {
        tools.undo.handler = { [weak self] in self?.undo() }
        tools.redo.handler = { [weak self] in self?.redo() }
        tools.split.handler = { [weak self] in self?.toggleSplit() }
        tools.extract.handler = { [weak self] in guard let self else { return }; extractionMenu().below(tools.extract) }
        tools.new.handler = { [weak self] in guard let self else { return }; newMenu().below(tools.new) }
        tools.cut.handler = { [weak self] in self?.copy(true) }
        tools.copy.handler = { [weak self] in self?.copy(false) }
        tools.paste.handler = { [weak self] in self?.paste() }
        tools.rename.handler = { [weak self] in self?.rename() }
        tools.share.handler = { [weak self] in self?.share() }
        tools.trash.handler = { [weak self] in self?.trashSelected() }
        tools.sort.handler = { [weak self] in guard let self else { return }; sortMenu().below(tools.sort) }
        tools.view.handler = { [weak self] in guard let self else { return }; viewMenu().below(tools.view) }
        tools.more.handler = { [weak self] in guard let self else { return }; moreMenu().below(tools.more) }
        tools.preview.handler = { [weak self] in self?.togglePreview() }
        ui.inspector.close.handler = { [weak self] in self?.hideInspector() }
        ui.status.list.handler = { [weak self] in self?.displayGrid(false) }
        ui.status.grid.handler = { [weak self] in self?.displayGrid(true) }
    }

    func rename() {
        startRename()
    }
    func togglePreview() {
        toggleInspector(details: false)
    }
    func displayGrid(_ grid: Bool, size: Int? = nil) {
        displayMode(grid ? .icons : .details, size: size)
    }
    func displayMode(_ mode: FileViewMode, size: Int? = nil) {
        guard !visit.overview else { return }
        if let size {
            tab.iconSize = size
            browser.iconSize = size
            UserDefaults.standard.set(size, forKey: "iconSize")
        }
        browser.viewMode = mode
        tab.viewMode = mode
        tab.grid = browser.grid
        UserDefaults.standard.set(browser.grid, forKey: "grid")
        focus()
        updateUI()
    }
    func toggleHidden() {
        hidden.toggle()
        UserDefaults.standard.set(hidden, forKey: "showHidden")
        refresh(allPanes: true)
    }
    func openSelection() {
        let items = selected
        guard let first = items.first else { return }
        guard items.count > 1, !visit.inArchive else { open(first); return }
        if items.count > 10 {
            let prompt = NSAlert()
            prompt.messageText = "Open \(items.count) items?"
            prompt.informativeText = "Folders and archives open in separate tabs. Other files open in their default applications."
            prompt.addButton(withTitle: "Open")
            prompt.addButton(withTitle: "Cancel")
            guard prompt.runModal() == .alertFirstButtonReturn else { return }
        }
        for item in items {
            if item.isFolder { newTab(item.url) }
            else if ArchiveReader.supports(item.url) { newTab(ArchiveLocation(source: item.url).url) }
            else { open(item) }
        }
    }
    func newMenu() -> NSMenu {
        NSMenu([
            ActionItem("Folder", icon: "folder.badge.plus", key: "n", modifiers: [.command, .shift], enabled: writableLocation) { self.editName() },
            ActionItem("Text document", icon: "doc.text", enabled: writableLocation) { self.editName(nil, folder: false) }
        ])
    }
    func sortMenu() -> NSMenu {
        let keys = [("Name","name"), ("Date modified","modified"), ("Type","kind"), ("Size","size"),
                    ("Folder path","path"), ("File extension","extension")]
        var items: [NSMenuItem] = keys.map { title, key in
            ActionItem(title, checked: key == browser.sortKey) { self.browser.sort(by: key, ascending: self.browser.ascending) }
        }
        items.append(.separator())
        for ascending in [true, false] {
            items.append(ActionItem(ascending ? "Ascending" : "Descending", checked: ascending == browser.ascending) {
                self.browser.sort(by: self.browser.sortKey, ascending: ascending)
            })
        }
        items += [.separator(), browser.groupMenuItem(enabled: !visit.overview)]
        return NSMenu(items)
    }
    func viewMenu() -> NSMenu {
        let folder = !visit.overview
        let sizes = [("Extra large icons", 128), ("Large icons", 74), ("Medium icons", 48), ("Small icons", 32)]
        let options: [NSMenuItem] = sizes.map { name, size in
            ActionItem(name, icon: size == 32 ? "list.bullet.rectangle" : "square.grid.2x2",
                enabled: folder, checked: browser.viewMode == .icons && browser.iconSize == size) { self.displayGrid(true, size: size) }
        }
        return NSMenu(options + [
            ActionItem("List", icon: "list.bullet", enabled: folder, checked: browser.viewMode == .list) { self.displayMode(.list) },
            ActionItem("Details", icon: "tablecells", key: "2", enabled: folder, checked: browser.viewMode == .details) { self.displayGrid(false) },
            ActionItem("Tiles", icon: "square.grid.2x2", enabled: folder, checked: browser.viewMode == .tiles) { self.displayMode(.tiles) },
            ActionItem("Content", icon: "list.bullet.rectangle", enabled: folder, checked: browser.viewMode == .content) { self.displayMode(.content) },
            .separator(),
            ActionItem("Compact view", enabled: folder, checked: browser.compact) {
                self.browser.compact.toggle()
                UserDefaults.standard.set(self.browser.compact, forKey: "compact")
                self.displayGrid(false)
            },
            browser.groupMenuItem(enabled: folder),
            browser.columnsMenuItem(enabled: folder && !browser.grid),
            ActionItem("Hidden items", key: ".", modifiers: [.command, .shift], checked: hidden) { self.toggleHidden() },
        ] + browser.viewOptions() + [
            ExplorerTheme.menuItem(),
            ActionItem("Navigation pane", checked: ui.showSidebar) {
                self.ui.showSidebar.toggle()
                UserDefaults.standard.set(!self.ui.showSidebar, forKey: "hideSidebar")
            },
            ActionItem("Dual panes", key: "s", modifiers: [.command, .shift], checked: ui.split) { self.toggleSplit() },
            ActionItem("Switch pane", enabled: ui.split) { self.activate(self.ui.other) },
            ActionItem("Preview pane", key: "p", modifiers: .option, enabled: folder, checked: ui.inspecting && !ui.inspector.details) { self.togglePreview() },
            ActionItem("Details pane", key: "p", modifiers: [.option, .shift], enabled: folder, checked: ui.inspecting && ui.inspector.details) { self.toggleDetails() }
        ])
    }
    func showFolderOptions() {
        let menu = NSMenu(browser.viewOptions())
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: tools.view.bounds.maxY), in: tools.view)
    }
    func moreMenu() -> NSMenu {
        let url = selected.count == 1 && selected[0].isFolder ? selected[0].url : visit.folder
        let pinned = sidebar.isPinned(url)
        return NSMenu([
            ActionItem("New tab", icon: "plus", key: "t") { self.newTab() },
            ActionItem("Open folder…", icon: "folder", key: "o") { self.openFolder() },
            ActionItem(pinned ? "Unpin from Quick access" : "Pin to Quick access", icon: pinned ? "pin.slash" : "pin",
                       enabled: url.isFileURL) { self.sidebar.togglePin(url) },
            .separator(),
            ActionItem(history.undoTitle, icon: "arrow.uturn.backward", key: "z", enabled: history.canUndo && !busy) { self.undo() },
            ActionItem(history.redoTitle, icon: "arrow.uturn.forward", key: "z", modifiers: [.command, .shift], enabled: history.canRedo && !busy) { self.redo() },
            ActionItem("Transfer Manager…", icon: "arrow.up.arrow.down") { self.transfers.show() },
            ActionItem("File Shelf…", icon: "tray.full") { FileShelf.shared.show(in: self) },
            ActionItem("Add to Shelf", icon: "tray.and.arrow.down", enabled: !selected.isEmpty && !visit.inArchive) { self.stage() },
            ActionItem("SFTP Browser…", icon: "server.rack") { SFTPBrowser.open() },
            ActionItem("Map network drive…", icon: "network") { self.showNetwork() },
            ActionItem("Compare folders…", icon: "rectangle.split.2x1", enabled: !busy) { self.compareFolders() },
            ActionItem("Batch rename…", icon: "character.cursor.ibeam", enabled: !busy && !visit.inArchive && !selected.isEmpty) { self.batchRename() },
            ActionItem("Select all", icon: "checkmark.square", key: "a", enabled: !visit.overview) { self.browser.selectAllFiles() },
            compressionMenuItem(enabled: writableLocation && !selected.isEmpty),
            ActionItem("Copy as path", icon: "link", enabled: !visit.overview && !visit.inArchive) { self.copyPath() },
            ActionItem("Properties", icon: "info.circle", key: "i", enabled: !selected.isEmpty && !visit.inArchive) { self.properties() },
            ActionItem("Open in Terminal", icon: "terminal", enabled: terminalFolder != nil) { self.openTerminal() },
            ActionItem("Show in Finder", icon: "magnifyingglass", enabled: visit.folder.isFileURL) {
                FinderBridge.show(self.selected.isEmpty ? [self.visit.folder] : self.selected.map(\.url))
            }
        ])
    }
    func contextMenu() -> NSMenu { Shortcuts.updateMenu(fileActions()) }
    private func fileActions() -> NSMenu {
        if visit.inArchive { return archiveMenu() }
        let items = selected
        if items.isEmpty {
            let menu = newMenu()
            menu.addItem(.separator())
            menu.addItem(ActionItem("Paste", icon: "doc.on.clipboard", key: "v", enabled: canPasteHere && FileClipboard.canPaste) { self.paste() })
            if !FileShelf.shared.entries.isEmpty {
                menu.addItem(ActionItem("Copy shelf here", icon: "tray.and.arrow.up", enabled: canPasteHere) { FileShelf.shared.send(to: self, move: false) })
                menu.addItem(ActionItem("Move shelf here…", enabled: canPasteHere) { FileShelf.shared.send(to: self, move: true) })
            }
            menu.addItem(ActionItem("Open in Terminal", icon: "terminal", enabled: terminalFolder != nil) { self.openTerminal() })
            menu.addItem(ActionItem("Refresh", icon: "arrow.clockwise", key: "r") { self.refresh() })
            menu.addItem(browser.groupMenuItem(enabled: true))
            menu.addItem(ActionItem("Copy folder path", icon: "link") { self.copyPath() })
            let pin = sidebar.isPinned(visit.folder)
            menu.addItem(ActionItem(pin ? "Unpin from Quick access" : "Pin to Quick access", icon: pin ? "pin.slash" : "pin",
                                    enabled: visit.folder.isFileURL) { self.sidebar.togglePin(self.visit.folder) })
            return menu
        }
        let one = items.count == 1
        let menu = NSMenu([ActionItem("Open", icon: "arrow.up.forward.square", enabled: !items.isEmpty) { self.openSelection() }])
        let url = items[0].url
        if one && !items[0].isFolder && url.isFileURL { menu.addItem(HomeStore.favouriteItem(url)) }
        menu.addItem(ActionItem("Add to Shelf", icon: "tray.and.arrow.down") { self.stage() })
        if one && items[0].isFolder {
            menu.addItem(ActionItem("Open in Terminal", icon: "terminal") { self.openTerminal() })
            menu.addItem(ActionItem("Open in new tab", icon: "plus.square") { self.newTab(url) })
            menu.addItem(ActionItem("Open in other pane", icon: "rectangle.split.2x1") { self.openOpposite(url) })
            let pin = sidebar.isPinned(url)
            menu.addItem(ActionItem(pin ? "Unpin from Quick access" : "Pin to Quick access", icon: pin ? "pin.slash" : "pin") {
                self.sidebar.togglePin(url)
            })
        }
        if ui.split {
            menu.addItem(ActionItem("Copy to other pane", icon: "square.on.square", enabled: pane.header.copyAcross.isEnabled) {
                self.sendAcross(move: false)
            })
            menu.addItem(ActionItem("Move to other pane", icon: "arrow.left.arrow.right", enabled: pane.header.moveAcross.isEnabled) {
                self.sendAcross(move: true)
            })
        }
        if let archive = selectedArchive {
            menu.addItem(ActionItem("Open in other pane", icon: "rectangle.split.2x1") {
                self.openOpposite(ArchiveLocation(source: archive).url)
            })
            menu.addItem(ActionItem("Extract all…", icon: "doc.zipper", enabled: !busy) { self.chooseExtractionFolder(all: true) })
        }
        if one && visit.searching {
            menu.addItem(ActionItem("Open file location", icon: "folder") { self.navigate(url.deletingLastPathComponent(), selecting: [url]) })
        }
        if one && !items[0].isFolder {
            let apps = NSWorkspace.shared.urlsForApplications(toOpen: url)
            if !apps.isEmpty {
                let openWith = NSMenuItem(title: "Open with", action: nil, keyEquivalent: "")
                openWith.submenu = NSMenu(apps.map { app in
                    ActionItem(app.deletingPathExtension().lastPathComponent) {
                        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) { _, error in
                            if let error { DispatchQueue.main.async { self.alert("Couldn’t open file", error.localizedDescription) } }
                        }
                    }
                })
                menu.addItem(openWith)
            }
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem("Cut", icon: "scissors", key: "x", enabled: canEnqueue) { self.copy(true) })
        menu.addItem(ActionItem("Copy", icon: "square.on.square", key: "c") { self.copy(false) })
        menu.addItem(ActionItem("Copy as path", icon: "link") { self.copyPath() })
        if one { menu.addItem(ActionItem("Rename", icon: "character.cursor.ibeam", enabled: !busy) { self.rename() }) }
        menu.addItem(ActionItem("Batch rename…", icon: "textformat.123", enabled: !busy) { self.batchRename() })
        menu.addItem(compressionMenuItem(enabled: writableLocation))
        menu.addItem(ActionItem("Share", icon: "square.and.arrow.up") { self.share() })
        menu.addItem(ActionItem("Move to Trash", icon: "trash", enabled: !busy) { self.trashSelected() })
        menu.addItem(.separator())
        menu.addItem(metadataMenuItem())
        for entry in cloudMenuItems() { menu.addItem(entry) }
        menu.addItem(ActionItem("Properties", icon: "info.circle", key: "i", enabled: !items.isEmpty) { self.properties() })
        return menu
    }
    func openFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = visit.folder.archive?.source.deletingLastPathComponent() ?? visit.scope
        panel.prompt = "Open"
        if panel.runModal() == .OK, let url = panel.url { navigate(url) }
    }

    @discardableResult func performShortcut(_ command: ShortcutCommand) -> Bool {
        switch command {
        case .launcher: return false
        case .newWindow: (NSApp.delegate as? ExplorerApp)?.newWindow()
        case .newTab: newTab()
        case .reopenTab: reopenClosedTab()
        case .closeTab: closeTab(index)
        case .nextTab: chooseTab((index+1)%tabs.count)
        case .previousTab: chooseTab((index+tabs.count-1)%tabs.count)
        case .openFolder: openFolder()
        case .back: back()
        case .forward: forward()
        case .up: up()
        case .address: nav.address.edit()
        case .find: find()
        case .refresh: refresh()
        case .home: navigate(Locations.home)
        case .computer: navigate(Locations.computer)
        case .newFolder: editName()
        case .newDocument: editName(nil, folder: false)
        case .rename: rename()
        case .batchRename: batchRename()
        case .properties: properties()
        case .trash: trashSelected()
        case .copyPath: copyPath()
        case .compare: compareFolders()
        case .split: toggleSplit()
        case .switchPane:
            guard ui.split else { return false }
            activate(ui.other)
        case .copyAcross: sendAcross(move: false)
        case .moveAcross: sendAcross(move: true)
        case .inspector: toggleDetails()
        case .shelf: FileShelf.shared.show(in: self)
        case .stage: stage()
        case .preview: togglePreview()
        case .hidden: toggleHidden()
        case .icons: displayGrid(true, size: 74)
        case .list: displayMode(.list)
        case .details: displayMode(.details)
        case .tiles: displayMode(.tiles)
        case .content: displayMode(.content)
        }
        return true
    }

    func handleKey(_ event: NSEvent) -> Bool {
        if renameEditor != nil { return handleRenameKey(event) }
        let flags = event.modifierFlags.intersection([.command, .control, .shift, .option])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let editing = window?.firstResponder is NSTextView
        let code = event.keyCode
        if let command = Shortcuts.match(event, editing: editing) { return performShortcut(command) }
        if flags == .control && !editing {
            if let number = Int(key), (1...9).contains(number) {
                chooseTab(number - 1)
                return true
            }
            if code == 69 || code == 24 { browser.fitColumns(); return true }
        }
        if flags == .control || flags == .command {
            switch key {
            case "a", "c", "v", "x", "z", "y": editCommand(key)
            default:
                if !editing && code == 126 { up() }
                else if !editing && code == 125 { openSelection() }
                else { return false }
            }
            return true
        }
        if flags == [.control, .shift] || flags == [.command, .shift] {
            switch code {
            case 6: editCommand("y")
            case 18: displayGrid(true, size: 128)
            case 19: displayGrid(true, size: 74)
            case 20: displayGrid(true, size: 48)
            case 21: displayGrid(true, size: 32)
            case 23: displayMode(.list)
            case 22: displayGrid(false)
            case 26: displayMode(.tiles)
            case 28: displayMode(.content)
            default: return false
            }
            return true
        }
        guard flags.isEmpty, !editing else { return false }
        switch code {
        case 48:
            guard ui.split else { return false }
            activate(ui.other)
        case 51: back()
        case 117: trashSelected() // Forward Delete
        case 36, 76:
            if window?.firstResponder is NSOutlineView || visit.overview { return false }
            openSelection()
        case 49: if visit.overview { return false }; togglePreview()
        case 53:
            if pane.openRequest != nil { pane.openRequest = nil }
            else if visit.searching { clearSearch() }
            else if visit.folder.mayBlockOnAccess && pane.loading { stopWaiting(for: pane, timedOut: false) }
            else if !FileClipboard.cutURLs.isEmpty { FileClipboard.finishMove(FileClipboard.pasteboard.changeCount); updateClipboard() }
            else { browser.clearSelection() }
        default: return false
        }
        return true
    }

    func editCommand(_ key: String) {
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView {
            switch key {
            case "x": text.cut(nil)
            case "c": text.copy(nil)
            case "v": text.paste(nil)
            case "a": text.selectAll(nil)
            case "z": text.undoManager?.undo()
            case "y": text.undoManager?.redo()
            default: break
            }
            return
        }
        switch key {
        case "x": copy(true)
        case "c": copy(false)
        case "v": paste()
        case "a": if !visit.overview { browser.selectAllFiles() }
        case "z": undo()
        case "y": redo()
        default: break
        }
    }
}
