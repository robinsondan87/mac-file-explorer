import AppKit

extension ExplorerController {
    func showTrash() {
        guard !busy else { return }
        renameEditor?.cancel()
        TrashBrowser(owner: self).run()
    }
}

/// A separate browser keeps editing, ordinary drag and drop and the Delete
/// command out of Trash. Restore is the only operation on its contents.
@MainActor
final class TrashBrowser: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSWindowDelegate {
    private let owner: ExplorerController
    private let store: TrashStore
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 780, height: 470),
                                styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let search = NSSearchField()
    private let table = NSTableView()
    private let refresh = NSButton(title: "Refresh", target: nil, action: #selector(loadItems))
    private let done = NSButton(title: "Done", target: nil, action: #selector(close))
    private let restore = NSButton(title: "Restore", target: nil, action: #selector(putBack))
    private let choose = NSButton(title: "Restore To…", target: nil, action: #selector(chooseFolder))
    private let count = label("", 12, .secondaryLabelColor)
    private let help = label("", 12, .secondaryLabelColor)
    private var listing = TrashInventory()
    private var shown = [TrashItem]()
    private var loading = false
    private var restoring = false
    private var lastResult = ""
    private var selection: [TrashItem] {
        table.selectedRowIndexes.compactMap { shown.indices.contains($0) ? shown[$0] : nil }
    }

    init(owner: ExplorerController, store: TrashStore = .shared) {
        self.owner = owner
        self.store = store
        super.init()
        panel.title = "Trash"
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        let view = Panel(frame: NSRect(x: 0, y: 0, width: 780, height: 470))
        panel.contentView = view
        let icon = NSImageView(image: Icons.symbol("trash", color: Palette.accent, size: 20))
        icon.frame = NSRect(x: 19, y: 16, width: 25, height: 25)
        let title = label("Trash", 19, .labelColor, .semibold)
        title.frame = NSRect(x: 53, y: 15, width: 70, height: 26)
        count.frame = NSRect(x: 120, y: 19, width: 270, height: 20)
        search.frame = NSRect(x: 390, y: 16, width: 262, height: 25)
        search.placeholderString = "Search Trash"
        search.setAccessibilityLabel("Search Trash")
        search.delegate = self
        refresh.frame = NSRect(x: 660, y: 12, width: 105, height: 32)

        let scroll = NSScrollView(frame: NSRect(x: 20, y: 57, width: 740, height: 320))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        for (name, width) in [("Name", 197), ("Original folder", 265), ("Date deleted", 150), ("Size", 83)] {
            let column = NSTableColumn(identifier: .init(name))
            column.title = name
            column.width = CGFloat(width)
            column.minWidth = 64
            table.addTableColumn(column)
        }
        table.setAccessibilityLabel("Items in Trash")
        table.frame = scroll.contentView.bounds
        table.style = .plain
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 26
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.allowsColumnReordering = false
        table.allowsMultipleSelection = true
        table.delegate = self
        table.dataSource = self
        scroll.documentView = table
        panel.initialFirstResponder = table
        help.frame = NSRect(x: 20, y: 387, width: 740, height: 22)
        done.frame = NSRect(x: 14, y: 420, width: 91, height: 32)
        done.keyEquivalent = "\u{1B}"
        choose.frame = NSRect(x: 510, y: 420, width: 139, height: 32)
        restore.frame = NSRect(x: 651, y: 420, width: 114, height: 32)
        restore.toolTip = "Return selected items to their original folders"
        choose.toolTip = "Choose one folder for the selected items"
        for button in [refresh, done, choose, restore] { button.target = self }
        [icon, title, count, search, refresh, scroll, help, done, choose, restore].forEach(view.addSubview)
        updateButtons()
    }

    func run() {
        panel.center()
        loadItems()
        NSApp.runModal(for: panel)
        panel.orderOut(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !restoring }
    func windowWillClose(_ notification: Notification) { NSApp.stopModal() }
    @objc private func close() { if !restoring { panel.close() } }

    @objc private func loadItems() {
        guard !loading, !restoring else { return }
        loading = true
        updateButtons()
        count.stringValue = "Reading Trash…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self, store] in
            let result = store.inventory()
            RunLoop.main.perform(inModes: [.modalPanel, .default]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.listing = result
                    self.loading = false
                    self.filter()
                }
            }
        }
    }

    func controlTextDidChange(_ obj: Notification) { filter() }

    private func filter() {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        shown = query.isEmpty ? listing.items : listing.items.filter { item in
            item.name.localizedStandardContains(query) || item.original?.path.localizedStandardContains(query) == true
        }
        table.deselectAll(nil)
        table.reloadData()
        updateButtons()
    }

    private func updateButtons() {
        let ready = !restoring && !loading
        let items = selection
        refresh.isEnabled = ready
        search.isEnabled = ready
        table.isEnabled = ready
        done.isEnabled = !restoring
        choose.isEnabled = ready && !items.isEmpty
        restore.isEnabled = choose.isEnabled && items.allSatisfy { $0.original != nil }
        guard ready else { return }
        let total = shown.count == 1 ? "1 item" : "\(shown.count) items"
        count.stringValue = total + (items.isEmpty ? lastResult : "   ·   \(items.count) selected")
        if listing.limited {
            help.stringValue = "macOS restricted access to Trash. Only readable items are shown. Use Restore To… for unknown locations."
        } else if shown.isEmpty {
            help.stringValue = listing.items.isEmpty ? "Trash is empty." : "No items matched your search."
        } else if choose.isEnabled && !restore.isEnabled {
            help.stringValue = "Some original folders are unknown. Use Restore To… to choose a destination."
        } else {
            help.stringValue = "Restore returns items to their original folders. Use Restore To… to choose a different folder."
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }
    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let item = shown[row]
        let title: String
        switch column?.identifier.rawValue {
        case "Name": title = item.name
        case "Original folder": title = item.original?.deletingLastPathComponent().path ?? "Unknown"
        case "Date deleted": title = item.deleted?.formatted(date: .abbreviated, time: .shortened) ?? "—"
        default: title = item.folder ? "Folder" : item.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—"
        }
        let text = label(title)
        text.toolTip = title
        text.lineBreakMode = .byTruncatingMiddle
        return text
    }

    @objc private func putBack() { if restore.isEnabled { restoreItems(to: nil) } }
    @objc private func chooseFolder() {
        guard choose.isEnabled else { return }
        let picker = NSOpenPanel()
        picker.title = "Restore To"
        picker.prompt = "Restore"
        picker.message = "Choose a folder for the selected items. Existing names will be left alone."
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        if owner.visit.folder.isFileURL { picker.directoryURL = owner.visit.folder }
        if picker.runModal() == .OK, let destination = picker.url { restoreItems(to: destination) }
    }

    private func restoreItems(to folder: URL?) {
        let items = selection
        guard !items.isEmpty, !owner.busy, !restoring, !loading else { return }
        owner.busy = true
        owner.operationStatus = "Restoring from Trash…"
        owner.updateUI()
        restoring = true
        count.stringValue = owner.operationStatus
        updateButtons()
        DispatchQueue.global(qos: .userInitiated).async { [store] in
            var outputs = [URL]()
            var errors = [String]()
            for item in items {
                do { outputs.append(try store.restore(item, to: folder)) }
                catch { errors.append(item.name + " · " + error.localizedDescription) }
            }
            let changes = FileHistory.createdChanges(outputs)
            RunLoop.main.perform(inModes: [.modalPanel, .default]) { [self, outputs, errors] in
                MainActor.assumeIsolated {
                    owner.history.record(changes, title: "Restore")
                    owner.busy = false
                    for pane in owner.visiblePanes where pane.visit.folder.isFileURL && !pane.visit.searching {
                        let here = outputs.filter { $0.deletingLastPathComponent().path == pane.visit.folder.path }
                        if !here.isEmpty { pane.tab.current.selection = here }
                    }
                    owner.refresh(allPanes: true)
                    restoring = false
                    lastResult = "   ·   \(outputs.count) restored"
                    if !errors.isEmpty {
                        owner.alert("Couldn’t restore \(errors.count) of \(items.count) items", errors.prefix(6).joined(separator: "\n"))
                    }
                    loadItems()
                }
            }
        }
    }
}
