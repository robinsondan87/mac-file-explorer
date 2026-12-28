import AppKit
import ImageIO

/// Only visible collection cells request pixels. Bounds and orientation are
/// handled by ImageIO, including RAW files that have an embedded preview.
enum GalleryThumbnail {
    static func read(_ photo: GalleryPhoto) -> CGImage? {
        guard photo.isLocal, GalleryLibrary.canReadPhoto(photo.url),
              let source = CGImageSourceCreateWithURL(photo.url as CFURL,
                    [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 456
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

final class GalleryGrid: NSCollectionView {
    weak var gallery: GalleryController?
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let index = indexPathForItem(at: convert(event.locationInWindow, from: nil)) {
            gallery?.reveal(index)
        } else { super.mouseDown(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            if let index = selectionIndexPaths.first { gallery?.reveal(index) }
        } else { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let index = indexPathForItem(at: convert(event.locationInWindow, from: nil)),
              let gallery, let photo = gallery.library.photo(at: index) else { return nil }
        selectionIndexPaths = [index]
        return NSMenu([
            ActionItem("Show in File Explorer", icon: "folder") { [weak gallery] in gallery?.reveal(photo.url) },
            HomeStore.favouriteItem(photo.url)
        ])
    }
}

final class GalleryHeader: Panel, NSCollectionViewElement {
    static let id = NSUserInterfaceItemIdentifier("GalleryMonth")
    let month = label("", 18, .labelColor, .semibold)
    let count = label("", 12, Palette.muted)
    override init(frame: NSRect) {
        super.init(frame: frame)
        count.alignment = .right
        addSubview(month)
        addSubview(count)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        month.frame = NSRect(x: 18, y: 15, width: max(1, bounds.width - 180), height: 24)
        count.frame = NSRect(x: bounds.width - 160, y: 19, width: 141, height: 17)
    }
}

final class GalleryTile: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("GalleryTile")
    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 3
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private var job: BlockOperation?

    override func loadView() {
        let tile = GalleryCard()
        view = tile
        textField = tile.name
        imageView = tile.picture
    }
    override var isSelected: Bool { didSet { if isViewLoaded { (view as? GalleryCard)?.select(isSelected) } } }
    override func prepareForReuse() {
        super.prepareForReuse()
        job?.cancel()
        job = nil
    }

    func display(_ photo: GalleryPhoto, cache: NSCache<NSURL, NSImage>) {
        job?.cancel()
        job = nil
        guard let tile = view as? GalleryCard else { return }
        tile.select(isSelected)
        let suffix = photo.isLocal ? "" : " • Online only"
        tile.name.stringValue = photo.url.lastPathComponent
        tile.name.setAccessibilityLabel(photo.url.lastPathComponent + suffix)
        tile.toolTip = photo.url.path + "\n" + photo.date.formatted(date: .long, time: .omitted) + suffix
        tile.show(nil, online: !photo.isLocal)
        guard photo.isLocal else { return }
        if let image = cache.object(forKey: photo.url as NSURL) {
            tile.show(image)
            return
        }
        let operation = BlockOperation()
        job = operation
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let operation, !operation.isCancelled, let thumbnail = GalleryThumbnail.read(photo),
                  !operation.isCancelled else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, job === operation, !operation.isCancelled else { return }
                let image = NSImage(cgImage: thumbnail, size: .zero)
                cache.setObject(image, forKey: photo.url as NSURL, cost: thumbnail.bytesPerRow * thumbnail.height)
                (view as? GalleryCard)?.show(image)
                job = nil
            }
        }
        Self.workers.addOperation(operation)
    }
}

private final class GalleryCard: Panel {
    let name = label("", 12)
    let picture = NSImageView()
    override init(frame: NSRect) {
        super.init(frame: frame)
        radius = 9
        picture.wantsLayer = true
        picture.layer?.cornerRadius = 6
        picture.layer?.masksToBounds = true
        picture.imageScaling = .scaleProportionallyUpOrDown
        name.lineBreakMode = .byTruncatingMiddle
        name.alignment = .center
        addSubview(picture)
        addSubview(name)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        picture.frame = NSRect(x: 4, y: 4, width: max(1, bounds.width - 8), height: max(1, bounds.height - 32))
        name.frame = NSRect(x: 5, y: bounds.height - 23, width: max(1, bounds.width - 10), height: 18)
    }

    func show(_ image: NSImage?, online: Bool = false) {
        picture.imageScaling = image == nil ? .scaleNone : .scaleProportionallyUpOrDown
        picture.image = image ?? Icons.symbol(online ? "icloud.and.arrow.down" : "photo", color: Palette.muted, size: 28)
        picture.layer?.backgroundColor = Palette.chrome.cgColor
    }

    func select(_ selected: Bool) {
        fill = selected ? Palette.selection : nil
        border = selected ? Palette.accent : nil
    }
}

extension GalleryController: NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
    func numberOfSections(in collectionView: NSCollectionView) -> Int { library.months.count }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        library.months[section].photos.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let tile = collectionView.makeItem(withIdentifier: GalleryTile.id, for: indexPath) as! GalleryTile
        if let photo = library.photo(at: indexPath) { tile.display(photo, cache: thumbnails) }
        return tile
    }

    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                        at indexPath: IndexPath) -> NSView {
        let view = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: GalleryHeader.id, for: indexPath) as! GalleryHeader
        let section = library.months[indexPath.section]
        view.month.stringValue = section.title
        let count = section.photos.count
        view.count.stringValue = count == 1 ? "1 photo" : count.formatted() + " photos"
        return view
    }
}
