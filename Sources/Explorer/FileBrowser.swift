import AppKit

/// Both presentations use one ordering. Only the visible presentation owns a selection.
final class FileBrowser: NSView {
    var onOpen: ((FileItem) -> Void)?
    var onSelection: (() -> Void)?
    var makeMenu: (() -> NSMenu)?
    var onDrop: (([URL], URL?, Bool) -> Void)?
    var canDrop: ((URL?) -> Bool)?
    var currentFolder: URL?

    private let drops = DropPolicy()
    private let table = FileTable()
    let tiles = FileGrid()
    private let tableScroll = NSScrollView()
    private let gridScroll = NSScrollView()
    private var updating = false
    private var lastWidth: CGFloat = -1

    override func layout() {
        super.layout()
        // Keep names and sizes visible when two panes share a narrow window.
        let width = tableScroll.contentSize.width
        guard width > 0, width != lastWidth else { return }
        lastWidth = width
        let columns = table.tableColumns
        let searching = !columns[4].isHidden
        for (index, threshold) in [(1, searching ? 700 : 455), (2, searching ? 860 : 635), (3, 235)] {
            let column = table.tableColumns[index]
            let hide = width < CGFloat(threshold)
            if column.isHidden != hide { column.isHidden = hide }
        }
        // AppKit resizes the first column before it hides the optional columns.
        // Recompute it from the final visible set so the right edge stays in view.
        let fixed = columns.dropFirst().filter { !$0.isHidden }.reduce(0) { $0 + $1.width }
        columns[0].minWidth = width < 270 ? 130 : 170
        columns[0].width = max(columns[0].minWidth, floor(width - fixed))
    }
    private(set) var items: [FileItem] = []
    private(set) var sortKey = "name"
    private(set) var ascending = true

    var grid = false {
        didSet {
            guard oldValue != grid else { return }
            let selection = oldValue ? tiles.selectionIndexes : table.selectedRowIndexes
            let refocus = window?.firstResponder === table || window?.firstResponder === tiles
            // A hidden scroll view still lays out on resize. Empty its backing
            // rows before another directory can invalidate their indexes.
            if grid { table.reloadData() } else { tiles.reloadData() }
            tableScroll.isHidden = grid
            gridScroll.isHidden = !grid
            reload(selecting: selection)
            if refocus { focus() }
        }
    }
    var compact = false {
        didSet {
            guard oldValue != compact else { return }
            table.rowHeight = compact ? 24 : 32
            if !grid { reload(selecting: indexes, preserveScroll: true, notify: false) }
        }
    }
    var cutURLs = Set<URL>() {
        didSet {
            guard oldValue != cutURLs else { return }
            cutPaths = Set(cutURLs.map(\.path))
            reload(selecting: indexes, preserveScroll: true, notify: false)
        }
    }
    private var cutPaths = Set<String>()
    func isCut(_ item: FileItem) -> Bool { cutPaths.contains(item.url.path) }

    private var indexes: IndexSet { grid ? tiles.selectionIndexes : table.selectedRowIndexes }
    var selected: [FileItem] { indexes.compactMap { items.indices.contains($0) ? items[$0] : nil } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        table.browser = self
        table.style = .plain
        table.backgroundColor = Palette.surface
        table.rowHeight = 32
        table.intercellSpacing = .zero
        table.usesAutomaticRowHeights = false
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.focusRingType = .none
        table.target = self
        table.doubleAction = #selector(doubleClick)
        table.headerView = DetailsHeader(frame: NSRect(x: 0, y: 0, width: 0, height: 32))
        table.cornerView = nil
        let columns: [(String, String, CGFloat, CGFloat)] = [
            ("name", "Name", 300, 170),
            ("modified", "Date modified", 174, 122),
            ("kind", "Type", 145, 85),
            ("size", "Size", 94, 68),
            ("path", "Folder path", 250, 110)
        ]
        for (id, title, width, minWidth) in columns {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.minWidth = minWidth
            column.width = width
            column.isHidden = id == "path"
            column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
            table.addTableColumn(column)
        }
        table.sortDescriptors = [NSSortDescriptor(key: sortKey, ascending: ascending)]
        table.delegate = self
        table.dataSource = self
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: false)
        table.setAccessibilityLabel("Files in details view")
        tiles.browser = self
        tiles.dataSource = self
        tiles.delegate = self
        gridScroll.isHidden = true
        tableScroll.hasHorizontalScroller = true
        for (scroll, document) in [(tableScroll, table as NSView), (gridScroll, tiles)] {
            scroll.frame = bounds
            scroll.autoresizingMask = [.width, .height]
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.backgroundColor = Palette.surface
            document.frame = scroll.contentView.bounds
            scroll.documentView = document
            addSubview(scroll)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func display(_ items: [FileItem], search: Bool, selecting urls: [URL], preserveScroll: Bool = false) {
        let paths = Set(urls.map(\.path))
        let revealNewSelection = preserveScroll && !paths.isEmpty && !paths.isSubset(of: selected.map { $0.url.path })
        updating = true
        if let pathColumn = table.tableColumns.last, pathColumn.isHidden == search {
            pathColumn.isHidden = !search
            lastWidth = -1
            needsLayout = true
            if !search && sortKey == "path" { sort(by: "name", ascending: true) }
        }
        self.items = items.sorted(by: precedes)
        let rows = paths.isEmpty ? IndexSet() : IndexSet(self.items.indices.filter { paths.contains(self.items[$0].url.path) })
        reload(selecting: rows, preserveScroll: preserveScroll && (!revealNewSelection || rows.isEmpty))
    }

    private func reload(selecting rows: IndexSet, preserveScroll: Bool = false, notify: Bool = true) {
        updating = true
        if grid {
            tiles.reloadData()
            tiles.selectionIndexes = rows
            if !preserveScroll {
                if let first = rows.first {
                    tiles.scrollToItems(at: [IndexPath(item: first, section: 0)], scrollPosition: .nearestHorizontalEdge)
                } else {
                    tiles.scroll(.zero)
                }
            }
        } else {
            table.reloadData()
            table.selectRowIndexes(rows, byExtendingSelection: false)
            if !preserveScroll {
                if let first = rows.first { table.scrollRowToVisible(first) }
                else { table.scroll(.zero) }
            }
        }
        updating = false
        if notify { onSelection?() }
    }

    func applyTheme() {
        reload(selecting: indexes, preserveScroll: true, notify: false)
        table.headerView?.needsDisplay = true
    }

    func focus() { window?.makeFirstResponder(grid ? tiles : table) }
    func selectAllFiles() { select(IndexSet(items.indices)) }
    func clearSelection() { select([]) }

    func select(_ rows: IndexSet) {
        if grid {
            tiles.selectionIndexes = rows
            onSelection?()
        } else {
            table.selectRowIndexes(rows, byExtendingSelection: false)
        }
    }

    func menu(forIndex index: Int?) -> NSMenu? {
        focus()
        if let index, items.indices.contains(index) {
            if !indexes.contains(index) { select([index]) }
        } else { clearSelection() }
        return makeMenu?()
    }

    @objc private func doubleClick() { open(table.clickedRow) }

    func open(_ index: Int) {
        guard items.indices.contains(index) else { return }
        onOpen?(items[index])
    }

    func sort(by key: String, ascending: Bool) {
        guard table.tableColumns.contains(where: { $0.identifier.rawValue == key && (key != "path" || !$0.isHidden) }) else { return }
        table.sortDescriptors = [NSSortDescriptor(key: key, ascending: ascending)]
    }

    private func precedes(_ a: FileItem, _ b: FileItem) -> Bool {
        if a.isFolder != b.isFolder { return a.isFolder }
        let order: ComparisonResult
        switch sortKey {
        case "modified": order = (a.modified ?? .distantPast).compare(b.modified ?? .distantPast)
        case "size":
            if a.size != b.size { return ascending ? (a.size ?? -1) < (b.size ?? -1) : (a.size ?? -1) > (b.size ?? -1) }
            order = .orderedSame
        case "kind": order = a.kind.localizedStandardCompare(b.kind)
        case "path": order = a.url.deletingLastPathComponent().path.localizedStandardCompare(b.url.deletingLastPathComponent().path)
        default: order = a.name.localizedStandardCompare(b.name)
        }
        if order != .orderedSame { return ascending ? order == .orderedAscending : order == .orderedDescending }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }

    func selectionChanged(inGrid: Bool) {
        if !updating && grid == inGrid { onSelection?() }
    }

    private func dropFolder(_ info: NSDraggingInfo, folderIndex: Int?) -> URL? {
        guard onDrop != nil else { return nil }
        if let source = info.draggingSource as? NSView, source === table || source === tiles {
            if let folderIndex, indexes.contains(folderIndex) { return nil }
            if folderIndex == nil && !NSEvent.modifierFlags.contains(.option) { return nil }
        }
        if let index = folderIndex {
            guard items.indices.contains(index), items[index].isFolder else { return nil }
            let url = items[index].url
            return canDrop?(url) == false ? nil : url
        }
        return canDrop?(nil) == false ? nil : currentFolder
    }

    func dropOperation(_ info: NSDraggingInfo, folderIndex: Int?) -> NSDragOperation {
        guard let folder = dropFolder(info, folderIndex: folderIndex) else { return [] }
        return drops.validate(info, to: folder)
    }

    func acceptDrop(_ info: NSDraggingInfo, folderIndex: Int?) -> Bool {
        guard let folder = dropFolder(info, folderIndex: folderIndex), let onDrop else { return false }
        return drops.accept(info, to: folder) { urls, move in
            onDrop(urls, folderIndex == nil ? nil : folder, move)
        }
    }
}

extension FileBrowser: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { grid ? 0 : items.count }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key else { return }
        sortKey = key
        ascending = descriptor.ascending
        tableView.headerView?.needsDisplay = true
        if !updating { display(items, search: table.tableColumns.last?.isHidden == false, selecting: selected.map(\.url)) }
    }

    func tableViewSelectionDidChange(_ notification: Notification) { selectionChanged(inGrid: false) }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        items[row].name
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { DetailsRow() }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let id = column?.identifier, items.indices.contains(row) else { return nil }
        let item = items[row]
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? DetailsCell ?? DetailsCell(id: id)
        cell.configure(item: item, cut: isCut(item))
        return cell
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        items[row].url.isFileURL ? items[row].url as NSURL : nil
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow: Int,
                   proposedDropOperation: NSTableView.DropOperation) -> NSDragOperation {
        let row = tableView.row(at: tableView.convert(info.draggingLocation, from: nil))
        let folder = items.indices.contains(row) && items[row].isFolder ? row : nil
        tableView.setDropRow(folder ?? -1, dropOperation: .on)
        return dropOperation(info, folderIndex: folder)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        acceptDrop(info, folderIndex: row >= 0 ? row : nil)
    }
}

private final class FileTable: NSTableView {
    weak var browser: FileBrowser?
    override func menu(for event: NSEvent) -> NSMenu? {
        browser?.menu(forIndex: row(at: convert(event.locationInWindow, from: nil)))
    }
}

private final class DetailsHeader: NSTableHeaderView {
    override func draw(_ dirtyRect: NSRect) {
        guard let tableView else { return }
        Palette.surface.setFill()
        bounds.fill()
        let sort = tableView.sortDescriptors.first
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        for (index, column) in tableView.tableColumns.enumerated() where !column.isHidden {
            let frame = headerRect(ofColumn: index)
            let sorted = sort?.key == column.identifier.rawValue
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: sorted ? NSColor.labelColor : NSColor.secondaryLabelColor
            ]
            let title = column.title as NSString
            let size = title.size(withAttributes: attributes)
            let x = frame.minX + (index == 0 ? 16 : 10)
            title.draw(at: NSPoint(x: x, y: floor(frame.midY - size.height / 2)), withAttributes: attributes)
            if sorted {
                let symbol = sort?.ascending == true ? "chevron.up" : "chevron.down"
                let image = Icons.symbol(symbol, color: Palette.accent, size: 9)
                image.draw(in: NSRect(x: x + size.width + 6, y: floor(frame.midY - image.size.height/2),
                                      width: image.size.width, height: image.size.height),
                           from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            Palette.line.setFill()
            NSRect(x: frame.maxX-1, y: frame.minY+7, width: 1, height: frame.height-14).fill()
        }
        Palette.line.setFill()
        NSRect(x: bounds.minX, y: bounds.maxY-1, width: bounds.width, height: 1).fill()
    }
}

private final class DetailsRow: NSTableRowView {
    private var hovering = false { didSet { needsDisplay = true } }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                      owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func drawBackground(in dirtyRect: NSRect) {
        if hovering && !isSelected { Palette.hover.setFill(); bounds.fill() }
    }
    override func drawSelection(in dirtyRect: NSRect) {
        if ExplorerTheme.isGlass {
            NSColor.controlAccentColor.withAlphaComponent(0.19).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 1), xRadius: 8, yRadius: 8).fill()
        } else {
            Palette.selection.setFill()
            bounds.fill()
        }
    }
}

private final class DetailsCell: NSTableCellView {
    private static let dates: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    init(id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: 13)
        if id.rawValue == "name" {
            let icon = NSImageView()
            addSubview(icon)
            imageView = icon
            label.lineBreakMode = .byTruncatingMiddle
        } else {
            label.textColor = .secondaryLabelColor
            if id.rawValue == "size" { label.alignment = .right }
        }
        addSubview(label)
        textField = label
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(item: FileItem, cut: Bool) {
        let value: String
        switch identifier?.rawValue {
        case "modified": value = item.modified.map { Self.dates.string(from: $0) } ?? ""
        case "kind": value = item.kind
        case "size": value = item.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
        case "path": value = item.url.deletingLastPathComponent().path
        default:
            value = item.name
            imageView?.image = Icons.image(item.url, size: 20)
            imageView?.alphaValue = cut || item.isHidden ? 0.48 : 1
        }
        textField?.stringValue = value
        toolTip = identifier?.rawValue == "name" ? Locations.displayPath(item.url) : value
    }

    override func layout() {
        super.layout()
        imageView?.frame = NSRect(x: 14, y: bounds.midY-10, width: 20, height: 20)
        let inset: CGFloat = imageView == nil ? 8 : 40
        textField?.frame = NSRect(x: inset, y: bounds.midY-8, width: max(0, bounds.width-inset-10), height: 17)
    }
}
