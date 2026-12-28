import AppKit
import Quartz

final class Inspector: Panel {
    private let title = label("Preview", 15, .labelColor, .semibold)
    private let image = NSImageView()
    private let name = label("", 14, .labelColor, .medium)
    private let properties = label("", 12, Palette.muted)
    private let information = DetailsPane(frame: .zero)
    var details = false {
        didSet {
            guard details != oldValue else { return }
            invalidateMetadata()
            title.stringValue = details ? "Details" : "Preview"
            close.toolTip = details ? "Close details" : "Close preview"
            close.setAccessibilityLabel(close.toolTip)
        }
    }
    func invalidateMetadata() {
        previewing = nil
        information.clear()
    }
    private var quickLook: QLPreviewView?
    private var temporary: PreviewFile?
    private var previewing: FileItem?
    private var generation = UUID()
    private var job: BlockOperation?
    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        return queue
    }()
    let close = ToolButton("", tip: "Close preview")

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = Palette.sidebar
        close.image = Icons.symbol("xmark", color: .labelColor, size: 12)
        properties.maximumNumberOfLines = 6
        properties.lineBreakMode = .byTruncatingTail
        properties.cell?.wraps = true
        information.isHidden = true
        [image, name, title, close, properties, information].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let w = bounds.width
        let h = min(275, max(80, bounds.height - 220))
        title.frame = NSRect(x: 16, y: 15, width: w-62, height: 24)
        close.frame = NSRect(x: w-40, y: 10, width: 29, height: 29)
        information.frame = NSRect(x: 0, y: 48, width: w, height: max(1, bounds.height-48))
        image.frame = NSRect(x: 12, y: 48, width: w-24, height: h)
        quickLook?.frame = image.frame
        name.frame = NSRect(x: 16, y: h+62, width: w-32, height: 22)
        properties.frame = NSRect(x: 16, y: h+92, width: w-32, height: 116)
    }
    func applyTheme() {
        fill = ExplorerTheme.isGlass ? .controlBackgroundColor : Palette.sidebar
        if let previewing, previewing.isFolder { image.image = previewing.displayIcon(size: 96) }
    }

    func show(_ items: [FileItem]) {
        if !isHidden && items.count == 1 && previewing == items.first { return }
        generation = UUID()
        job?.cancel()
        job = nil
        previewing = nil
        quickLook?.previewItem = nil
        quickLook?.close()
        quickLook?.removeFromSuperview()
        quickLook = nil
        temporary = nil
        information.isHidden = !details
        for view in [image, name, properties] { view.isHidden = details }
        if !details || isHidden { information.clear() }
        guard !isHidden else { return }
        if details { information.show(items); return }
        guard items.count == 1, let item = items.first else {
            image.image = Icons.symbol("doc.text.magnifyingglass", color: .tertiaryLabelColor, size: 64)
            name.stringValue = items.isEmpty ? "Select a file to preview" : "\(items.count) items selected"
            properties.stringValue = ""
            return
        }
        previewing = item
        name.stringValue = item.name
        name.toolTip = item.url.path
        var rows = [item.kind]
        if let size = item.size { rows.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
        if let modified = item.modified { rows.append("Modified " + modified.formatted(date: .abbreviated, time: .shortened)) }
        rows.append(item.url.deletingLastPathComponent().path)
        properties.stringValue = rows.joined(separator: "\n\n")
        image.image = item.displayIcon(size: 96)
        if let cloud = item.cloud, !cloud.canRead {
            properties.stringValue = cloud.label + "\n\nDownload this file to preview it."
            return
        }
        guard !item.isFolder, !item.isLink else { return }
        let archive = item.url.archive
        if archive != nil || item.needsBackgroundPreview {
            guard let size = item.size, size <= LocalPreview.limit else {
                let reason = archive == nil ? "Open the file to view it. Cloud and volume previews are limited to 64 MiB." : "Extract this file to preview it."
                properties.stringValue = reason + "\n\n" + properties.stringValue
                return
            }
            let token = generation
            let operation = BlockOperation()
            operation.addExecutionBlock { [weak self, weak operation] in
                guard let operation, !operation.isCancelled else { return }
                let file: PreviewFile?
                if let archive {
                    file = CloudStatus.canPreview(archive.source) ? try? ArchivePreview(archive) : nil
                } else {
                    file = try? LocalPreview(item)
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, generation == token else { return }
                    job = nil
                    guard let file else {
                        properties.stringValue = archive == nil ? "Preview unavailable. Refresh to check the file’s status."
                            : "Preview unavailable. Extract this file to open it."
                        return
                    }
                    temporary = file
                    preview(file.file)
                }
            }
            job = operation
            Self.workers.addOperation(operation)
        } else if item.canReadForPreview { preview(item.url) }
        else { properties.stringValue = "Preview unavailable. Refresh to check the file’s status." }
    }

    private func preview(_ url: URL) {
        guard let view = QLPreviewView(frame: image.frame, style: .normal) else { return }
        image.image = nil
        addSubview(view)
        view.autostarts = false
        view.previewItem = url as NSURL
        quickLook = view
    }
}

final class Divider: Panel {
    var resize: ((CGFloat) -> Void)?
    private var initial: CGFloat = 0
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func draw(_ dirtyRect: NSRect) {
        guard !ExplorerTheme.isGlass else { return }
        Palette.line.setFill()
        NSRect(x: bounds.midX.rounded(.down), y: 0, width: 1, height: bounds.height).fill()
    }
    override func mouseDown(with event: NSEvent) { initial = event.locationInWindow.x }
    override func mouseDragged(with event: NSEvent) {
        let x = event.locationInWindow.x
        resize?(x-initial)
        initial = x
    }
}

final class StatusBar: Panel {
    let status = label("", 12, Palette.muted)
    let list = ToolButton("", icon: "list.bullet", tip: "Details", size: 13)
    let grid = ToolButton("", icon: "square.grid.2x2", tip: "Large icons", size: 13)
    let progress = NSProgressIndicator()
    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = Palette.sidebar
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        [status, list, grid, progress].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        status.frame = NSRect(x: 14, y: 7, width: bounds.width-122, height: 19)
        list.frame = NSRect(x: bounds.width-69, y: 2, width: 29, height: 25)
        grid.frame = NSRect(x: bounds.width-37, y: 2, width: 29, height: 25)
        progress.frame = NSRect(x: bounds.width-96, y: 7, width: 16, height: 16)
    }
}

final class ExplorerLayout: Panel {
    private(set) var theme = ExplorerTheme.current
    private let backdrop = NSVisualEffectView()
    private let sideGlass = GlassBackdrop()
    let strip = TabStrip(Palette.tabStrip)
    let nav = NavigationBar()
    let tools = CommandBar()
    let sidebar = Sidebar(frame: NSRect(x: 0, y: 0, width: 222, height: 400))
    let leftPane = ExplorerPane()
    let rightPane = ExplorerPane()
    var panes: [ExplorerPane] { [leftPane, rightPane] }
    var active: ExplorerPane { rightActive ? rightPane : leftPane }
    var other: ExplorerPane { rightActive ? leftPane : rightPane }
    var rightActive = false { didSet { needsLayout = true } }
    var split = false {
        didSet {
            for pane in panes { pane.split = split }
            needsLayout = true
        }
    }
    private let middle = Divider()
    var fraction: CGFloat = 0.5 { didSet { needsLayout = true } }
    let inspector = Inspector()
    let status = StatusBar()
    private let divider = Divider()
    private let previewDivider = Divider()
    private let lines = (0..<3).map { _ in Panel(Palette.line) }
    var sidebarWidth: CGFloat = 222
    var inspectorWidth: CGFloat = 265
    var inspecting = false { didSet { needsLayout = true } }
    var showSidebar = true { didSet { needsLayout = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = Palette.surface
        inspector.isHidden = true
        backdrop.blendingMode = .behindWindow
        backdrop.material = .underWindowBackground
        backdrop.isHidden = true
        addSubview(backdrop)
        [strip, nav, tools, sidebar, leftPane, rightPane, inspector, divider, previewDivider, middle, status].forEach(addSubview)
        for (pane, direction) in [(leftPane, "right"), (rightPane, "left")] {
            pane.header.copyAcross.image = Icons.symbol("square.on.square", color: Palette.accent, size: 13)
            pane.header.moveAcross.image = Icons.symbol("arrow." + direction, color: Palette.accent, size: 14)
        }
        middle.resize = { [weak self] dx in
            guard let self else { return }
            let width = leftPane.frame.width + rightPane.frame.width
            let minFraction = min(0.5, max(0.22, 235/max(width,1)))
            fraction = min(1-minFraction, max(minFraction, fraction + dx/max(width,1)))
            needsLayout = true
        }
        lines.forEach(addSubview)
        subviews.forEach { $0.clipsToBounds = true }
        [strip, nav, tools].forEach { $0.clipsToBounds = false }
        divider.resize = { [weak self] dx in
            guard let self else { return }
            sidebarWidth = max(164, min(min(440, bounds.width*0.38), sidebarWidth+dx))
            needsLayout = true
        }
        previewDivider.resize = { [weak self] dx in
            guard let self else { return }
            inspectorWidth = max(205, min(bounds.width*0.45, inspectorWidth-dx))
            needsLayout = true
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    func applyTheme() {
        theme = ExplorerTheme.current
        let glass = theme == .liquidGlass
        let solid = ExplorerTheme.usesSolidMaterials
        backdrop.isHidden = !glass || solid
        window?.isOpaque = backdrop.isHidden
        window?.backgroundColor = backdrop.isHidden ? .windowBackgroundColor : .clear
        fill = glass ? (solid ? .windowBackgroundColor : nil) : Palette.surface
        strip.fill = glass ? nil : Palette.tabStrip
        nav.fill = glass ? nil : Palette.chrome
        tools.fill = glass ? nil : Palette.surface
        status.fill = glass ? nil : Palette.sidebar
        inspector.applyTheme()
        for pane in panes {
            pane.wantsLayer = true
            pane.layer?.cornerRadius = glass ? 16 : 0
            pane.layer?.cornerCurve = .continuous
            pane.layer?.masksToBounds = true
            pane.browser.applyTheme()
        }
        inspector.wantsLayer = true
        inspector.layer?.cornerRadius = glass ? 16 : 0
        inspector.layer?.masksToBounds = true
        lines.forEach { $0.isHidden = glass }
        [divider, middle, previewDivider].forEach { $0.needsDisplay = true }
        sidebar.applyTheme()
        strip.rebuild()
        nav.applyTheme()
        [strip, nav, tools, self].forEach { $0.needsLayout = true }
        layoutSubtreeIfNeeded()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let glass = theme == .liquidGlass
        backdrop.frame = bounds
        strip.frame = NSRect(x: 0, y: 0, width: w, height: 41)
        nav.frame = NSRect(x: 0, y: 41, width: w, height: 50)
        tools.frame = NSRect(x: 0, y: 92, width: w, height: 44)
        for (i, y) in [91, 136, h-31].enumerated() {
            lines[i].frame = NSRect(x: 0, y: y, width: w, height: 1)
        }
        let left = showSidebar ? min(sidebarWidth, floor(w*(split ? 0.23 : 0.34))) : 0
        let right = inspecting ? min(inspectorWidth, floor(w*(split ? 0.27 : 0.35))) : 0
        let inset: CGFloat = glass ? 10 : 0
        let gap: CGFloat = glass ? 8 : 0
        let top: CGFloat = glass ? 144 : 137
        let body = NSRect(x: left + inset, y: top, width: max(1,w-left-right-inset*2), height: max(1,h-top-31))
        sidebar.isHidden = !showSidebar
        divider.isHidden = !showSidebar
        sidebar.frame = NSRect(x: inset, y: top, width: max(164,left) - gap, height: body.height)
        sideGlass.position(in: self, regions: showSidebar ? [sidebar.frame] : [], radius: 18, below: sidebar)
        divider.frame = NSRect(x: body.minX-gap/2-3, y: top, width: 7, height: body.height)
        previewDivider.isHidden = !inspecting
        previewDivider.frame = NSRect(x: body.maxX+gap/2-3, y: top, width: 7, height: body.height)
        inspector.isHidden = !inspecting
        inspector.frame = NSRect(x: body.maxX+gap, y: top, width: max(205,right)-gap, height: body.height)
        middle.isHidden = !split
        leftPane.isHidden = !split && rightActive
        rightPane.isHidden = !split && !rightActive
        if split {
            let minimum = min(235, floor(body.width/2))
            let x = body.minX + min(body.width-minimum, max(minimum, floor(body.width*fraction)))
            let edge = x + (glass ? gap/2 : 1)
            leftPane.frame = NSRect(x: body.minX, y: body.minY, width: x-body.minX-gap/2, height: body.height)
            rightPane.frame = NSRect(x: edge, y: body.minY, width: body.maxX-edge, height: body.height)
            middle.frame = NSRect(x: x-3, y: body.minY, width: 7, height: body.height)
        } else {
            active.frame = body
        }
        status.frame = NSRect(x: 0, y: h-30, width: w, height: 30)
    }
}
