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

    var labelFrame: NSRect {
        if self == .small { return NSRect(x: 42, y: 11, width: tileSize.width - 47, height: 18) }
        return NSRect(x: 4, y: 4, width: tileSize.width - 8, height: 34)
    }
}

final class FileGrid: NSCollectionView {
    weak var browser: FileBrowser?
    private var prefix = ""
    private var typedAt: TimeInterval = 0
    fileprivate var preset: IconPreset = .large {
        didSet {
            guard oldValue != preset, let layout = collectionViewLayout as? NSCollectionViewFlowLayout else { return }
            let selection = selectionIndexPaths
            let anchor = selection.min() ?? indexPathsForVisibleItems().min()
            layout.itemSize = preset.tileSize
            reloadData()
            selectionIndexPaths = selection
            if let anchor, anchor.section < numberOfSections, anchor.item < numberOfItems(inSection: anchor.section) {
                scrollToItems(at: [anchor], scrollPosition: .nearestHorizontalEdge)
            }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = preset.tileSize
        layout.minimumLineSpacing = 4
        layout.minimumInteritemSpacing = 4
        layout.sectionInset = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        collectionViewLayout = layout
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
            let name = browser.items[index].name
            if name.range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil {
                browser.select([index])
                scrollToItems(at: [browser.sections.path(forItem: index)], scrollPosition: .nearestHorizontalEdge)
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
        if sections.groups.indices.contains(indexPath.section) { header.setCaption(sections.groups[indexPath.section].caption) }
        return header
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        grid && sections.groups.indices.contains(section) ? sections.groups[section].files.count : 0
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let tile = collectionView.makeItem(withIdentifier: FileTile.id, for: indexPath) as! FileTile
        guard let index = sections.item(at: indexPath) else { return tile }
        let item = items[index]
        tile.configure(item, cut: isCut(item), preset: tiles.preset)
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
        let end = IndexPath(item: sections.groups.last?.files.count ?? 0, section: max(0, sections.groups.count - 1))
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
    override var isSelected: Bool { didSet { updateSelection() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { updateSelection() } }

    override func loadView() {
        let tile = TileBackground(frame: .zero)
        let icon = NSImageView()
        icon.imageScaling = .scaleProportionallyUpOrDown
        let label = NSTextField(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: 13)
        label.cell?.truncatesLastVisibleLine = true
        label.isSelectable = false
        tile.addSubview(icon)
        tile.addSubview(label)
        view = tile
        imageView = icon
        textField = label
    }

    private func updateSelection() {
        guard isViewLoaded else { return }
        (view as? TileBackground)?.selected = isSelected || highlightState == .forSelection || highlightState == .asDropTarget
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        if let thumbnail { QLThumbnailGenerator.shared.cancel(thumbnail) }
        thumbnail = nil
    }

    func configure(_ item: FileItem, cut: Bool, preset: IconPreset) {
        view.toolTip = item.url.path
        let small = preset == .small
        textField?.frame = preset.labelFrame
        textField?.maximumNumberOfLines = small ? 1 : 2
        textField?.alignment = small ? .left : .center
        textField?.lineBreakMode = small ? .byTruncatingMiddle : .byWordWrapping
        textField?.stringValue = item.name
        imageView?.frame = preset.iconFrame
        imageView?.image = Icons.image(item.url, size: preset.iconFrame.height)
        imageView?.alphaValue = cut || item.isHidden ? 0.48 : 1
        updateSelection()
        guard item.url.isFileURL, !item.isFolder, let type = UTType(filenameExtension: item.url.pathExtension),
              type.conforms(to: .image) || type.conforms(to: .pdf) || type.conforms(to: .movie) else { return }
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: preset.iconFrame.size,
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
    var selected = false { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                      owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func draw(_ dirtyRect: NSRect) {
        guard selected || hovering else { return }
        (selected ? Palette.selection : Palette.hover).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }
}
