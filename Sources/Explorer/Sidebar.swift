import AppKit

/// A node identifies a place in the tree. One folder can occur in several places.
private final class Place: NSObject {
    let url: URL?
    let title: String
    let pinned: Bool
    var children: [Place] = []
    var request: UUID?
    var divider: Bool { url == nil && title.isEmpty }

    init(_ url: URL? = nil, _ title: String = "", pinned: Bool = false) {
        self.url = url
        self.title = title
        self.pinned = pinned
        if url?.isFileURL == true { children = [Place(nil, "Loading…")] }
    }

    var key: String { url.map { $0.isFileURL ? $0.path : $0.absoluteString } ?? "" }
}

final class Sidebar: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    var onNavigate: ((URL) -> Void)?
    var onNewTab: ((URL) -> Void)?
    var onDrop: (([URL], URL, Bool) -> Void)?
    var canDrop: ((URL?) -> Bool)?
    var onPinsChanged: (() -> Void)?
    var onVolumesChanged: (() -> Void)?

    private let tree = FolderOutline()
    private let drops = DropPolicy()
    private let computer = Place(Locations.computer, "This Mac")
    private var roots: [Place] = []
    private var showHidden = false
    private var destination: URL?
    private weak var revealing: Place?
    private var reloading = false
    private var deepestLevel = 1
    private static let pinsKey = "Explorer.pinnedFolders"
    private static let pinsChanged = Notification.Name("Explorer.pinsChanged")

    private(set) var pinned: [URL] = {
        if let paths = UserDefaults.standard.stringArray(forKey: Sidebar.pinsKey) {
            return paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
        return ["Desktop", "Downloads", "Documents", "Pictures", "Music", "Movies"].map {
            Locations.user.appendingPathComponent($0, isDirectory: true)
        }
    }()

    override init(frame: NSRect) {
        super.init(frame: frame)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Place"))
        column.minWidth = 124
        column.resizingMask = .autoresizingMask
        tree.addTableColumn(column)
        tree.outlineTableColumn = column
        tree.headerView = nil
        tree.style = .plain
        tree.backgroundColor = .clear
        tree.rowHeight = 32
        tree.intercellSpacing = NSSize(width: 0, height: 1)
        tree.indentationPerLevel = 14
        tree.autoresizesOutlineColumn = false
        tree.focusRingType = .none
        tree.setAccessibilityLabel("Navigation pane")
        tree.delegate = self
        tree.dataSource = self
        tree.target = self
        tree.action = #selector(openSelection)
        tree.registerForDraggedTypes([.fileURL])
        tree.newTab = { [weak self] url in self?.onNewTab?(url) }
        tree.context = { [weak self] url in self?.menu(for: url) }
        scroll.documentView = tree
        refresh(hidden: false)
        tree.expandItem(computer)

        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(volumesChanged), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(volumesChanged), name: NetworkShare.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(pinsChanged), name: Self.pinsChanged, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard !ExplorerTheme.isGlass else { return }
        Palette.sidebar.setFill()
        bounds.fill()
    }

    func applyTheme() {
        needsDisplay = true
        // Refresh just the cells without collapsing the tree or changing its selection.
        for row in 0..<tree.numberOfRows {
            if let cell = tree.view(atColumn: 0, row: row, makeIfNecessary: false) as? PlaceCell,
               let item = tree.item(atRow: row) as? Place { cell.show(item) }
            tree.rowView(atRow: row, makeIfNecessary: false)?.needsDisplay = true
        }
    }

    func isPinned(_ url: URL) -> Bool {
        url.isFileURL && pinned.contains { $0.path == url.path }
    }

    func togglePin(_ url: URL) {
        guard url.isFileURL else { return }
        var pins = pinned
        if isPinned(url) {
            pins.removeAll { $0.path == url.path }
        } else {
            pins.append(url)
        }
        UserDefaults.standard.set(pins.map(\.path), forKey: Self.pinsKey)
        NotificationCenter.default.post(name: Self.pinsChanged, object: pins)
    }

    @objc private func pinsChanged(_ note: Notification) {
        guard let folders = note.object as? [URL] else { return }
        pinned = folders
        rebuild()
        onPinsChanged?()
    }

    @objc private func volumesChanged(_ note: Notification) {
        rebuild()
        onVolumesChanged?()
    }

    func refresh(hidden: Bool) {
        self.showHidden = hidden
        rebuild()
        for row in 0..<tree.numberOfRows {
            guard let node = tree.item(atRow: row) as? Place, tree.isItemExpanded(node) else { continue }
            load(node)
        }
    }

    /// Reuse matching nodes so pinning and unmounting don't collapse unaffected branches.
    private func rebuild() {
        let home = Locations.user
        let providers = home.appendingPathComponent("Library/CloudStorage", isDirectory: true)
        let storage = (try? FileManager.default.contentsOfDirectory(
            at: providers, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles
        )) ?? []
        let clouds = [Locations.cloud].compactMap { $0 } + storage.filter(\.hasDirectoryPath)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        func folder(_ url: URL, pin: Bool = false) -> Place {
            if let existing = roots.first(where: { $0.key == url.path && $0.pinned == pin }) { return existing }
            return Place(url, Locations.title(url), pinned: pin)
        }
        var places = [Place(Locations.home, "Home"), Place(Locations.gallery, "Gallery")]
        for url in clouds where !isPinned(url) { places.append(folder(url)) }
        if !pinned.isEmpty {
            places.append(Place())
            places += pinned.map { folder($0, pin: true) }
        }
        places.append(Place())
        for url in [home, URL(fileURLWithPath: "/Applications", isDirectory: true)] where !isPinned(url) {
            places.append(folder(url))
        }
        computer.children = Locations.volumes.map { url in
            computer.children.first { $0.key == url.path } ??
                Place(url, Locations.title(url))
        }
        places.append(computer)
        places.append(Place(Locations.network, "Network"))
        places += NetworkShare.saved().map { Place($0.url, $0.title) }
        places.append(Place(Locations.trash, "Trash"))
        roots = places
        reloading = true
        tree.reloadData()
        measureDepth()
        reloading = false
        if let destination { select(destination) }
    }

    /// Reveal just the requested path, walking down from the closest shortcut.
    func select(_ url: URL) {
        reveal(url, after: nil)
    }

    private func reveal(_ url: URL, after loaded: Place?) {
        destination = url
        revealing = nil
        let key = url.isFileURL ? url.path : url.absoluteString
        if tree.selectedRow >= 0, let current = tree.item(atRow: tree.selectedRow) as? Place,
           current.key == key { return }
        func matches(_ node: Place) -> Bool {
            node.key == key || (url.isFileURL && node.url?.isFileURL == true &&
                (node.key == "/" || key.hasPrefix(node.key + "/")))
        }
        guard var node = (roots + computer.children).filter(matches).max(by: { $0.key.count < $1.key.count }) else {
            tree.deselectAll(nil)
            return
        }
        if computer.children.contains(node) && !tree.isItemExpanded(computer) { tree.expandItem(computer) }
        while node.key != key {
            if !tree.isItemExpanded(node) { tree.expandItem(node) }
            guard let next = node.children.first(where: matches) else {
                // A folder may have been created since this branch was expanded.
                if loaded !== node && node.request == nil { load(node) }
                if node.request != nil { revealing = node }
                break
            }
            node = next
        }
        let row = tree.row(forItem: node)
        guard row >= 0 else { return }
        tree.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tree.scrollRowToVisible(row)
    }

    // Reserve space for folder names even with a very deep tree in a narrow pane.
    private func measureDepth() {
        deepestLevel = (0..<tree.numberOfRows).reduce(1) { max($0, tree.level(forRow: $1)) }
        adjustIndent()
    }

    override func layout() {
        super.layout()
        adjustIndent()
    }

    private func adjustIndent() {
        let step = max(1, min(14, floor((bounds.width - 140) / CGFloat(deepestLevel))))
        if step != tree.indentationPerLevel { tree.indentationPerLevel = step }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        // AppKit replays expansion notifications while reloading expanded rows.
        guard !reloading else { return }
        if let node = notification.userInfo?["NSObject"] as? Place {
            deepestLevel = max(deepestLevel, tree.level(forItem: node) + 1)
            adjustIndent()
            load(node)
        }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !reloading else { return }
        revealing = nil
        measureDepth()
    }

    private func load(_ node: Place) {
        guard let url = node.url, url.isFileURL else { return }
        let token = UUID()
        node.request = token
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak node, hidden = showHidden] in
            let folders = try? Files.list(url, hidden: hidden).filter(\.isFolder).sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            DispatchQueue.main.async { [weak self, weak node] in
                guard let self, let node, node.request == token else { return }
                node.request = nil
                let previous = Dictionary(node.children.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
                node.children = folders?.map { previous[$0.url.path] ?? Place($0.url, $0.name) } ?? []
                if node.children.isEmpty {
                    node.children = [Place(nil, folders == nil ? "Unavailable" : "No subfolders")]
                }
                guard self.tree.row(forItem: node) >= 0, self.tree.isItemExpanded(node) else { return }
                // Reloading an ancestor clears the native outline selection.
                let oldSelection = self.tree.selectedRow >= 0 ? self.tree.item(atRow: self.tree.selectedRow) : nil
                self.reloading = true
                self.tree.reloadItem(node, reloadChildren: true)
                self.reloading = false
                if self.revealing === node, let destination = self.destination {
                    self.reveal(destination, after: node)
                } else if let oldSelection, self.tree.selectedRow < 0 {
                    let row = self.tree.row(forItem: oldSelection)
                    if row >= 0 { self.tree.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
                }
            }
        }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        ((item as? Place)?.children ?? roots).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? Place)?.children ?? roots)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? Place)?.children.isEmpty == false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? Place)?.url != nil
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?,
                     item: Any) -> String? {
        (item as? Place)?.title
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        (item as? Place)?.divider == true ? 17 : 32
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let row = PlaceRow()
        row.divider = (item as? Place)?.divider == true
        return row
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Place, !node.divider else { return nil }
        let id = NSUserInterfaceItemIdentifier("PlaceCell")
        let cell = (tree.makeView(withIdentifier: id, owner: self) as? PlaceCell) ?? PlaceCell()
        cell.identifier = id
        cell.show(node)
        return cell
    }

    @objc private func openSelection() {
        guard tree.selectedRow >= 0, let url = (tree.item(atRow: tree.selectedRow) as? Place)?.url else { return }
        onNavigate?(url)
    }

    private func menu(for url: URL) -> NSMenu {
        if url == Locations.gallery {
            return NSMenu([ActionItem("Open Gallery", icon: "photo.on.rectangle") { [weak self] in self?.onNavigate?(url) }])
        }
        if url == Locations.trash || url == Locations.network {
            return NSMenu([ActionItem(url == Locations.trash ? "Open Trash" : "Map Network Drive…") { [weak self] in
                self?.onNavigate?(url)
            }])
        }
        let menu = NSMenu([
            ActionItem("Open", icon: "folder") { [weak self] in self?.onNavigate?(url) },
            ActionItem("Open in new tab", icon: "plus.square.on.square") { [weak self] in self?.onNewTab?(url) }
        ])
        if let drive = DriveList.entry(for: url) {
            menu.addItem(ActionItem("Eject “" + drive.root.lastPathComponent + "”", icon: "eject") { [weak self] in
                (self?.window?.windowController as? ExplorerController)?.eject(drive)
            })
        }
        if let saved = NetworkShare.saved().first(where: { $0.url == url }) {
            menu.addItem(.separator())
            menu.addItem(ActionItem("Forget network drive", icon: "minus.circle") { saved.remember(false) })
        }
        if url.isFileURL {
            menu.addItem(.separator())
            let pin = isPinned(url)
            menu.addItem(ActionItem(pin ? "Unpin from Quick access" : "Pin to Quick access",
                                    icon: pin ? "pin.slash" : "pin") { [weak self] in self?.togglePin(url) })
            menu.addItem(ActionItem("Copy as Path", icon: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            })
        }
        return menu
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        let row = tree.row(at: tree.convert(info.draggingLocation, from: nil))
        guard row >= 0, let node = tree.item(atRow: row) as? Place, let url = node.url,
              url.isFileURL, onDrop != nil, canDrop?(url) != false else { tree.spring.cancel(); return [] }
        let operation = drops.validate(info, to: url)
        guard !operation.isEmpty else { tree.spring.cancel(); return [] }
        tree.spring.update(info, to: url) { [weak self, weak node] in
            guard let self, let node, tree.row(forItem: node) == row, canDrop?(url) != false else { return }
            if !tree.isItemExpanded(node) { tree.expandItem(node) }
        }
        tree.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return operation
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo,
                     item: Any?, childIndex index: Int) -> Bool {
        tree.spring.cancel()
        guard let url = (item as? Place)?.url, url.isFileURL, let onDrop, canDrop?(url) != false else { return false }
        return drops.accept(info, to: url) { urls, move in onDrop(urls, url, move) }
    }
}

private final class FolderOutline: NSOutlineView {
    let spring = DragSpring()
    override func draggingExited(_ sender: NSDraggingInfo?) {
        spring.cancel()
        super.draggingExited(sender)
    }
    override func draggingEnded(_ sender: NSDraggingInfo) {
        spring.cancel()
        super.draggingEnded(sender)
    }
    var context: ((URL) -> NSMenu?)?
    var newTab: ((URL) -> Void)?

    private func location(_ event: NSEvent) -> URL? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        return index < 0 ? nil : (item(atRow: index) as? Place)?.url
    }

    override func menu(for event: NSEvent) -> NSMenu? { location(event).flatMap { context?($0) } }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), let url = location(event) {
            newTab?(url)
        } else if location(event) != nil {
            super.mouseDown(with: event)
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2, let url = location(event) { newTab?(url) }
        else { super.otherMouseDown(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        let previous = selectedRow
        if event.keyCode != 36 && event.keyCode != 76 {
            super.keyDown(with: event)
            guard previous != selectedRow else { return }
        }
        if let action { sendAction(action, to: target) }
    }
}

final class PlaceRow: NSTableRowView {
    var divider = false
    private var hovered = false { didSet { needsDisplay = true } }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func drawBackground(in dirtyRect: NSRect) {
        if divider {
            NSColor.separatorColor.setFill()
            NSRect(x: 9, y: floor(bounds.midY), width: bounds.width - 18, height: 1).fill()
        } else if hovered && !isSelected {
            Palette.hover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        if ExplorerTheme.isGlass {
            NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
            return
        }
        Palette.selection.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        Palette.accent.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: bounds.midY - 8, width: 3, height: 16),
                     xRadius: 1.5, yRadius: 1.5).fill()
    }
}

private final class PlaceCell: NSTableCellView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let pin = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.lineBreakMode = .byTruncatingTail
        pin.image = Icons.symbol("pin.fill", color: .secondaryLabelColor, size: 11)
        [icon, label, pin].forEach(addSubview)
        textField = label
        imageView = icon
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ node: Place) {
        label.stringValue = node.title
        label.textColor = node.url == nil ? .secondaryLabelColor : .labelColor
        label.font = .systemFont(ofSize: node.url == nil ? 12 : 13)
        pin.isHidden = !node.pinned
        toolTip = node.url?.isFileURL == true ? node.url?.path : nil
        icon.image = node.url.map { $0 == Locations.gallery
            ? Icons.symbol("photo.on.rectangle", color: .systemPink, size: 16) : Icons.image($0, size: 18) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let x: CGFloat = icon.image == nil ? 4 : 29
        icon.frame = NSRect(x: 3, y: bounds.midY - 9, width: 18, height: 18)
        label.frame = NSRect(x: x, y: bounds.midY - 8, width: max(0, bounds.width - x - (pin.isHidden ? 8 : 26)), height: 17)
        pin.frame = NSRect(x: bounds.maxX - 23, y: bounds.midY - 6, width: 12, height: 12)
    }
}
