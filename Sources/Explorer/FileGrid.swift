import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

fileprivate enum IconPreset: Int {
    case small = 32, medium = 48, large = 74, extraLarge = 128

    var tileSize: NSSize {
        switch self {
        case .small: return NSSize(width: 184, height: 40)
        case .medium: return NSSize(width: 104, height: 94)
        case .large: return NSSize(width: 126, height: 124)
        case .extraLarge: return NSSize(width: 174, height: 180)
        }
    }

    var iconFrame: NSRect {
        if self == .small { return NSRect(x: 5, y: 4, width: 32, height: 32) }
        let height = CGFloat(rawValue)
        let width = height + 12
        return NSRect(x: (tileSize.width - width) / 2, y: 43, width: width, height: height)
    }
}

final class FileGrid: NSCollectionView {
    weak var browser: FileBrowser?
    private var prefix = ""
    private var typedAt: TimeInterval = 0
    private var presentation = FileViewMode.icons
    private var viewport = NSSize.zero
    fileprivate var preset: IconPreset = .large {
        didSet {
            guard oldValue != preset, presentation == .icons else { return }
            let selection = selectionIndexPaths
            let anchor = selection.min() ?? indexPathsForVisibleItems().min()
            updateMetrics()
            reloadData()
            selectionIndexPaths = selection
            if let anchor, anchor.section < numberOfSections, anchor.item < numberOfItems(inSection: anchor.section) {
                reveal(anchor)
            }
        }
    }

    func reveal(_ path: IndexPath) {
        scrollToItems(at: [path], scrollPosition: presentation == .list ? .nearestVerticalEdge : .nearestHorizontalEdge)
    }

    func setPresentation(_ mode: FileViewMode) {
        setAccessibilityLabel("Files in " + mode.rawValue + " view")
        scroll(.zero)
        let size = enclosingScrollView?.contentSize ?? bounds.size
        setFrameSize(size)
        presentation = mode
        if mode == .list {
            // AppKit uses the flow direction to size the scrollable document.
            let layout = FileListLayout()
            layout.scrollDirection = .horizontal
            collectionViewLayout = layout
        } else {
            let layout = NSCollectionViewFlowLayout()
            let inset: CGFloat = mode == .content ? 4 : 12
            layout.sectionInset = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
            layout.minimumLineSpacing = mode == .content ? 0 : 4
            layout.minimumInteritemSpacing = 4
            layout.itemSize = itemSize(in: size)
            collectionViewLayout = layout
        }
        viewport = size
    }

    private func itemSize(in size: NSSize) -> NSSize {
        switch presentation {
        case .content:
            return NSSize(width: max(1, floor(size.width) - 8), height: 70)
        case .tiles:
            let width = max(1, floor(size.width) - 24)
            let columns = max(1, floor((width + 4) / 254))
            return NSSize(width: floor((width + 4) / columns) - 4, height: 68)
        default:
            return NSSize(width: min(max(1, floor(size.width) - 24), preset.tileSize.width),
                          height: preset.tileSize.height)
        }
    }

    func prepareForResize(to newSize: NSSize) {
        // AppKit can ask the flow layout for its new rows during the resize,
        // before the parent browser's next layout pass.
        if newSize.width < frame.width, presentation != .list,
           let layout = collectionViewLayout as? NSCollectionViewFlowLayout {
            let size = itemSize(in: newSize)
            if layout.itemSize.width > size.width { layout.itemSize = size }
        }
    }

    func updateMetrics() {
        guard let size = enclosingScrollView?.contentSize else { return }
        if presentation != .list, let flow = collectionViewLayout as? NSCollectionViewFlowLayout {
            let needed = itemSize(in: size)
            if flow.itemSize != needed { flow.itemSize = needed }
        } else if size != viewport {
            collectionViewLayout?.invalidateLayout()
        }
        viewport = size
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        collectionViewLayout = NSCollectionViewFlowLayout()
        backgroundColors = [Palette.surface]
        isSelectable = true
        allowsMultipleSelection = true
        allowsEmptySelection = true
        focusRingType = .none
        register(FileTile.self, forItemWithIdentifier: FileTile.id)
        register(FileGroupHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                 withIdentifier: FileGroupHeader.id)
        registerForDraggedTypes([.fileURL])
        setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        setDraggingSourceOperationMask([.copy, .move], forLocal: false)
        setAccessibilityLabel("Files in icons view")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func scrollWheel(with event: NSEvent) {
        if browser?.zoomWheel(event) == true { return }
        // A traditional mouse has no horizontal wheel for List's columns.
        guard presentation == .list, !event.hasPreciseScrollingDeltas, event.scrollingDeltaX == 0,
              let scroll = enclosingScrollView else { super.scrollWheel(with: event); return }
        let clip = scroll.contentView
        var target = clip.bounds
        target.origin.x -= event.scrollingDeltaY * 48
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        scroll.reflectScrolledClipView(clip)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        browser?.spring.cancel()
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        browser?.spring.cancel()
        super.draggingEnded(sender)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let path = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        return browser?.menu(forIndex: path.flatMap { browser?.sections.item(at: $0) })
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) {
            if let index = browser?.sections.item(at: path) { browser?.open(index) }
        } else {
            super.mouseDown(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let browser, !browser.items.isEmpty,
              event.modifierFlags.intersection([.command, .control, .function]).isEmpty,
              let input = event.characters, let first = input.first, !first.isWhitespace,
              !input.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            super.keyDown(with: event)
            return
        }
        let continuing = event.timestamp - typedAt < 0.8 && prefix != input
        typedAt = event.timestamp
        prefix = continuing ? prefix + input : input
        let selected = selectionIndexPaths.min().flatMap { browser.sections.item(at: $0) }
        let start = (selected ?? -1) + (continuing ? 0 : 1)
        for offset in browser.items.indices {
            let index = (max(start, 0) + offset) % browser.items.count
            guard browser.sections.isVisible(index) else { continue }
            let name = browser.items[index].label(showExtensions: browser.showExtensions)
            if name.range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil {
                browser.select([index])
                reveal(browser.sections.path(forItem: index))
                return
            }
        }
    }
}

extension FileBrowser: NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
    var iconSize: Int {
        get { tiles.preset.rawValue }
        set {
            guard iconSize != newValue else { return }
            tiles.preset = IconPreset(rawValue: newValue) ?? .large
            if !loadingPreferences { remember() }
        }
    }

    func numberOfSections(in collectionView: NSCollectionView) -> Int {
        grid ? max(1, sections.groups.count) : 1
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        referenceSizeForHeaderInSection section: Int) -> NSSize {
        grid && sections.hasHeaders ? NSSize(width: collectionView.bounds.width, height: 30) : .zero
    }

    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                        at indexPath: IndexPath) -> NSView {
        let header = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: FileGroupHeader.id,
                                                          for: indexPath) as! FileGroupHeader
        if sections.groups.indices.contains(indexPath.section) { header.configure(sections.groups[indexPath.section], browser: self) }
        return header
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        grid && sections.groups.indices.contains(section) ? sections.groups[section].visibleCount : 0
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let tile = collectionView.makeItem(withIdentifier: FileTile.id, for: indexPath) as! FileTile
        guard let index = sections.item(at: indexPath) else { return tile }
        let item = items[index]
        tile.configure(item, cut: isCut(item), mode: viewMode, preset: tiles.preset, browser: self)
        return tile
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        selectionChanged(inGrid: true)
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        selectionChanged(inGrid: true)
    }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        guard let index = sections.item(at: indexPath), items[index].url.isFileURL else { return nil }
        return items[index].url as NSURL
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo,
                        proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let point = collectionView.convert(draggingInfo.draggingLocation, from: nil)
        let folder = collectionView.indexPathForItem(at: point).flatMap { sections.item(at: $0) }
            .flatMap { items[$0].isFolder ? $0 : nil }
        let end = IndexPath(item: sections.groups.last?.visibleCount ?? 0, section: max(0, sections.groups.count - 1))
        proposedIndexPath.pointee = (folder.map { sections.path(forItem: $0) } ?? end) as NSIndexPath
        dropOperation.pointee = folder == nil ? .before : .on
        return self.dropOperation(draggingInfo, folderIndex: folder)
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo,
                        indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        acceptDrop(draggingInfo, folderIndex: dropOperation == .on ? sections.item(at: indexPath) : nil)
    }
}

private final class FileTile: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("FileTile")
    private var thumbnail: QLThumbnailGenerator.Request?
    private var externalThumbnail: BlockOperation?
    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 3
        return queue
    }()
    override var isSelected: Bool { didSet { updateSelection() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { updateSelection() } }

    override func loadView() {
        let tile = TileBackground(frame: .zero)
        view = tile
        imageView = tile.icon
        textField = tile.name
    }

    private func updateSelection() {
        guard isViewLoaded else { return }
        (view as? TileBackground)?.selected = isSelected || highlightState == .forSelection || highlightState == .asDropTarget
        (view as? TileBackground)?.check?.state = isSelected ? .on : .off
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        externalThumbnail?.cancel()
        externalThumbnail = nil
        if let thumbnail { QLThumbnailGenerator.shared.cancel(thumbnail) }
        thumbnail = nil
    }

    func configure(_ item: FileItem, cut: Bool, mode: FileViewMode, preset: IconPreset, browser: FileBrowser) {
        externalThumbnail?.cancel()
        externalThumbnail = nil
        if let thumbnail { QLThumbnailGenerator.shared.cancel(thumbnail) }
        thumbnail = nil
        view.toolTip = item.displayTip
        let multiline = mode == .icons && preset != .small
        textField?.maximumNumberOfLines = multiline ? 2 : 1
        textField?.alignment = multiline ? .center : .left
        textField?.lineBreakMode = multiline ? .byWordWrapping : .byTruncatingMiddle
        textField?.font = .systemFont(ofSize: mode == .content ? 14 : 13, weight: mode == .content ? .medium : .regular)
        textField?.stringValue = item.label(showExtensions: browser.showExtensions)
        guard let background = view as? TileBackground else { return }
        let iconSize = background.configure(item, mode: mode, preset: preset, browser: browser)
        imageView?.image = item.displayIcon(size: iconSize.height)
        imageView?.alphaValue = cut || item.isHidden ? 0.48 : 1
        updateSelection()
        guard mode != .list, item.url.isFileURL, !item.isFolder, let type = UTType(filenameExtension: item.url.pathExtension),
              type.conforms(to: .image) || type.conforms(to: .pdf) || type.conforms(to: .movie) else { return }
        if item.needsBackgroundPreview {
            guard item.cloud?.canRead != false else { return }
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            let operation = BlockOperation()
            operation.addExecutionBlock { [weak self, weak operation] in
                guard let operation, !operation.isCancelled, item.canReadForPreview, !operation.isCancelled else { return }
                let request = QLThumbnailGenerator.Request(fileAt: item.url, size: iconSize, scale: scale,
                                                          representationTypes: .thumbnail)
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] result, _ in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.externalThumbnail === operation else { return }
                        self.externalThumbnail = nil
                        if let result { self.imageView?.image = result.nsImage }
                    }
                }
            }
            externalThumbnail = operation
            Self.workers.addOperation(operation)
            return
        }
        guard item.canReadForPreview else { return }
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: iconSize,
                                                  scale: NSScreen.main?.backingScaleFactor ?? 2,
                                                  representationTypes: .thumbnail)
        thumbnail = request
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] result, _ in
            DispatchQueue.main.async {
                guard let self, self.thumbnail === request, let result else { return }
                self.imageView?.image = result.nsImage
                self.thumbnail = nil
            }
        }
    }
}

private final class TileBackground: NSView {
    private(set) var check: SelectionCheck?
    private var badge: NSImageView?
    let icon = NSImageView()
    let name = NSTextField(wrappingLabelWithString: "")
    private var mode = FileViewMode.icons
    private var preset = IconPreset.large
    private lazy var kind = label("", 12, .secondaryLabelColor)
    private lazy var size = label("", 12, .secondaryLabelColor)
    private lazy var date = label("", 12, .secondaryLabelColor)
    private lazy var location = label("", 12, .secondaryLabelColor)
    private static let modified: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
    var selected = false { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.imageScaling = .scaleProportionallyUpOrDown
        name.cell?.truncatesLastVisibleLine = true
        name.isSelectable = false
        addSubview(icon)
        addSubview(name)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                      owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(_ item: FileItem, mode: FileViewMode, preset: IconPreset, browser: FileBrowser) -> NSSize {
        self.mode = mode
        self.preset = preset
        for view in subviews where view !== icon && view !== name { view.removeFromSuperview() }
        if browser.checkboxes {
            let button = check ?? SelectionCheck()
            check = button
            button.configure(item, browser: browser, selected: selected)
            addSubview(button)
        } else { check = nil }
        switch mode {
        case .icons, .details:
            icon.frame = preset.iconFrame
        case .list:
            icon.frame = NSRect(x: 4, y: 4, width: 16, height: 16)
        case .tiles, .content:
            icon.frame = NSRect(x: 8, y: mode == .tiles ? 10 : 11, width: 48, height: 48)
            kind.stringValue = item.kind
            size.stringValue = item.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
            addSubview(kind)
            addSubview(size)
            if mode == .content {
                date.stringValue = item.modified.map { Self.modified.string(from: $0) } ?? ""
                location.stringValue = Locations.displayPath(item.url.deletingLastPathComponent())
                location.lineBreakMode = .byTruncatingMiddle
                addSubview(date)
                addSubview(location)
            }
        }
        if let cloud = item.cloud {
            let view = badge ?? NSImageView()
            view.image = cloud.badge(size: 14)
            view.toolTip = cloud.label
            view.setAccessibilityLabel(cloud.label)
            view.wantsLayer = true
            view.layer?.cornerRadius = 8
            view.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            addSubview(view)
            badge = view
        } else { badge = nil }
        needsLayout = true
        needsDisplay = true
        return icon.frame.size
    }

    override func layout() {
        super.layout()
        let vertical = mode == .icons && preset != .small
        let offset: CGFloat = check == nil || vertical ? 0 : 22
        let width = max(1, bounds.width - offset)
        check?.frame = NSRect(x: 3, y: vertical ? bounds.maxY - 21 : bounds.midY - 9, width: 18, height: 18)
        switch mode {
        case .icons, .details:
            if preset == .small {
                icon.frame = preset.iconFrame
                name.frame = NSRect(x: 42, y: 11, width: max(0, width - 47), height: 18)
            } else {
                var image = preset.iconFrame
                let clearance: CGFloat = check == nil ? 0 : 44
                image.size.width = min(image.width, max(1, width - clearance))
                image.origin.x = (width - image.width) / 2
                icon.frame = image
                name.frame = NSRect(x: 4, y: 4, width: max(0, width - 8), height: 34)
            }
        case .list:
            icon.frame = NSRect(x: 4, y: 4, width: 16, height: 16)
            name.frame = NSRect(x: 26, y: 3, width: max(0, width - 31), height: 18)
        case .tiles:
            icon.frame = NSRect(x: 8, y: 10, width: 48, height: 48)
            let textWidth = max(0, width - 72)
            name.frame = NSRect(x: 64, y: 42, width: textWidth, height: 18)
            kind.frame = NSRect(x: 64, y: 24, width: textWidth, height: 17)
            size.frame = NSRect(x: 64, y: 7, width: textWidth, height: 17)
            size.alignment = .left
        case .content:
            icon.frame = NSRect(x: 8, y: 11, width: 48, height: 48)
            let wide = width >= 480
            let textWidth = max(0, width - (wide ? 288 : 76))
            name.frame = NSRect(x: 66, y: 43, width: textWidth, height: 19)
            kind.frame = NSRect(x: 66, y: 24, width: textWidth, height: 17)
            location.frame = NSRect(x: 66, y: 7, width: textWidth, height: 17)
            location.isHidden = !wide
            size.alignment = wide ? .right : .left
            date.alignment = .right
            date.isHidden = width < 330
            if wide {
                size.frame = NSRect(x: width - 214, y: 16, width: 200, height: 17)
                date.frame = NSRect(x: width - 214, y: 37, width: 200, height: 17)
            } else {
                size.frame = NSRect(x: 66, y: 7, width: date.isHidden ? textWidth : 82, height: 17)
                date.frame = NSRect(x: 154, y: 7, width: max(0, width - 164), height: 17)
            }
        }
        if offset > 0 {
            for field in subviews where field !== check && field !== badge && !field.isHidden {
                field.frame = field.frame.offsetBy(dx: offset, dy: 0)
            }
        }
        if let badge {
            if mode == .list {
                name.frame.size.width = max(0, name.frame.width - 19)
                badge.frame = NSRect(x: bounds.width - 20, y: bounds.midY - 8, width: 16, height: 16)
            } else {
                badge.frame = NSRect(x: icon.frame.maxX - 14, y: max(1, icon.frame.minY - 1), width: 16, height: 16)
            }
        }
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func draw(_ dirtyRect: NSRect) {
        if mode == .content {
            Palette.line.setFill()
            NSRect(x: 8, y: 0, width: max(0, bounds.width - 16), height: 1).fill()
        }
        guard selected || hovering else { return }
        let glass = ExplorerTheme.isGlass
        let selection = glass ? NSColor.controlAccentColor.withAlphaComponent(0.19) : Palette.selection
        (selected ? selection : Palette.hover).setFill()
        let radius: CGFloat = glass ? 8 : 4
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}
