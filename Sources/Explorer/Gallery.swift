import AppKit

extension ExplorerController {
    func showGallery() { GalleryController.open(from: self) }
}

final class GalleryWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard attachedSheet == nil else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.control, .command, .shift, .option])
        if flags.isEmpty && event.keyCode == 53 { performClose(nil); return true }
        if flags == .control || flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w": performClose(nil); return true
            case "r": (windowController as? GalleryController)?.refresh(); return true
            default: break
            }
        }
        if flags.isEmpty && event.keyCode == 96 { (windowController as? GalleryController)?.refresh(); return true }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class GalleryController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static var current: GalleryController?
    private static let scans: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private weak var hostExplorer: ExplorerController?
    private let defaults: UserDefaults
    private let canvas = GalleryCanvas()
    private var job: BlockOperation?
    private var choosing = false
    private(set) var library = GalleryLibrary()
    let thumbnails = NSCache<NSURL, NSImage>()
    var grid: GalleryGrid { canvas.grid }
    var timeline: NSTableView { canvas.timeline }

    static func open(from owner: ExplorerController) {
        let gallery = current ?? GalleryController()
        let refresh = current == nil
        current = gallery
        gallery.hostExplorer = owner
        gallery.showWindow(nil)
        gallery.window?.makeKeyAndOrderFront(nil)
        if refresh { gallery.refresh() }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let w = GalleryWindow(contentRect: NSRect(x: 0, y: 0, width: 1030, height: 672),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: w)
        w.title = "Gallery"
        w.minSize = NSSize(width: 670, height: 425)
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.delegate = self
        w.contentView = canvas
        w.center()
        thumbnails.totalCostLimit = 48 * 1_024 * 1_024
        timeline.delegate = self
        timeline.dataSource = self
        grid.gallery = self
        grid.delegate = self
        grid.dataSource = self
        canvas.collection.handler = { [weak self] in self?.foldersMenu() }
        canvas.reload.handler = { [weak self] in self?.refresh() }
        canvas.stop.handler = { [weak self] in self?.stopScanning() }
        canvas.show.handler = { [weak self] in
            guard let self, let index = grid.selectionIndexPaths.first else { return }
            reveal(index)
        }
        canvas.photos.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification, object: canvas.photos.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged),
            name: ExplorerTheme.didChange, object: nil)
        themeChanged()
    }
    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        job?.cancel()
        job = nil
        if Self.current === self { Self.current = nil }
    }

    @objc private func themeChanged() {
        window?.backgroundColor = Palette.surface
        canvas.updateTheme()
        timeline.reloadData()
    }

    func reveal(_ index: IndexPath) {
        if let url = library.photo(at: index)?.url { reveal(url) }
    }

    func reveal(_ url: URL) {
        let folder = url.deletingLastPathComponent()
        var target = hostExplorer
        if target == nil || target?.window?.isVisible != true {
            target = (NSApp.delegate as? ExplorerApp)?.newWindow(folder)
            hostExplorer = target
        }
        guard let target else { return }
        target.navigate(folder, selecting: [url])
        target.window?.deminiaturize(nil)
        target.window?.makeKeyAndOrderFront(nil)
    }

    func foldersMenu() {
        let menu = NSMenu([ActionItem("Add folders…", icon: "folder.badge.plus") { [weak self] in self?.choose() }])
        let folders = GalleryLibrary.folders(defaults)
        if !folders.isEmpty {
            menu.addItem(.separator())
            for url in folders {
                let title = (url.path as NSString).abbreviatingWithTildeInPath
                let item = ActionItem("Remove " + title, icon: "minus.circle") { [weak self] in
                    guard let self else { return }
                    updateFolders(GalleryLibrary.folders(defaults).filter { $0 != url })
                }
                item.toolTip = "Remove this folder from Gallery. Files stay on disk."
                menu.addItem(item)
            }
        }
        menu.below(canvas.collection)
    }

    private func choose() {
        guard let window else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = true
        picker.prompt = "Add to Gallery"
        picker.message = "Include photos from these folders and their subfolders. The originals stay in place."
        picker.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self else { return }
            updateFolders(GalleryLibrary.folders(defaults) + picker.urls)
        }
    }

    func updateFolders(_ folders: [URL]) {
        GalleryLibrary.setFolders(folders, defaults: defaults)
        refresh()
    }

    func refresh() {
        job?.cancel()
        job = nil
        let paths = GalleryLibrary.folders(defaults)
        display(GalleryLibrary())
        guard !paths.isEmpty else { return }
        let scan = BlockOperation()
        job = scan
        canvas.empty.stringValue = "Finding photos…"
        canvas.status.stringValue = "Reading \(paths.count) source " + (paths.count == 1 ? "folder" : "folders")
        canvas.busy(true)
        scan.addExecutionBlock { [weak self, weak scan] in
            guard let scan else { return }
            let result = GalleryLibrary.scan(paths, progress: { count in
                DispatchQueue.main.async { [weak self] in
                    guard let self, job === scan else { return }
                    canvas.status.stringValue = "Finding photos…  \(count.formatted()) found"
                }
            }, cancelled: { scan.isCancelled })
            DispatchQueue.main.async { [weak self] in
                guard let self, job === scan, !scan.isCancelled else { return }
                job = nil
                display(result)
            }
        }
        Self.scans.addOperation(scan)
    }

    private func stopScanning() {
        job?.cancel()
        job = nil
        canvas.busy(false)
        canvas.empty.stringValue = "Scan stopped. Choose Refresh to try again."
        canvas.status.stringValue = "Stopped"
    }

    func display(_ library: GalleryLibrary) {
        choosing = true
        defer { choosing = false }
        thumbnails.removeAllObjects()
        canvas.busy(false)
        canvas.show.isEnabled = false
        self.library = library
        grid.selectionIndexPaths = []
        grid.reloadData()
        timeline.reloadData()
        canvas.empty.isHidden = library.count > 0
        canvas.empty.stringValue = library.unavailable > 0
            ? "Some folders are unavailable. Check folder access or choose another source."
            : "No photos here yet. Choose Folders to add a source."
        var labels = [library.count == 1 ? "1 photo" : library.count.formatted() + " photos"]
        if library.truncated { labels.append("Limit reached. Choose fewer folders to see more.") }
        if library.unavailable > 0 { labels.append("\(library.unavailable.formatted()) unavailable") }
        if library.count > 0 {
            labels.append("Double-click a photo to show it in File Explorer")
        }
        canvas.status.stringValue = labels.joined(separator: "    ·    ")
        canvas.needsLayout = true
        canvas.layoutSubtreeIfNeeded()
        grid.scroll(.zero)
        if !library.months.isEmpty {
            timeline.selectRowIndexes([0], byExtendingSelection: false)
            timeline.scrollRowToVisible(0)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { library.months.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PlaceRow() }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard library.months.indices.contains(row) else { return nil }
        let id = NSUserInterfaceItemIdentifier("GalleryDate")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? GalleryDateCell ?? GalleryDateCell()
        cell.identifier = id
        cell.month.stringValue = library.months[row].title
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = timeline.selectedRow
        guard !choosing, library.months.indices.contains(row) else { return }
        choosing = true
        defer { choosing = false }
        let start = IndexPath(item: 0, section: row)
        grid.scrollToItems(at: [start], scrollPosition: .top)
        if let header = grid.collectionViewLayout?.layoutAttributesForSupplementaryView(
            ofKind: NSCollectionView.elementKindSectionHeader, at: start) {
            grid.scroll(NSPoint(x: 0, y: max(0, header.frame.minY)))
        }
    }

    @objc private func scrolled() {
        guard !choosing, let index = grid.indexPathsForVisibleItems().min(),
              library.months.indices.contains(index.section), index.section != timeline.selectedRow else { return }
        choosing = true
        timeline.selectRowIndexes([index.section], byExtendingSelection: false)
        timeline.scrollRowToVisible(index.section)
        choosing = false
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        canvas.show.isEnabled = !collectionView.selectionIndexPaths.isEmpty
    }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        canvas.show.isEnabled = !collectionView.selectionIndexPaths.isEmpty
    }
}

private final class GalleryDateCell: NSTableCellView {
    let month = label("", 13, .labelColor, .medium)
    override init(frame: NSRect) {
        super.init(frame: frame)
        textField = month
        addSubview(month)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        month.frame = NSRect(x: 11, y: floor((bounds.height - 18) * 0.5), width: max(1, bounds.width - 16), height: 18)
    }
}

private final class GalleryCanvas: Panel {
    let grid = GalleryGrid()
    let timeline = NSTableView()
    let photos = NSScrollView()
    let status = label("", 12, Palette.muted)
    let empty = label("", 14, Palette.muted)
    let collection = ToolButton("Folders", icon: "folder", menu: true)
    let show = ToolButton("Show in File Explorer", icon: "arrow.up.forward.square")
    let reload = ToolButton("Refresh", icon: "arrow.clockwise")
    let stop = ToolButton("Stop", icon: "stop.circle")
    private let dates = NSScrollView()
    private let pane = NSVisualEffectView()
    private let top = Panel()
    private let title = label("Gallery", 20, .labelColor, .semibold)
    private let byDate = label("Timeline", 13, Palette.muted, .semibold)
    private let glass = GlassBackdrop()
    private let flow = NSCollectionViewFlowLayout()
    private let bottomLine = Panel(Palette.line)
    private let topLine = Panel(Palette.line)

    override init(frame: NSRect) {
        super.init(frame: frame)
        // AppKit replaces the collection's reuse registry on its first switch
        // from the legacy layout to a flow layout.
        grid.collectionViewLayout = flow
        grid.register(GalleryTile.self, forItemWithIdentifier: GalleryTile.id)
        grid.register(GalleryHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                      withIdentifier: GalleryHeader.id)
        grid.isSelectable = true
        grid.allowsMultipleSelection = false
        grid.allowsEmptySelection = true
        grid.backgroundColors = [Palette.surface]
        grid.setAccessibilityLabel("Gallery photos")
        flow.headerReferenceSize = NSSize(width: 1, height: 46)
        flow.minimumLineSpacing = 8
        flow.minimumInteritemSpacing = 10
        flow.sectionInset = NSEdgeInsets(top: 0, left: 14, bottom: 8, right: 14)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Date"))
        column.resizingMask = .autoresizingMask
        column.minWidth = 128
        timeline.addTableColumn(column)
        timeline.headerView = nil
        timeline.rowHeight = 32
        timeline.style = .plain
        timeline.intercellSpacing = NSSize(width: 0, height: 1)
        timeline.focusRingType = .none
        timeline.backgroundColor = .clear
        timeline.setAccessibilityLabel("Months")
        pane.material = .sidebar
        pane.blendingMode = .behindWindow
        for scroll in [dates, photos] {
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
        }
        dates.documentView = timeline
        photos.documentView = grid
        pane.addSubview(dates)
        pane.addSubview(byDate)
        empty.alignment = .center
        empty.maximumNumberOfLines = 3
        empty.lineBreakMode = .byWordWrapping
        empty.cell?.wraps = true
        show.isEnabled = false
        [title, collection, show, reload, stop].forEach { top.addSubview($0) }
        [top, photos, pane, empty, status, bottomLine, topLine].forEach(addSubview)
        busy(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    func busy(_ busy: Bool) {
        reload.isHidden = busy
        stop.isHidden = !busy
    }

    func updateTheme() {
        fill = Palette.surface
        top.fill = ExplorerTheme.isGlass ? Palette.surface : Palette.chrome
        pane.state = ExplorerTheme.isGlass ? .active : .inactive
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = max(1, bounds.height - 92)
        let side: CGFloat = 183
        top.frame = NSRect(x: 0, y: 0, width: width, height: 58)
        title.frame = NSRect(x: 19, y: 16, width: 144, height: 26)
        collection.frame = NSRect(x: side + 14, y: 12, width: 116, height: 34)
        reload.frame = NSRect(x: side + 141, y: 12, width: 102, height: 34)
        stop.frame = reload.frame
        show.frame = NSRect(x: width - 203, y: 12, width: 185, height: 34)
        let groups = [collection, reload, show].map { $0.frame }
        glass.position(in: top, regions: groups, radius: 17)
        topLine.frame = NSRect(x: 0, y: 57, width: width, height: 1)
        pane.frame = NSRect(x: 0, y: 58, width: side, height: height)
        byDate.frame = NSRect(x: 19, y: height - 35, width: side - 32, height: 21)
        dates.frame = NSRect(x: 7, y: 0, width: side - 14, height: max(1, height - 42))
        timeline.frame.size.width = dates.contentSize.width
        photos.frame = NSRect(x: side, y: 58, width: max(1, width - side), height: height)
        let usable = max(1, floor(photos.contentSize.width) - 28)
        let columns = max(1, floor((usable + 10) / 160))
        let cellWidth = floor((usable + 10) / columns) - 10
        let size = NSSize(width: max(1, cellWidth), height: max(1, floor(cellWidth * 0.68) + 32))
        if flow.itemSize != size { flow.itemSize = size }
        empty.frame = NSRect(x: side + 28, y: 58 + height / 2 - 25, width: max(1, width - side - 56), height: 68)
        bottomLine.frame = NSRect(x: 0, y: bounds.maxY - 34, width: width, height: 1)
        status.frame = NSRect(x: 18, y: bounds.maxY - 25, width: max(1, width - 36), height: 18)
        status.toolTip = status.stringValue
    }
}
