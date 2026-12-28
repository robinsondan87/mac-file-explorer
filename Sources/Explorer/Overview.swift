import AppKit
import UniformTypeIdentifiers

private final class LocationCard: ToolButton {
    var detail = ""
    var capacity: Double?
    var pinned = false
    var recent = false
    var newTab: (() -> Void)?
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { newTab?() }
    }
    override func draw(_ dirtyRect: NSRect) {
        if hovering || isHighlighted || active {
            (isHighlighted || active ? Palette.selection : Palette.hover).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
        let width: CGFloat = recent ? 24 : 50
        image?.draw(in: NSRect(x: 10, y: (bounds.height-width)/2, width: width, height: width))
        let x = width+22, w = bounds.width - x - 12
        func draw(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, detail: Bool = false) {
            let p = NSMutableParagraphStyle()
            p.lineBreakMode = .byTruncatingTail
            (text as NSString).draw(in: NSRect(x: x, y: y, width: max(1,width), height: 19),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: detail ? 12 : 13, weight: detail ? .regular : .medium),
                                                     .foregroundColor: detail ? Palette.muted : NSColor.labelColor, .paragraphStyle: p])
        }
        if recent {
            draw(title, x: x, y: 12, width: w*0.42)
            draw(detail, x: x+w*0.44, y: 13, width: w*0.56, detail: true)
        } else if let capacity {
            draw(title, x: x, y: 9, width: w)
            let rect = NSRect(x: x, y: bounds.midY-5, width: w, height: 10)
            Palette.line.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()
            (capacity > 0.95 ? NSColor.systemRed : Palette.accent).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: rect.minY, width: w*capacity, height: 10), xRadius: 2, yRadius: 2).fill()
            draw(detail, x: x, y: 49, width: w, detail: true)
        } else {
            draw(title, x: x, y: 16, width: w)
            if pinned {
                Icons.symbol("pin.fill", color: Palette.muted, size: 10)
                    .draw(in: NSRect(x: x, y: 38, width: 9, height: 12))
            }
            draw(detail, x: x + (pinned ? 14 : 0), y: 37, width: w-14, detail: true)
        }
    }
}

final class Overview: Panel {
    private let scroll = NSScrollView()
    private let document = Panel()
    private var sections: [(title: String, cards: [LocationCard])] = []
    private var collapsed: Set<String> = []
    private var width: CGFloat = 0
    var onOpen: ((URL) -> Void)?
    var onNewTab: ((URL) -> Void)?
    var onPin: ((URL) -> Void)?
    var onClear: (() -> Void)?
    var onForget: ((URL) -> Void)?
    var isPinned: ((URL) -> Bool)?
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = Palette.surface
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }
    func display(_ url: URL, pins: [URL], recent: [URL]) {
        sections.removeAll()
        let isHome = url == Locations.home
        let folders = isHome ? pins : [Locations.user, URL(fileURLWithPath: "/Applications"), Locations.root.appendingPathComponent("Users", isDirectory: true)]
        let paths = folders.map { folder in
            let button = card(folder)
            button.detail = folder.deletingLastPathComponent().path == Locations.user.path
                ? "This Mac" : Locations.title(folder.deletingLastPathComponent())
            button.pinned = isHome
            return button
        }
        sections.append((isHome ? "Quick access" : "Folders", paths))
        if isHome {
            sections.append(("Favourites", HomeStore.favourites().map { card($0, recent: true, favourite: true) }))
            let frequent = HomeStore.frequent(excluding: pins)
            if !frequent.isEmpty {
                sections.append(("Frequent folders", frequent.map { folder in
                    let button = card(folder)
                    button.detail = Locations.title(folder.deletingLastPathComponent())
                    return button
                }))
            }
        }
        let volumes = Locations.volumes.map { disk -> LocationCard in
            let button = card(disk)
            button.title = Locations.title(disk) + "  (" + disk.path + ")"
            if disk.onExternalVolume {
                button.detail = disk.path
                DispatchQueue.global(qos: .utility).async { [weak button] in
                    guard let fs = try? FileManager.default.attributesOfFileSystem(forPath: disk.path),
                          let total = fs[.systemSize] as? Int64, let free = fs[.systemFreeSize] as? Int64, total > 0 else { return }
                    DispatchQueue.main.async { [weak button] in
                        guard let button else { return }
                        button.capacity = max(0, min(1, 1 - Double(free)/Double(total)))
                        button.detail = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
                            + " free of " + ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                        button.needsDisplay = true
                    }
                }
                return button
            }
            button.image = NSWorkspace.shared.icon(forFile: disk.path)
            if let fs = try? FileManager.default.attributesOfFileSystem(forPath: disk.path),
               let total = fs[.systemSize] as? Int64, let free = fs[.systemFreeSize] as? Int64, total > 0 {
                button.capacity = max(0, min(1, 1 - Double(free)/Double(total)))
                button.detail = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
                    + " free of " + ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            } else { button.detail = disk.path }
            return button
        }
        sections.append(("Devices and drives", volumes))
        if isHome {
            sections.append(("Recent", recent.map { card($0, recent: true) }))
        }
        arrange()
    }
    private func card(_ url: URL, recent: Bool = false, favourite: Bool = false) -> LocationCard {
        let button = LocationCard(Locations.title(url), tip: url.path) { [weak self] in self?.onOpen?(url) }
        button.recent = recent
        if recent, !url.hasDirectoryPath, CloudStatus.Provider.at(url) != nil {
            button.image = NSWorkspace.shared.icon(for: UTType(filenameExtension: url.pathExtension) ?? .data)
        } else {
            button.image = Icons.image(url, size: recent ? 24 : 50)
        }
        if recent { button.detail = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath }
        let options = NSMenu([ActionItem("Open", icon: "arrow.up.forward.square") { [weak self] in self?.onOpen?(url) }])
        if !recent || url.hasDirectoryPath {
            button.newTab = { [weak self] in self?.onNewTab?(url) }
            options.addItem(ActionItem("Open in new tab", icon: "plus.square", action: button.newTab!))
            let pinned = isPinned?(url) == true
            options.addItem(ActionItem(pinned ? "Unpin from Quick access" : "Pin to Quick access", icon: pinned ? "pin.slash" : "pin") {
                [weak self] in self?.onPin?(url)
            })
        } else if url.isFileURL {
            options.addItem(HomeStore.favouriteItem(url))
            options.addItem(ActionItem("Open file location", icon: "folder") { [weak self] in
                self?.onNewTab?(url.deletingLastPathComponent())
            })
        }
        if recent && !favourite {
            options.addItem(ActionItem("Remove from Recent", icon: "xmark") { [weak self] in self?.onForget?(url) })
        }
        button.menu = options
        return button
    }
    override func layout() {
        super.layout()
        scroll.frame = bounds
        if width != scroll.contentSize.width { arrange() }
    }
    private func arrange() {
        width = scroll.contentSize.width
        guard width > 140 else { return }
        document.subviews.forEach { $0.removeFromSuperview() }
        var y: CGFloat = 14
        func place(_ v: NSView, _ x: CGFloat, _ w: CGFloat, _ h: CGFloat, dy: CGFloat = 0) {
            v.frame = NSRect(x: x, y: y + dy, width: w, height: h)
            document.addSubview(v)
        }
        for (title, cards) in sections {
            let open = !collapsed.contains(title)
            let section = ToolButton("", tip: (open ? "Collapse " : "Expand ") + title) { [weak self] in
                if open { self?.collapsed.insert(title) } else { self?.collapsed.remove(title) }
                self?.arrange()
            }
            section.image = Icons.symbol(open ? "chevron.down" : "chevron.right", color: Palette.muted, size: 11)
            place(section, 11, 25, 25)
            let heading = label(title, 14, .labelColor, .semibold)
            let recent = title == "Recent" || title == "Favourites"
            let frequent = title == "Frequent folders"
            let clear = (title == "Recent" || frequent) && !cards.isEmpty
            let w = min(ceil(heading.intrinsicContentSize.width) + 9, width - (clear ? 117 : 54))
            heading.lineBreakMode = .byTruncatingTail
            heading.toolTip = title
            place(heading, 41, w, 20, dy: 3)
            place(Panel(Palette.line), w + 55, max(1, width - w - (clear ? 138 : 80)), 1, dy: 12)
            if clear {
                let button = ToolButton("Clear", tip: frequent ? "Clear frequent folders" : "Clear recent items") { [weak self] in
                    if frequent { HomeStore.clearFrequency() } else { self?.onClear?() }
                }
                button.tint = Palette.accent
                place(button, width-72, 52, 26)
            }
            y += 36
            guard open else { continue }
            if cards.isEmpty {
                let hint = title == "Favourites" ? "Right-click a file and choose Add to Favourites."
                    : recent ? "Files and folders you open in File Explorer will appear here."
                    : "Right-click a folder and choose Pin to Quick access."
                let text = label(hint, 13, Palette.muted)
                text.maximumNumberOfLines = 4
                text.lineBreakMode = .byWordWrapping
                text.cell?.wraps = true
                let height = max(23, ceil(text.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width-56, height: 90)).height ?? 23))
                place(text, 41, width-56, height, dy: 6)
                y += height + 16
            } else {
                let drive = title == "Devices and drives"
                let columns = recent ? 1 : max(1, Int((width-54)/(drive ? 295 : 230)))
                let itemWidth = floor((width-54)/CGFloat(columns))
                let h: CGFloat = recent ? 42 : drive ? 78 : 68
                let step = h + 4
                for (i, card) in cards.enumerated() {
                    place(card, 30+CGFloat(i % columns)*itemWidth, itemWidth-5, h, dy: CGFloat(i/columns)*step)
                }
                y += CGFloat((cards.count+columns-1)/columns)*step
            }
            y += 18
        }
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(y, bounds.height))
    }
}
