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
        ui.inspector.close.handler = tools.preview.handler
        ui.status.list.handler = { [weak self] in self?.displayGrid(false) }
        ui.status.grid.handler = { [weak self] in self?.displayGrid(true) }
    }

    func rename() {
        startRename()
    }
    func togglePreview() {
        guard !visit.overview || ui.inspecting else { return }
        ui.inspecting.toggle()
        ui.layoutSubtreeIfNeeded()
        updateUI()
    }
    func displayGrid(_ grid: Bool, size: Int? = nil) {
        guard !visit.overview else { return }
        if let size {
            tab.iconSize = size
            browser.iconSize = size
            UserDefaults.standard.set(size, forKey: "iconSize")
        }
        tab.grid = grid
        UserDefaults.standard.set(grid, forKey: "grid")
        browser.grid = grid
        focus()
        updateUI()
    }
    func toggleHidden() {
        hidden.toggle()
        UserDefaults.standard.set(hidden, forKey: "showHidden")
        refresh(allPanes: true)
    }
    func openSelection() {
        guard let first = selected.first else { return }
        open(first)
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
                enabled: folder, checked: browser.grid && browser.iconSize == size) { self.displayGrid(true, size: size) }
        }
        return NSMenu(options + [
            ActionItem("Details", icon: "list.bullet", key: "2", enabled: folder, checked: !browser.grid) { self.displayGrid(false) },
            .separator(),
            ActionItem("Compact view", enabled: folder, checked: browser.compact) {
                self.browser.compact.toggle()
                UserDefaults.standard.set(self.browser.compact, forKey: "compact")
                self.displayGrid(false)
            },
            browser.groupMenuItem(enabled: folder),
            browser.columnsMenuItem(enabled: folder && !browser.grid),
            ActionItem("Hidden items", key: ".", modifiers: [.command, .shift], checked: hidden) { self.toggleHidden() },
            ExplorerTheme.menuItem(),
            ActionItem("Navigation pane", checked: ui.showSidebar) {
                self.ui.showSidebar.toggle()
                UserDefaults.standard.set(!self.ui.showSidebar, forKey: "hideSidebar")
            },
            ActionItem("Dual panes", key: "s", modifiers: [.command, .shift], checked: ui.split) { self.toggleSplit() },
            ActionItem("Switch pane", enabled: ui.split) { self.activate(self.ui.other) },
            ActionItem("Preview pane", key: "p", modifiers: .option, enabled: folder, checked: ui.inspecting) { self.togglePreview() }
        ])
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
            ActionItem("Batch rename…", icon: "character.cursor.ibeam", enabled: !busy && !visit.inArchive && !selected.isEmpty) { self.batchRename() },
            ActionItem("Select all", icon: "checkmark.square", key: "a", enabled: !visit.overview) { self.browser.selectAllFiles() },
            ActionItem("Compress to ZIP file", icon: "doc.zipper", enabled: writableLocation && !selected.isEmpty) { self.compressSelection() },
            ActionItem("Copy as path", icon: "link", enabled: !visit.overview && !visit.inArchive) { self.copyPath() },
            ActionItem("Properties", icon: "info.circle", key: "i", enabled: selected.count == 1 && !visit.inArchive) { self.properties() },
            ActionItem("Show in Finder", icon: "magnifyingglass", enabled: visit.folder.isFileURL) {
                NSWorkspace.shared.activateFileViewerSelecting(self.selected.isEmpty ? [self.visit.folder] : self.selected.map(\.url))
            }
        ])
    }
    func contextMenu() -> NSMenu {
        if visit.inArchive { return archiveMenu() }
        let items = selected
        if items.isEmpty {
            let menu = newMenu()
            menu.addItem(.separator())
            menu.addItem(ActionItem("Paste", icon: "doc.on.clipboard", key: "v", enabled: writableLocation && FileClipboard.canPaste) { self.paste() })
            menu.addItem(ActionItem("Refresh", icon: "arrow.clockwise", key: "r") { self.refresh() })
            menu.addItem(browser.groupMenuItem(enabled: true))
            menu.addItem(ActionItem("Copy folder path", icon: "link") { self.copyPath() })
            let pin = sidebar.isPinned(visit.folder)
            menu.addItem(ActionItem(pin ? "Unpin from Quick access" : "Pin to Quick access", icon: pin ? "pin.slash" : "pin",
                                    enabled: visit.folder.isFileURL) { self.sidebar.togglePin(self.visit.folder) })
            return menu
        }
        let one = items.count == 1
        let menu = NSMenu([ActionItem("Open", icon: "arrow.up.forward.square", enabled: one) { self.openSelection() }])
        let url = items[0].url
        if one && items[0].isFolder {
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
        menu.addItem(ActionItem("Cut", icon: "scissors", key: "x", enabled: !busy) { self.copy(true) })
        menu.addItem(ActionItem("Copy", icon: "square.on.square", key: "c") { self.copy(false) })
        menu.addItem(ActionItem("Copy as path", icon: "link") { self.copyPath() })
        if one { menu.addItem(ActionItem("Rename", icon: "character.cursor.ibeam", enabled: !busy) { self.rename() }) }
        menu.addItem(ActionItem("Batch rename…", icon: "textformat.123", enabled: !busy) { self.batchRename() })
        menu.addItem(ActionItem("Compress to ZIP file", icon: "doc.zipper", enabled: writableLocation) { self.compressSelection() })
        menu.addItem(ActionItem("Share", icon: "square.and.arrow.up") { self.share() })
        menu.addItem(ActionItem("Move to Trash", icon: "trash", enabled: !busy) { self.trashSelected() })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Properties", icon: "info.circle", key: "i", enabled: one) { self.properties() })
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

    func handleKey(_ event: NSEvent) -> Bool {
        if renameEditor != nil { return handleRenameKey(event) }
        let flags = event.modifierFlags.intersection([.command, .control, .shift, .option])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let editing = window?.firstResponder is NSTextView
        let code = event.keyCode
        if flags == .control || flags == .command {
            switch key {
            case "l": nav.address.edit()
            case "f", "e": find()
            case "t": newTab()
            case "w": closeTab(index)
            case "n": (NSApp.delegate as? ExplorerApp)?.newWindow()
            case "o": openFolder()
            case "r": refresh()
            case "1": displayGrid(true)
            case "2": displayGrid(false)
            case "[": back()
            case "]": forward()
            case "a", "c", "v", "x", "z", "y": editCommand(key)
            case "i": properties()
            default:
                if code == 48 { chooseTab((index+1)%tabs.count) }
                else if !editing && code == 126 { up() }
                else if !editing && code == 125 { openSelection() }
                else if !editing && code == 51 { trashSelected() }
                else { return false }
            }
            return true
        }
        if flags == [.control, .shift] || flags == [.command, .shift] {
            switch code {
            case 15: batchRename()
            case 6: editCommand("y")
            case 1: toggleSplit()
            case 18: displayGrid(true, size: 128)
            case 19: displayGrid(true, size: 74)
            case 20: displayGrid(true, size: 48)
            case 21: displayGrid(true, size: 32)
            case 22: displayGrid(false)
            case 45: editName()
            case 47: toggleHidden()
            case 48: chooseTab((index+tabs.count-1)%tabs.count)
            case 8: copyPath()
            default: return false
            }
            return true
        }
        if flags == .option {
            switch code {
            case 123: back()
            case 124: forward()
            case 126: up()
            case 2: nav.address.edit()
            case 35: togglePreview()
            case 36: properties()
            default: return false
            }
            return true
        }
        guard flags.isEmpty, !editing else { return false }
        switch code {
        case 48, 97:
            guard ui.split else { return false }
            activate(ui.other)
        case 120: rename() // F2
        case 99: find() // F3
        case 118: nav.address.edit() // F4
        case 96: refresh() // F5
        case 51: back()
        case 117: trashSelected() // Forward Delete
        case 36, 76:
            if window?.firstResponder is NSOutlineView || visit.overview { return false }
            openSelection()
        case 49: if visit.overview { return false }; togglePreview()
        case 53:
            if visit.searching { clearSearch() }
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
