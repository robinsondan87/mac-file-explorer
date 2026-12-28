import AppKit

/// A pane owns its tabs and all the work that can outlive a single navigation.
/// Selecting a different pane never moves a pending search to the other side.
final class ExplorerPane: Panel {
    let browser = FileBrowser()
    let overview = Overview()
    let message = label("", 14, Palette.muted)
    let header = PaneHeader()
    let watcher = FolderObserver()
    var tabs = [ExplorerTab(Locations.home, grid: UserDefaults.standard.bool(forKey: "grid"))]
    var index = 0
    var tab: ExplorerTab { tabs[index] }
    var visit: Visit { tab.current }
    var job: BlockOperation?
    var generation = UUID()
    var openRequest: UUID?
    var loading = false
    var switching = false
    var hasRendered = false
    var loadError: String?
    var stage = ""
    var split = false { didSet { needsLayout = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.explorerTab])
        fill = Palette.surface
        message.alignment = .center
        message.cell?.wraps = true
        message.maximumNumberOfLines = 5
        message.isHidden = true
        [browser, overview, message, header].forEach {
            $0.clipsToBounds = true
            addSubview($0)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func stop() {
        watcher.stop()
        job?.cancel()
        job = nil
        generation = UUID()
    }
    func setMessage(_ text: String?) {
        message.stringValue = text ?? ""
        message.isHidden = text == nil
    }

    override func layout() {
        super.layout()
        header.isHidden = !split
        let inset: CGFloat = split ? 36 : 0
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 36)
        let content = NSRect(x: 0, y: inset, width: bounds.width, height: max(1, bounds.height-inset))
        browser.frame = content
        overview.frame = content
        message.frame = NSRect(x: 18, y: inset+65, width: max(10, bounds.width-36), height: 140)
    }
}

private final class PanePathLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class PaneHeader: Panel {
    let up = ToolButton("", tip: "Up one level", size: 12)
    let path = ToolButton("", tip: "Edit path")
    private let location = PanePathLabel(labelWithString: "")
    let copyAcross = ToolButton("", tip: "Copy to other pane")
    let moveAcross = ToolButton("", tip: "Move to other pane")
    let close = ToolButton("", tip: "Close this pane")
    let spinner = NSProgressIndicator()
    private let line = Panel(Palette.line)

    override init(frame: NSRect) {
        super.init(frame: frame)
        up.image = Icons.symbol("arrow.up", color: Palette.muted, size: 13)
        close.image = Icons.symbol("xmark", color: Palette.muted, size: 11)
        location.font = .systemFont(ofSize: 12, weight: .medium)
        location.lineBreakMode = .byTruncatingHead
        location.setAccessibilityElement(false)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        [up, path, location, copyAcross, moveAcross, close, line, spinner].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ pane: ExplorerPane, active: Bool, other: ExplorerPane, busy: Bool) {
        let url = pane.visit.folder
        fill = active ? Palette.selection : Palette.chrome
        line.fill = active ? Palette.accent : Palette.line
        let text = pane.visit.searching ? pane.visit.title : Locations.displayPath(url)
        location.stringValue = text
        location.textColor = active ? Palette.accent : .labelColor
        path.toolTip = text
        path.setAccessibilityLabel((active ? "Active pane, " : "Pane, ") + text)
        up.isEnabled = pane.visit.searching || Locations.parent(url) != nil
        let selection = pane.browser.selected
        let canSend = !pane.visit.overview && !selection.isEmpty && !busy &&
            other.visit.folder.isFileURL && !other.visit.searching && other.loadError == nil &&
            !(other.loading && other.visit.folder.mayBlockOnAccess)
        copyAcross.isEnabled = canSend
        moveAcross.isEnabled = canSend && !pane.visit.inArchive && selection.contains {
            $0.url.deletingLastPathComponent().path != other.visit.folder.path
        }
        let destination = Locations.title(other.visit.folder)
        copyAcross.toolTip = (pane.visit.inArchive ? "Extract to " : "Copy to ") + destination
        copyAcross.setAccessibilityLabel(pane.visit.inArchive ? "Extract to other pane" : "Copy to other pane")
        moveAcross.toolTip = "Move to " + destination
        if pane.loading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let w = bounds.width
        up.frame = NSRect(x: 5, y: 4, width: 27, height: 27)
        spinner.frame = NSRect(x: w-116, y: 10, width: 16, height: 16)
        let end = spinner.isHidden ? w-96 : w-120
        path.frame = NSRect(x: 34, y: 4, width: max(1,end-34), height: 27)
        location.frame = NSRect(x: 38, y: 10, width: max(1,end-42), height: 18)
        copyAcross.frame = NSRect(x: w-94, y: 4, width: 29, height: 27)
        moveAcross.frame = NSRect(x: w-64, y: 4, width: 29, height: 27)
        close.frame = NSRect(x: w-32, y: 4, width: 26, height: 27)
        line.frame = NSRect(x: 0, y: 34, width: w, height: 2)
    }
}
