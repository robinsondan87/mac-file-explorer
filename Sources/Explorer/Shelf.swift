import AppKit

/// A shelf entry refers to one filesystem object. A replacement at the same
/// path must not be picked up by a move, even after a long wait in the queue.
struct ShelfEntry: Equatable {
    let url: URL
    private let identity: FileIdentity
    private let directory: Bool

    init?(_ url: URL) {
        var info = stat()
        guard url.isFileURL, url.path != "/", !url.path.isEmpty, lstat(url.path, &info) == 0 else { return nil }
        self.url = url
        identity = FileIdentity(info)
        directory = info.st_mode & S_IFMT == S_IFDIR
    }

    static func combine(_ entries: [Self]) -> [Self] {
        // Preserve additions in order. A deliberately re-added entry gets
        // a fresh identity, and selecting a folder includes its descendants.
        var latest: [String: Self] = [:]
        for entry in entries { latest[entry.url.path] = entry }
        var seen = Set<String>()
        return entries.compactMap { entry -> Self? in
            let path = entry.url.path
            guard seen.insert(path).inserted else { return nil }
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty && parent != "/" {
                if latest[parent]?.directory == true { return nil }
                parent = (parent as NSString).deletingLastPathComponent
            }
            return latest[path]
        }
    }

    func request(to folder: URL, move: Bool) -> TransferRequest {
        TransferRequest(source: url, folder: folder, move: move) { control in
            try control.checkpoint()
            guard ShelfEntry(url)?.identity == identity else {
                throw NSError(domain: "Explorer.Shelf", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "The staged item moved or was replaced. Check it and add it to the shelf again."
                ])
            }
        }
    }
}

private final class ShelfPanel: NSPanel {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 || (event.keyCode == 13 && event.modifierFlags.contains(.command)) {
            orderOut(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor final class FileShelf: NSObject, NSTableViewDelegate, NSTableViewDataSource {
    static let shared = FileShelf()
    private weak var owner: ExplorerController?
    private let table = NSTableView()
    private let destination = NSTextField(labelWithString: "")
    private let summary = NSTextField(labelWithString: "")
    private let remove = NSButton()
    private let clear = NSButton()
    private let copy = NSButton()
    private let move = NSButton()
    private var panel: NSPanel?
    private var pending = Set<UUID>()
    private(set) var entries: [ShelfEntry] = []

    func show(in controller: ExplorerController) {
        if panel == nil { build() }
        target(controller)
        panel?.makeKeyAndOrderFront(nil)
    }

    func target(_ controller: ExplorerController) {
        owner = controller
        update()
    }

    func update() {
        guard panel != nil else { return }
        let canWrite = owner?.canPasteHere == true && owner?.window != nil
        destination.stringValue = canWrite ? "To  " + (owner?.visit.folder.path ?? "") : "Select a destination folder in Explorer."
        destination.toolTip = destination.stringValue
        summary.stringValue = pending.isEmpty
            ? (entries.isEmpty ? "Drop files here or use Add to Shelf in Explorer." : "\(entries.count) staged  ·  Copy and Move use the whole shelf.")
            : "Checking files…"
        copy.isEnabled = canWrite && !entries.isEmpty && pending.isEmpty
        move.isEnabled = copy.isEnabled
        remove.isEnabled = table.numberOfSelectedRows > 0
        clear.isEnabled = !entries.isEmpty || !pending.isEmpty
    }

    func closed(_ controller: ExplorerController) {
        if controller === owner { owner = nil; update() }
    }

    func didMove(_ relocated: (URL) -> URL) {
        let count = entries.count
        entries.removeAll { relocated($0.url).path != $0.url.path }
        if entries.count != count { reload() }
    }

    func add(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let token = UUID()
        pending.insert(token)
        update()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let incoming = urls.compactMap(ShelfEntry.init)
            DispatchQueue.main.async { [weak self] in
                guard let self, pending.remove(token) != nil else { return }
                entries = ShelfEntry.combine(entries + incoming)
                reload()
                if incoming.count != urls.count {
                    summary.stringValue = "\(urls.count - incoming.count) unavailable items skipped."
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 35) { [weak self] in
            guard let self, pending.remove(token) != nil else { return }
            update()
            summary.stringValue = "Folder access timed out. Add these files again after reconnecting."
        }
    }

    func send(to controller: ExplorerController, move: Bool) {
        let items = entries, folder = controller.visit.folder
        guard !items.isEmpty, pending.isEmpty, controller.canPasteHere else { NSSound.beep(); return }
        if move {
            let alert = NSAlert()
            alert.messageText = "Move all \(items.count) staged items?"
            alert.informativeText = "Destination\n" + folder.path + "\n\nMoving removes each successful item from its source folder."
            alert.addButton(withTitle: "Move")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn, controller.visit.folder == folder,
                  entries == items, controller.canPasteHere else { return }
        }
        controller.transfer(items.map { $0.request(to: folder, move: move) }, title: move ? "Move from Shelf" : "Copy from Shelf")
        controller.transfers.show()
    }

    private func reload() {
        table.deselectAll(nil)
        table.reloadData()
        update()
    }
    @objc private func removeSelected() {
        for i in table.selectedRowIndexes.reversed() where entries.indices.contains(i) { entries.remove(at: i) }
        reload()
    }
    @objc func clearShelf() {
        pending.removeAll()
        entries.removeAll()
        reload()
    }
    @objc private func copyHere() { if let owner { send(to: owner, move: false) } }
    @objc private func moveHere() { if let owner { send(to: owner, move: true) } }

    private func build() {
        let window = ShelfPanel(contentRect: NSRect(x: 0, y: 0, width: 530, height: 320),
                                styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isFloatingPanel = true
        window.title = "File Shelf"
        window.center()
        window.contentMinSize = NSSize(width: 480, height: 220)
        window.setFrameAutosaveName("FileShelf")
        panel = window
        let content = window.contentView!
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        table.frame = NSRect(x: 0, y: 0, width: 490, height: 150)
        table.rowHeight = 24
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        for (label, width) in [("Name", 195.0), ("Original folder", 275.0)] {
            let column = NSTableColumn(identifier: .init(label))
            column.title = label
            column.width = width
            table.addTableColumn(column)
        }
        table.delegate = self
        table.dataSource = self
        table.registerForDraggedTypes([.fileURL])
        scroll.documentView = table
        destination.lineBreakMode = .byTruncatingMiddle
        destination.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summary.textColor = .secondaryLabelColor
        summary.font = .systemFont(ofSize: 12)
        let controls = NSStackView()
        for (button, label, selector) in [(remove, "Remove", #selector(removeSelected)), (clear, "Clear", #selector(clearShelf)),
                                           (copy, "Copy Here", #selector(copyHere)), (move, "Move Here…", #selector(moveHere))] {
            if button === copy { controls.addArrangedSubview(NSView()) }
            button.title = label
            button.bezelStyle = .rounded
            button.target = self
            button.action = selector
            controls.addArrangedSubview(button)
        }
        let stack = NSStackView(views: [summary, scroll, destination, controls])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            destination.widthAnchor.constraint(equalTo: stack.widthAnchor),
            controls.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
    func tableViewSelectionDidChange(_ notification: Notification) { update() }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row) else { return nil }
        let url = entries[row].url
        let field = NSTextField(labelWithString: tableColumn?.identifier.rawValue == "Name" ? url.lastPathComponent : url.deletingLastPathComponent().path)
        field.lineBreakMode = .byTruncatingMiddle
        field.toolTip = url.path
        return field
    }
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        tableView.setDropRow(-1, dropOperation: .on)
        return info.draggingPasteboard.types?.contains(.fileURL) == true ? .copy : []
    }
    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let files = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty else { return false }
        add(files)
        return true
    }
}

extension ExplorerController {
    func stage() {
        guard !visit.inArchive, !selected.isEmpty else { NSSound.beep(); return }
        FileShelf.shared.show(in: self)
        FileShelf.shared.add(selected.map(\.url))
    }
}
