import AppKit
import Quartz

final class Inspector: Panel {
    private let title = label("Preview", 15, .labelColor, .semibold)
    private let image = NSImageView()
    private let name = label("", 14, .labelColor, .medium)
    private let properties = label("", 12, Palette.muted)
    private var quickLook: QLPreviewView?
    private var temporary: ArchivePreview?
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
        [image, name, title, close, properties].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let w = bounds.width
        let h = min(275, max(80, bounds.height - 220))
        title.frame = NSRect(x: 16, y: 15, width: w-62, height: 24)
        close.frame = NSRect(x: w-40, y: 10, width: 29, height: 29)
        image.frame = NSRect(x: 12, y: 48, width: w-24, height: h)
        quickLook?.frame = image.frame
        name.frame = NSRect(x: 16, y: h+62, width: w-32, height: 22)
        properties.frame = NSRect(x: 16, y: h+92, width: w-32, height: 116)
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
        guard !isHidden else { return }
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
        image.image = Icons.image(item.url, size: 96)
        guard !item.isFolder, !item.isLink else { return }
        if let archive = item.url.archive {
            guard let size = item.size, size <= 64 * 1024 * 1024 else {
                properties.stringValue = "Extract this file to preview it.\n\n" + properties.stringValue
                return
            }
            let token = generation
            let operation = BlockOperation()
            operation.addExecutionBlock { [weak self, weak operation] in
                guard let operation, !operation.isCancelled else { return }
                let file = try? ArchivePreview(archive)
                DispatchQueue.main.async { [weak self] in
                    guard let self, generation == token else { return }
                    job = nil
                    guard let file else {
                        properties.stringValue = "Preview unavailable. Extract this file to open it."
                        return
                    }
                    temporary = file
                    preview(file.file)
                }
            }
            job = operation
            Self.workers.addOperation(operation)
        } else { preview(item.url) }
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
    private var fraction: CGFloat = 0.5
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
    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        strip.frame = NSRect(x: 0, y: 0, width: w, height: 41)
        nav.frame = NSRect(x: 0, y: 41, width: w, height: 50)
        tools.frame = NSRect(x: 0, y: 92, width: w, height: 44)
        for (i, y) in [91, 136, h-31].enumerated() {
            lines[i].frame = NSRect(x: 0, y: y, width: w, height: 1)
        }
        let left = showSidebar ? min(sidebarWidth, floor(w*(split ? 0.23 : 0.34))) : 0
        let right = inspecting ? min(inspectorWidth, floor(w*(split ? 0.27 : 0.35))) : 0
        let body = NSRect(x: left, y: 137, width: max(1,w-left-right), height: max(1,h-168))
        sidebar.isHidden = !showSidebar
        divider.isHidden = !showSidebar
        sidebar.frame = NSRect(x: 0, y: 137, width: max(164,left), height: body.height)
        divider.frame = NSRect(x: left-3, y: 137, width: 7, height: body.height)
        previewDivider.isHidden = !inspecting
        previewDivider.frame = NSRect(x: w-right-3, y: 137, width: 7, height: body.height)
        inspector.isHidden = !inspecting
        inspector.frame = NSRect(x: w-right, y: 137, width: max(205,right), height: body.height)
        middle.isHidden = !split
        leftPane.isHidden = !split && rightActive
        rightPane.isHidden = !split && !rightActive
        if split {
            let minimum = min(235, floor(body.width/2))
            let x = body.minX + min(body.width-minimum, max(minimum, floor(body.width*fraction)))
            leftPane.frame = NSRect(x: left, y: body.minY, width: x-left, height: body.height)
            rightPane.frame = NSRect(x: x+1, y: body.minY, width: body.maxX-x-1, height: body.height)
            middle.frame = NSRect(x: x-3, y: body.minY, width: 7, height: body.height)
        } else {
            active.frame = body
        }
        status.frame = NSRect(x: 0, y: h-30, width: w, height: 30)
    }
}
