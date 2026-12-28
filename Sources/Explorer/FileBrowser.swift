import AppKit

/// All presentations use one ordering. Only the visible presentation owns a selection.
final class FileBrowser: NSView {
    var onOpen: ((FileItem) -> Void)?
    var onSelection: (() -> Void)?
    var makeMenu: (() -> NSMenu)?
    var onDrop: (([URL], URL?, Bool) -> Void)?
    var canDrop: ((URL?) -> Bool)?
    var currentFolder: URL?

    private let drops = DropPolicy()
    let spring = DragSpring()
    private let table = FileTable()
    let tiles = FileGrid()
    private let tableScroll = BrowserScroll()
    private let gridScroll = BrowserScroll()
    private var updating = false
    private var lastWidth: CGFloat = -1
    private var wheelDelta: CGFloat = 0
    private var lastWheelTime: TimeInterval = 0
    private var collapsed = Set<String>()
    private(set) var checkboxes = BrowserOption.checkboxes.enabled()
    private(set) var showExtensions = BrowserOption.extensions.enabled()

    private(set) var sections = FileSections()
    private(set) var grouping = FileGrouping.none
    private var search = false
    private var hasCloudItems = false
    private weak var activeTab: ExplorerTab?
    private var preferenceKey: String?
    private(set) var loadingPreferences = false
    private var applyingColumns = false
    private var columns = ColumnPreferences()
    var viewStore = FolderViewStore()

    private static let definitions: [(id: String, title: String, width: CGFloat, minimum: CGFloat)] = [
        ("name", "Name", 300, 170), ("modified", "Date modified", 174, 122),
        ("kind", "Type", 145, 85), ("size", "Size", 94, 68),
        ("path", "Folder path", 250, 110), ("extension", "File extension", 130, 114),
        ("cloud", "Availability", 133, 108), ("tags", "Finder tags", 155, 91)
    ]

    /// Called while switching folders or tabs. Loading preferences must never
    /// record the outgoing tab's settings against the incoming folder.
    func configure(for visit: Visit, tab: ExplorerTab) {
        spring.cancel()
        collapsed.removeAll()
        loadingPreferences = true
        defer { loadingPreferences = false }
        let key = FolderViewSettings.key(for: visit)
        let defaults = FolderViewSettings(grid: tab.grid, iconSize: tab.iconSize,
            compact: UserDefaults.standard.bool(forKey: "compact"), sortKey: tab.sortKey, ascending: tab.ascending,
            mode: tab.viewMode)
        let settings = tab.folderViews[key] ?? (visit.overview ? nil : viewStore.load(key)) ?? defaults
        activeTab = tab
        preferenceKey = visit.overview ? nil : key
        grouping = settings.grouping
        display([], search: visit.searching, selecting: [])
        compact = settings.compact
        iconSize = settings.iconSize
        viewMode = settings.resolvedMode
        sort(by: settings.sortKey, ascending: settings.ascending)
        applyColumns(settings.columns)
        if !visit.overview { remember() }
    }

    func remember() {
        guard let key = preferenceKey, let tab = activeTab else { return }
        let settings = FolderViewSettings(grid: grid, iconSize: iconSize, compact: compact,
            sortKey: sortKey, ascending: ascending, grouping: grouping, columns: columns, mode: viewMode)
        // A tab's history holds at most 150 earlier visits. Keep independent
        // state while a folder is reachable with Back or Forward.
        if tab.folderViews.count >= 150, tab.folderViews[key] == nil {
            let history = Set((tab.back + tab.forward).map { FolderViewSettings.key(for: $0) })
            tab.folderViews = tab.folderViews.filter { history.contains($0.key) }
        }
        tab.folderViews[key] = settings
        tab.grid = grid
        tab.viewMode = viewMode
        tab.iconSize = iconSize
        tab.sortKey = sortKey
        tab.ascending = ascending
        if !loadingPreferences { viewStore.save(settings, for: key) }
    }

    func groupMenuItem(enabled: Bool) -> NSMenuItem {
        let parent = NSMenuItem(title: "Group by", action: nil, keyEquivalent: "")
        parent.isEnabled = enabled
        parent.image = Icons.symbol("rectangle.3.group", color: .labelColor, size: 13)
        let menu = NSMenu(FileGrouping.allCases.map { choice in
            ActionItem(choice.rawValue, checked: grouping == choice) { [weak self] in self?.group(by: choice) }
        })
        if sections.hasHeaders {
            menu.addItem(.separator())
            menu.addItem(ActionItem("Collapse All Groups", enabled: sections.groups.contains { !$0.collapsed }) { [weak self] in
                guard let self else { return }
                setCollapsed(Set(sections.groups.map(\.title)))
            })
            menu.addItem(ActionItem("Expand All Groups", enabled: !collapsed.isEmpty) { [weak self] in self?.setCollapsed([]) })
        }
        parent.submenu = menu
        return parent
    }

    func toggleGroup(_ title: String) {
        guard sections.hasHeaders, sections.groups.contains(where: { $0.title == title }) else { return }
        setCollapsed(collapsed.symmetricDifference([title]))
    }

    func setCollapsed(_ titles: Set<String>) {
        let previous = indexes
        collapsed = titles
        sections.setCollapsed(titles)
        reload(selecting: IndexSet(previous.filter { sections.isVisible($0) }), preserveScroll: true)
    }

    func group(by grouping: FileGrouping) {
        guard self.grouping != grouping else { return }
        collapsed.removeAll()
        self.grouping = grouping
        display(items, search: search, selecting: selected.map(\.url))
        remember()
    }

    func columnsMenuItem(enabled: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: "Columns", action: nil, keyEquivalent: "")
        item.isEnabled = enabled
        item.image = Icons.symbol("rectangle.split.3x1", color: .labelColor, size: 13)
        item.submenu = columnMenu()
        return item
    }

    fileprivate func columnMenu() -> NSMenu {
        let items = table.tableColumns.map { column in
            let key = column.identifier.rawValue, visible = !column.isHidden
            return ActionItem(column.title, enabled: key != "name", checked: visible) { [weak self] in
                guard let self else { return }
                columns.shown[key] = !visible
                applyColumns(columns)
                remember()
            }
        }
        return NSMenu(items + [
            .separator(),
            ActionItem("Size All Columns to Fit") { [weak self] in self?.fitColumns() },
            ActionItem("Reset Columns") { [weak self] in self?.applyColumns(ColumnPreferences()); self?.remember() }
        ])
    }

    func fitColumns() {
        for (index, column) in table.tableColumns.enumerated() where !column.isHidden {
            columns.widths[column.identifier.rawValue] = tableView(table, sizeToFitWidthOfColumn: index)
        }
        applyColumns(columns)
        remember()
    }

    func viewOptions() -> [NSMenuItem] {
        let defaults = viewStore.defaults
        return BrowserOption.allCases.map { option in
            let item = ActionItem(option.rawValue, checked: option.enabled(in: defaults)) {
                option.toggle(in: defaults)
            }
            if option == .windowsMouse {
                item.toolTip = "Ctrl-click to select, Ctrl-drag to copy, Shift-drag to move and Ctrl-scroll to change views."
            }
            return item
        }
    }

    @objc private func optionsChanged(_ note: Notification) {
        guard let defaults = note.object as? UserDefaults, defaults === viewStore.defaults else { return }
        checkboxes = BrowserOption.checkboxes.enabled(in: defaults)
        showExtensions = BrowserOption.extensions.enabled(in: defaults)
        reload(selecting: indexes, preserveScroll: true, notify: false)
    }

    private func applyColumns(_ preferences: ColumnPreferences) {
        applyingColumns = true
        columns = preferences
        let requested = preferences.order.isEmpty ? Self.definitions.map(\.id) : preferences.order
        for (to, id) in requested.prefix(table.tableColumns.count).enumerated() {
            let from = table.column(withIdentifier: .init(id))
            if from >= 0 && to != from { table.moveColumn(from, toColumn: to) }
        }
        for definition in Self.definitions {
            let width = preferences.widths[definition.id] ?? definition.width
            table.tableColumn(withIdentifier: .init(definition.id))?.width = max(definition.minimum, width)
        }
        applyingColumns = false
        lastWidth = -1
        needsLayout = true
        layoutSubtreeIfNeeded()
        table.headerView?.needsDisplay = true
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        if grid && bounds.width < oldSize.width {
            let scroller = max(0, oldSize.width - gridScroll.contentSize.width)
            tiles.prepareForResize(to: NSSize(width: bounds.width - scroller, height: bounds.height))
        }
        super.resizeSubviews(withOldSize: oldSize)
    }

    override func layout() {
        super.layout()
        if grid { tiles.updateMetrics() }
        let width = tableScroll.contentSize.width
        guard width > 0, width != lastWidth, !applyingColumns else { return }
        lastWidth = width
        applyingColumns = true
        defer { applyingColumns = false }
        let list = table.tableColumns
        guard let name = table.tableColumn(withIdentifier: .init("name")) else { return }
        for column in list where column !== name {
            let id = column.identifier.rawValue
            let automatic: Bool
            switch id {
            case "modified": automatic = width >= (search ? 700 : 455)
            case "kind": automatic = width >= (search ? 860 : 635)
            case "size": automatic = width >= 235
            case "path": automatic = search
            case "cloud": automatic = hasCloudItems && width >= (search ? 1050 : 820)
            default: automatic = false
            }
            let visible = columns.shown[id] ?? automatic
            if column.isHidden == visible { column.isHidden = !visible }
        }
        let fixed = list.filter { $0 !== name && !$0.isHidden }.reduce(0) { $0 + $1.width }
        name.minWidth = width < 270 ? 130 : 170
        name.width = max(name.minWidth, columns.widths["name"] ?? floor(width - fixed))
    }

    private(set) var items: [FileItem] = []
    private(set) var sortKey = "name"
    private(set) var ascending = true

    var grid: Bool {
        get { viewMode != .details }
        set { viewMode = newValue ? .icons : .details }
    }

    var viewMode = FileViewMode.details {
        didSet {
            guard oldValue != viewMode else { return }
            let selection = selectedIndices(inGrid: oldValue != .details)
            let refocus = window?.firstResponder === table || window?.firstResponder === tiles
            updating = true
            // A hidden scroll view still lays out on resize. Empty its backing
            // rows before another directory can invalidate their indexes.
            if oldValue == .details { table.reloadData() }
            if !grid { tiles.reloadData() }
            tableScroll.isHidden = grid
            gridScroll.isHidden = !grid
            if grid {
                gridScroll.hasHorizontalScroller = viewMode == .list
                gridScroll.hasVerticalScroller = viewMode != .list
                tiles.setPresentation(viewMode)
            }
            reload(selecting: selection)
            if !loadingPreferences { remember() }
            if refocus { focus() }
        }
    }
    var compact = false {
        didSet {
            guard oldValue != compact else { return }
            table.rowHeight = compact ? 24 : 32
            if !loadingPreferences { remember() }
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

    private func selectedIndices(inGrid: Bool) -> IndexSet {
        if inGrid { return IndexSet(tiles.selectionIndexPaths.compactMap { sections.item(at: $0) }) }
        return IndexSet(table.selectedRowIndexes.compactMap { sections.item(atRow: $0) })
    }
    private var indexes: IndexSet { selectedIndices(inGrid: grid) }
    private func tableRows(_ files: IndexSet) -> IndexSet {
        IndexSet(files.filter { items.indices.contains($0) && sections.isVisible($0) }.map { sections.row(forItem: $0) })
    }
    private func gridPaths(_ files: IndexSet) -> Set<IndexPath> {
        Set(files.filter { items.indices.contains($0) && sections.isVisible($0) }.map { sections.path(forItem: $0) })
    }
    var selected: [FileItem] { indexes.compactMap { items.indices.contains($0) ? items[$0] : nil } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        table.browser = self
        table.style = .plain
        table.backgroundColor = Palette.surface
        table.rowHeight = 32
        table.intercellSpacing = .zero
        table.usesAutomaticRowHeights = false
        table.allowsColumnReordering = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.focusRingType = .none
        table.target = self
        table.doubleAction = #selector(doubleClick)
        table.headerView = DetailsHeader(frame: NSRect(x: 0, y: 0, width: 0, height: 32))
        table.cornerView = nil
        for (id, title, width, minWidth) in Self.definitions {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.minWidth = minWidth
            column.width = width
            column.isHidden = ["path", "extension", "cloud", "tags"].contains(id)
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
            scroll.browser = self
            scroll.frame = bounds
            scroll.autoresizingMask = [.width, .height]
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.backgroundColor = Palette.surface
            document.frame = scroll.contentView.bounds
            scroll.documentView = document
            addSubview(scroll)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(optionsChanged),
                                               name: BrowserOption.changed, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    func display(_ items: [FileItem], search: Bool, selecting urls: [URL], preserveScroll: Bool = false) {
        let paths = Set(urls.map(\.path))
        let revealNewSelection = preserveScroll && !paths.isEmpty && !paths.isSubset(of: selected.map { $0.url.path })
        updating = true
        let cloudItems = items.contains { $0.cloud != nil }
        if self.search != search || hasCloudItems != cloudItems {
            self.search = search
            hasCloudItems = cloudItems
            lastWidth = -1
            needsLayout = true
        }
        var sorted = items.sorted(by: precedes)
        sections = FileSections(&sorted, by: grouping)
        self.items = sorted
        let rows = paths.isEmpty ? IndexSet() : IndexSet(self.items.indices.filter { paths.contains(self.items[$0].url.path) })
        if !collapsed.isEmpty {
            // An explicit reveal after a paste or rename must never select a hidden item.
            for group in sections.groups where rows.intersects(integersIn: group.files) {
                collapsed.remove(group.title)
            }
            sections.setCollapsed(collapsed)
        }
        reload(selecting: rows, preserveScroll: preserveScroll && (!revealNewSelection || rows.isEmpty))
    }

    private func reload(selecting rows: IndexSet, preserveScroll: Bool = false, notify: Bool = true) {
        updating = true
        if grid {
            tiles.reloadData()
            tiles.selectionIndexPaths = gridPaths(rows)
            if !preserveScroll {
                if let first = rows.first {
                    tiles.reveal(sections.path(forItem: first))
                } else {
                    tiles.scroll(.zero)
                }
            }
        } else {
            table.reloadData()
            table.selectRowIndexes(tableRows(rows), byExtendingSelection: false)
            if !preserveScroll {
                if let first = rows.first { table.scrollRowToVisible(sections.row(forItem: first)) }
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

    func toggleSelection(_ index: Int) {
        guard items.indices.contains(index), sections.isVisible(index) else { return }
        focus()
        select(indexes.symmetricDifference([index]))
    }

    func controlClick(_ event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown, event.modifierFlags.contains(.control),
              !isHiddenOrHasHiddenAncestor, BrowserOption.windowsMouse.enabled(in: viewStore.defaults) else { return false }
        let document: NSView = grid ? tiles : table
        let point = document.convert(event.locationInWindow, from: nil)
        guard document.visibleRect.contains(point) else { return false }
        let index = grid ? tiles.indexPathForItem(at: point).flatMap { sections.item(at: $0) }
                         : sections.item(atRow: table.row(at: point))
        guard let index else { return false }
        toggleSelection(index)
        return true
    }

    func zoomWheel(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.control), BrowserOption.windowsMouse.enabled(in: viewStore.defaults),
              event.scrollingDeltaY != 0 else { return false }
        guard event.momentumPhase.isEmpty else { return true }
        if event.timestamp - lastWheelTime > 0.35 { wheelDelta = 0 }
        lastWheelTime = event.timestamp
        wheelDelta += event.scrollingDeltaY
        guard !event.hasPreciseScrollingDeltas || abs(wheelDelta) >= 28 else { return true }
        zoom(larger: wheelDelta > 0)
        wheelDelta = 0
        return true
    }

    func zoom(larger: Bool) {
        let modes: [(FileViewMode, Int?)] = [(.content, nil), (.tiles, nil), (.details, nil), (.list, nil),
                                             (.icons, 32), (.icons, 48), (.icons, 74), (.icons, 128)]
        guard let current = modes.firstIndex(where: { $0.0 == viewMode && ($0.1 == nil || $0.1 == iconSize) }) else { return }
        let next = current + (larger ? 1 : -1)
        guard modes.indices.contains(next) else { return }
        if let size = modes[next].1 { iconSize = size }
        viewMode = modes[next].0
    }

    func select(_ rows: IndexSet) {
        if grid {
            tiles.selectionIndexPaths = gridPaths(rows)
            onSelection?()
        } else {
            table.selectRowIndexes(tableRows(rows), byExtendingSelection: false)
        }
    }

    func menu(forIndex index: Int?) -> NSMenu? {
        focus()
        if let index, items.indices.contains(index) {
            if !indexes.contains(index) { select([index]) }
        } else { clearSelection() }
        return makeMenu?()
    }

    @objc private func doubleClick() {
        if let index = sections.item(atRow: table.clickedRow) { open(index) }
    }

    /// Scroll the selected row or tile into view before placing a field editor.
    func renameAnchor() -> NSRect? {
        guard let index = indexes.first else { return nil }
        if grid {
            let path = sections.path(forItem: index)
            tiles.reveal(path)
            tiles.layoutSubtreeIfNeeded()
            guard let text = tiles.item(at: path)?.textField else { return nil }
            return text.convert(text.bounds, to: self)
        }
        let row = sections.row(forItem: index)
        let column = table.column(withIdentifier: .init("name"))
        guard column >= 0 else { return nil }
        table.scrollRowToVisible(row)
        table.scrollColumnToVisible(column)
        table.layoutSubtreeIfNeeded()
        let frame = table.frameOfCell(atColumn: column, row: row)
        let start: CGFloat = checkboxes ? 62 : 40
        let rightInset: CGFloat = items[index].cloud == nil ? 10 : 30
        let label = NSRect(x: frame.minX + start, y: frame.midY - 9, width: max(30, frame.width - start - rightInset), height: 18)
        return table.convert(label, to: self)
    }

    func open(_ index: Int) {
        guard items.indices.contains(index) else { return }
        onOpen?(items[index])
    }

    func sort(by key: String, ascending: Bool) {
        guard table.tableColumns.contains(where: { $0.identifier.rawValue == key }) else { return }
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
        case "cloud": order = (a.cloud?.state.rawValue ?? "").localizedStandardCompare(b.cloud?.state.rawValue ?? "")
        case "tags": order = a.tags.joined(separator: ", ").localizedStandardCompare(b.tags.joined(separator: ", "))
        case "extension": order = a.url.pathExtension.localizedStandardCompare(b.url.pathExtension)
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
        // Hover may already have opened a different folder in the drag's
        // source view. DropPolicy checks the actual URLs for self-drops.
        if let index = folderIndex {
            guard items.indices.contains(index), items[index].isFolder else { return nil }
            let url = items[index].url
            return canDrop?(url) == false ? nil : url
        }
        return canDrop?(nil) == false ? nil : currentFolder
    }

    func dropOperation(_ info: NSDraggingInfo, folderIndex: Int?) -> NSDragOperation {
        guard let folder = dropFolder(info, folderIndex: folderIndex) else { spring.cancel(); return [] }
        let op = drops.validate(info, to: folder)
        if let index = folderIndex, !op.isEmpty {
            spring.update(info, to: folder) { [weak self] in
                guard let self, items.indices.contains(index), items[index].url == folder,
                      items[index].isFolder, canDrop?(folder) != false else { return }
                open(index)
            }
        } else { spring.cancel() }
        return op
    }

    func acceptDrop(_ info: NSDraggingInfo, folderIndex: Int?) -> Bool {
        spring.cancel()
        guard let folder = dropFolder(info, folderIndex: folderIndex), let onDrop else { return false }
        return drops.accept(info, to: folder) { urls, move in
            onDrop(urls, folderIndex == nil ? nil : folder, move)
        }
    }
}

extension FileBrowser: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { grid ? 0 : sections.rowCount }

    func tableViewColumnDidMove(_ notification: Notification) {
        guard !applyingColumns, !loadingPreferences else { return }
        columns.order = table.tableColumns.map { $0.identifier.rawValue }
        remember()
    }

    func tableViewColumnDidResize(_ notification: Notification) {
        guard !applyingColumns, !loadingPreferences,
              let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn else { return }
        columns.widths[column.identifier.rawValue] = column.width
        lastWidth = -1
        needsLayout = true
        remember()
    }

    func tableView(_ tableView: NSTableView, sizeToFitWidthOfColumn index: Int) -> CGFloat {
        guard tableView.tableColumns.indices.contains(index) else { return 100 }
        let column = tableView.tableColumns[index]
        let id = column.identifier.rawValue
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13)]
        var width = (column.title as NSString).size(withAttributes: attributes).width + 42
        // Avoid unbounded layout work in folders with very large item counts.
        for file in items.prefix(2000) {
            let text = DetailsCell.value(for: file, column: id, showExtensions: showExtensions) as NSString
            let iconPadding: CGFloat = (checkboxes ? 80 : 58) + (file.cloud == nil ? 0 : 20)
            width = max(width, text.size(withAttributes: attributes).width + (id == "name" ? iconPadding : 24))
        }
        return max(column.minWidth, min(ceil(width), 900))
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { sections.header(at: row) != nil }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { sections.item(atRow: row) != nil }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key else { return }
        sortKey = key
        ascending = descriptor.ascending
        tableView.headerView?.needsDisplay = true
        if !updating && !loadingPreferences {
            display(items, search: search, selecting: selected.map(\.url))
            remember()
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) { selectionChanged(inGrid: false) }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        sections.item(atRow: row).map { items[$0].name }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { DetailsRow() }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        if let group = sections.group(atRow: row) {
            let header = tableView.makeView(withIdentifier: FileGroupHeader.id, owner: nil) as? FileGroupHeader ?? FileGroupHeader()
            header.identifier = FileGroupHeader.id
            header.configure(group, browser: self)
            return header
        }
        guard let id = column?.identifier, let index = sections.item(atRow: row) else { return nil }
        let item = items[index]
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? DetailsCell ?? DetailsCell(id: id)
        cell.configure(item: item, cut: isCut(item), browser: self, selected: tableView.isRowSelected(row))
        return cell
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let index = sections.item(atRow: row), items[index].url.isFileURL else { return nil }
        return items[index].url as NSURL
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow: Int,
                   proposedDropOperation: NSTableView.DropOperation) -> NSDragOperation {
        let row = tableView.row(at: tableView.convert(info.draggingLocation, from: nil))
        let folder = sections.item(atRow: row).flatMap { items[$0].isFolder ? $0 : nil }
        tableView.setDropRow(folder == nil ? -1 : row, dropOperation: .on)
        return dropOperation(info, folderIndex: folder)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        acceptDrop(info, folderIndex: sections.item(atRow: row))
    }
}

private final class BrowserScroll: NSScrollView {
    weak var browser: FileBrowser?
    override func scrollWheel(with event: NSEvent) {
        if browser?.zoomWheel(event) != true { super.scrollWheel(with: event) }
    }
}

private final class FileTable: NSTableView {
    weak var browser: FileBrowser?
    override func draggingExited(_ sender: NSDraggingInfo?) {
        browser?.spring.cancel()
        super.draggingExited(sender)
    }
    override func draggingEnded(_ sender: NSDraggingInfo) {
        browser?.spring.cancel()
        super.draggingEnded(sender)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        return browser?.menu(forIndex: browser?.sections.item(atRow: row))
    }
}

private final class DetailsHeader: NSTableHeaderView {
    override func menu(for event: NSEvent) -> NSMenu? {
        (tableView as? FileTable)?.browser?.columnMenu()
    }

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
            let x = frame.minX + (column.identifier.rawValue == "name" ? 16 : 10)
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
    override var isSelected: Bool {
        didSet {
            for case let cell as DetailsCell in subviews { cell.check?.state = isSelected ? .on : .off }
        }
    }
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
    private var badge: NSImageView?
    private(set) var check: SelectionCheck?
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

    static func value(for item: FileItem, column: String, showExtensions: Bool) -> String {
        switch column {
        case "modified": return item.modified.map { dates.string(from: $0) } ?? ""
        case "kind": return item.kind
        case "tags": return item.tags.joined(separator: ", ")
        case "cloud": return item.cloud?.state.rawValue ?? ""
        case "size": return item.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
        case "path": return item.url.deletingLastPathComponent().path
        case "extension": return item.isFolder ? "" : item.url.pathExtension
        default: return item.label(showExtensions: showExtensions)
        }
    }

    func configure(item: FileItem, cut: Bool, browser: FileBrowser, selected: Bool) {
        let value = Self.value(for: item, column: identifier?.rawValue ?? "name", showExtensions: browser.showExtensions)
        if identifier?.rawValue == "name" {
            if browser.checkboxes {
                if check == nil {
                    let button = SelectionCheck()
                    addSubview(button)
                    check = button
                }
                check?.configure(item, browser: browser, selected: selected)
            } else {
                check?.removeFromSuperview()
                check = nil
            }
            needsLayout = true
            badge?.removeFromSuperview()
            if let cloud = item.cloud {
                let view = badge ?? NSImageView()
                view.image = cloud.badge(size: 13)
                view.toolTip = cloud.label
                view.setAccessibilityLabel(cloud.label)
                addSubview(view)
                badge = view
            } else { badge = nil }
            imageView?.image = item.displayIcon(size: 20)
            imageView?.alphaValue = cut || item.isHidden ? 0.48 : 1
        }
        textField?.stringValue = value
        toolTip = identifier?.rawValue == "name" ? item.displayTip : value
    }

    override func layout() {
        super.layout()
        check?.frame = NSRect(x: 10, y: bounds.midY - 9, width: 18, height: 18)
        let offset: CGFloat = check == nil ? 0 : 22
        imageView?.frame = NSRect(x: 14 + offset, y: bounds.midY-10, width: 20, height: 20)
        let inset: CGFloat = imageView == nil ? 8 : 40 + offset
        badge?.frame = NSRect(x: bounds.width - 24, y: bounds.midY - 8, width: 16, height: 16)
        textField?.frame = NSRect(x: inset, y: bounds.midY-8, width: max(0, bounds.width-inset-(badge == nil ? 10 : 30)), height: 17)
    }
}
