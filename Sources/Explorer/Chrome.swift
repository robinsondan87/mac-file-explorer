import AppKit

private final class TabButton: ToolButton, NSDraggingSource, ExplorerTabSource {
    weak var origin: ExplorerController?
    var draggedTab: ExplorerTab?
    var position = 0
    private var start: NSPoint?

    override func mouseDown(with event: NSEvent) { start = event.locationInWindow }
    override func mouseUp(with event: NSEvent) {
        defer { start = nil }
        if start != nil, bounds.contains(convert(event.locationInWindow, from: nil)) { handler?() }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start, let owner = window?.windowController as? ExplorerController, !owner.busy,
              hypot(start.x-event.locationInWindow.x, start.y-event.locationInWindow.y) > 4 else { return }
        self.start = nil
        origin = owner
        let paste = NSPasteboardItem()
        paste.setString("tab", forType: .explorerTab)
        let drag = NSDraggingItem(pasteboardWriter: paste)
        let picture = NSImage(size: bounds.size, flipped: true) { [self] area in
            Palette.chrome.setFill()
            NSBezierPath(roundedRect: area, xRadius: 8, yRadius: 8).fill()
            draw(area)
            return true
        }
        drag.setDraggingFrame(bounds, contents: picture)
        let session = beginDraggingSession(with: [drag], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }
    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        // A rejected drop on an existing window and Esc are both cancellations.
        guard operation.isEmpty, NSEvent.pressedMouseButtons & 1 == 0,
              NSApp.currentEvent?.type != .keyDown, let origin, let draggedTab,
              !NSApp.windows.contains(where: { $0.isVisible && $0.windowController is ExplorerController &&
                $0.frame.contains(point) }) else { return }
        origin.detachTab(draggedTab, near: point)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
    var onClose: (() -> Void)?
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { onClose?() }
    }
    override func draw(_ dirtyRect: NSRect) {
        if ExplorerTheme.isGlass {
            if hovering && !active {
                NSColor.labelColor.withAlphaComponent(0.07).setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 16, yRadius: 16).fill()
            }
        } else if active || hovering {
            (active ? Palette.chrome : Palette.hover).setFill()
            NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height+7),
                         xRadius: 8, yRadius: 8).fill()
            NSRect(x: 0, y: bounds.height-8, width: bounds.width, height: 8).fill()
        }
        image?.draw(in: NSRect(x: 12, y: (bounds.height-18)/2, width: 18, height: 18))
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        (title as NSString).draw(in: NSRect(x: 38, y: (bounds.height-17)/2, width: max(1, bounds.width-72), height: 18),
                                 withAttributes: [.font: NSFont.systemFont(ofSize: 13),
                                                  .foregroundColor: NSColor.labelColor, .paragraphStyle: p])
    }
}

final class TabStrip: Panel {
    private let marker = Panel()
    private let spring = DragSpring()
    private let files = DropPolicy()
    private weak var fileTarget: ExplorerTab?
    private func clearDrag() {
        marker.removeFromSuperview()
        fileTarget = nil
        spring.cancel()
    }
    private func fileTab(_ sender: NSDraggingInfo) -> TabButton? {
        let point = convert(sender.draggingLocation, from: nil)
        return subviews.compactMap { $0 as? TabButton }.first { $0.frame.contains(point) }
    }
    private func fileDrag(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let owner = window?.windowController as? ExplorerController, owner.canEnqueue,
              let button = fileTab(sender), let tab = button.draggedTab,
              tab.current.folder.isFileURL, !tab.current.searching else {
            clearDrag()
            return []
        }
        let url = tab.current.folder
        let operation = files.validate(sender, to: url)
        guard !operation.isEmpty else { clearDrag(); return [] }
        if fileTarget !== tab { spring.cancel() }
        fileTarget = tab
        if marker.superview == nil { addSubview(marker) }
        marker.fill = Palette.accent
        marker.frame = NSRect(x: button.frame.minX + 4, y: button.frame.maxY - 3, width: button.frame.width - 8, height: 3)
        if button.position != index {
            spring.update(sender, to: url) { [weak self, weak tab] in
                guard let self, let tab, fileTarget === tab, tab.current.folder == url, !tab.current.searching,
                      let i = tabs.firstIndex(where: { $0 === tab }) else { return }
                choose?(i)
            }
        } else { spring.cancel() }
        return operation
    }
    private var insertion = 0
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.explorerTab, .fileURL])
        NotificationCenter.default.addObserver(self, selector: #selector(rebuild), name: Shortcuts.didChange, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !(sender.draggingSource is ExplorerTabSource) { return fileDrag(sender) }
        guard let drag = sender.draggingSource as? ExplorerTabSource, drag.origin?.busy == false,
              (window?.windowController as? ExplorerController)?.busy == false else { return [] }
        let x = convert(sender.draggingLocation, from: nil).x
        let buttons = subviews.compactMap { $0 as? TabButton }
        guard let last = buttons.last else { return [] }
        let next = buttons.first { x < $0.frame.midX }
        insertion = next?.position ?? last.position + 1
        if marker.superview == nil { addSubview(marker) }
        marker.fill = Palette.accent
        marker.frame = NSRect(x: (next?.frame.minX ?? last.frame.maxX)-1, y: 7, width: 3, height: 32)
        return .move
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { clearDrag() }
    override func draggingEnded(_ sender: NSDraggingInfo) { clearDrag() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { clearDrag() }
        if let target = fileTarget, fileTab(sender)?.draggedTab === target,
           let owner = window?.windowController as? ExplorerController,
           owner.canEnqueue, target.current.folder.isFileURL, !target.current.searching {
            let folder = target.current.folder
            return files.accept(sender, to: folder) { urls, move in owner.transfer(urls, to: folder, move: move) }
        }
        guard let drag = sender.draggingSource as? ExplorerTabSource,
              let source = drag.origin, let moving = drag.draggedTab,
              let owner = window?.windowController as? ExplorerController else { return false }
        return owner.moveTab(moving, from: source, to: owner.pane, before: insertion)
    }
    var choose: ((Int) -> Void)?
    var close: ((Int) -> Void)?
    var add: (() -> Void)?
    var duplicate: ((Int) -> Void)?
    var tabs: [ExplorerTab] = []
    var index = 0
    private var oldWidth: CGFloat = 0
    private let selectedGlass = GlassBackdrop()
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.zoom(nil) } else { window?.performDrag(with: event) }
    }
    override func layout() {
        super.layout()
        if oldWidth != bounds.width { rebuild() }
    }
    @objc func rebuild() {
        oldWidth = bounds.width
        subviews.forEach { $0.removeFromSuperview() }
        guard bounds.width > 0, !tabs.isEmpty else { return }
        let available = bounds.width - 204
        let count = min(tabs.count, max(1, Int(available/130)))
        let start = max(0, index - count + 1)
        let width = min(232, floor(available/CGFloat(count)))
        var x: CGFloat = 88
        for i in start..<(start+count) {
            let visit = tabs[i].current
            let button = TabButton(visit.title, tip: Locations.displayPath(visit.folder)) { [weak self] in self?.choose?(i) }
            button.position = i
            button.draggedTab = tabs[i]
            button.image = visit.searching ? Icons.symbol("magnifyingglass", color: Palette.accent, size: 15)
                : Icons.image(visit.folder, size: 18)
            button.active = index == i
            button.frame = NSRect(x: x, y: 6, width: width - 1, height: ExplorerTheme.isGlass ? 33 : 35)
            if button.active {
                selectedGlass.position(in: self, regions: [button.frame], radius: 16.5)
            }
            button.onClose = { [weak self] in self?.close?(i) }
            button.menu = Shortcuts.updateMenu(NSMenu([
                ActionItem("Duplicate tab", icon: "plus.square.on.square") { [weak self] in self?.duplicate?(i) },
                ActionItem("Close tab", icon: "xmark") { [weak self] in self?.close?(i) }
            ]))
            if let owner = window?.windowController as? ExplorerController {
                let tab = tabs[i]
                button.menu?.insertItem(ActionItem("Move tab to new window", icon: "macwindow.badge.plus",
                    enabled: !owner.busy && (owner.ui.split || tabs.count > 1)) { [weak owner] in
                    owner?.detachTab(tab)
                }, at: 1)
                button.menu?.addItem(ActionItem("Reopen closed tab", icon: "arrow.uturn.backward",
                    enabled: !owner.closedTabs.isEmpty) { [weak owner] in owner?.reopenClosedTab() })
            }
            if let owner = window?.windowController as? ExplorerController, owner.ui.split {
                let tab = tabs[i]
                button.menu?.insertItem(ActionItem("Move tab to other pane", icon: "rectangle.split.2x1") { [weak owner] in
                    owner?.transferTabToOtherPane(tab)
                }, at: 1)
            }
            addSubview(button)
            let close = ToolButton("", tip: Shortcuts.tip("Close tab", .closeTab)) { [weak self] in self?.close?(i) }
            close.image = Icons.symbol("xmark", color: Palette.muted, size: 10)
            close.frame = NSRect(x: x+width-30, y: 12, width: 22, height: 22)
            addSubview(close)
            x += width
        }
        let plus = ToolButton("", tip: Shortcuts.tip("New tab", .newTab)) { [weak self] in self?.add?() }
        plus.image = Icons.symbol("plus", color: .labelColor, size: 14)
        plus.frame = NSRect(x: x+4, y: 9, width: 30, height: 28)
        addSubview(plus)
        let theme = ToolButton("", tip: "Theme")
        theme.image = Icons.symbol("paintpalette", color: .labelColor, size: 15)
        theme.frame = NSRect(x: bounds.width - 46, y: 7, width: 32, height: 30)
        theme.handler = { [weak theme] in
            guard let theme else { return }
            ExplorerTheme.menu().below(theme)
        }
        addSubview(theme)
        if count < tabs.count {
            let more = ToolButton("", icon: "chevron.down", tip: "All tabs", size: 12)
            more.frame = NSRect(x: x+36, y: 9, width: 30, height: 28)
            more.handler = { [weak self, weak more] in
                guard let self, let more else { return }
                NSMenu(tabs.indices.map { i in
                    ActionItem(self.tabs[i].current.title, checked: i == self.index) { [weak self] in self?.choose?(i) }
                }).below(more)
            }
            addSubview(more)
        }
    }
}

private final class Breadcrumb: ToolButton {
    private let files = DropPolicy()
    var targetFolder: URL? {
        didSet {
            if targetFolder?.isFileURL == true { registerForDraggedTypes([.fileURL]) }
        }
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let folder = targetFolder, (window?.windowController as? ExplorerController)?.canEnqueue == true
        else { active = false; return [] }
        let result = files.validate(sender, to: folder)
        active = !result.isEmpty
        return result
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { active = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { active = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { active = false }
        guard let folder = targetFolder, let owner = window?.windowController as? ExplorerController,
              owner.canEnqueue else { return false }
        return files.accept(sender, to: folder) { urls, move in owner.transfer(urls, to: folder, move: move) }
    }
}

final class AddressBar: Panel, NSTextFieldDelegate {
    private let editor = NSTextField()
    private let trail = Panel()
    private var lookup: Task<Void, Never>?
    private var completion: (paths: [String], index: Int)?
    var onNavigate: ((URL) -> Void)?
    var onCommit: ((String) -> Void)?
    var onCancel: (() -> Void)?
    var location = Locations.home { didSet { finish(); rebuild() } }
    private var lastWidth: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = Palette.surface
        border = Palette.border
        radius = 6
        addSubview(trail)
        editor.isHidden = true
        editor.isBordered = false
        editor.drawsBackground = false
        editor.focusRingType = .none
        editor.font = .systemFont(ofSize: 13)
        editor.usesSingleLineMode = true
        editor.cell?.isScrollable = true
        editor.delegate = self
        editor.setAccessibilityLabel("Address")
        editor.toolTip = "Tab to complete a path • Shift-Tab to cycle backwards"
        addSubview(editor)
        toolTip = Shortcuts.tip("Edit address", .address)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        editor.frame = NSRect(x: 10, y: 8, width: bounds.width - 20, height: 20)
        trail.frame = bounds
        if lastWidth != bounds.width { rebuild() }
    }
    private func rebuild() {
        lastWidth = bounds.width
        trail.subviews.forEach { $0.removeFromSuperview() }
        guard bounds.width > 0 else { return }
        let urls = Locations.ancestors(of: location)
        let image = NSImageView(image: Icons.image(location, size: 18))
        image.frame = NSRect(x: 11, y: 8, width: 18, height: 18)
        trail.addSubview(image)
        var x: CGFloat = 36
        var remaining = max(1, bounds.width - 102)
        var crumbs: [(URL, CGFloat)] = []
        for url in urls.reversed() {
            let width = ceil((Locations.title(url) as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width) + 18
            if width > remaining && !crumbs.isEmpty { break }
            crumbs.insert((url, min(width, remaining)), at: 0)
            remaining -= width + 18
        }
        if crumbs.count < urls.count {
            let ellipsis = ToolButton("", tip: "Parent folders")
            ellipsis.image = Icons.symbol("ellipsis", color: .labelColor, size: 13)
            ellipsis.frame = NSRect(x: x, y: 4, width: 24, height: 26)
            ellipsis.handler = { [weak self, weak ellipsis] in
                guard let ellipsis else { return }
                NSMenu(urls.dropLast(crumbs.count).map { url in
                    ActionItem(Locations.title(url)) { [weak self] in self?.onNavigate?(url) }
                }).below(ellipsis)
            }
            trail.addSubview(ellipsis)
            x += 25
        }
        for (url, width) in crumbs {
            let tip = url.isFileURL ? "Other folders alongside \(Locations.title(url))" : "Locations"
            let arrow = ToolButton("", tip: tip)
            arrow.image = Icons.symbol("chevron.right", color: Palette.muted, size: 10)
            arrow.frame = NSRect(x: x, y: 4, width: 18, height: 26)
            arrow.handler = { [weak self, weak arrow] in
                guard let arrow else { return }
                self?.showSiblings(of: url, below: arrow)
            }
            trail.addSubview(arrow)
            x += 18
            let button = Breadcrumb(Locations.title(url), tip: Locations.displayPath(url)) { [weak self] in self?.onNavigate?(url) }
            button.targetFolder = url
            button.frame = NSRect(x: x, y: 4, width: width, height: 26)
            trail.addSubview(button)
            x += width
        }
    }
    nonisolated static func siblings(of url: URL, hidden: Bool) throws -> [URL] {
        if let virtual = url.archive {
            if let parent = virtual.parent.archive {
                return try parent.items(hidden: hidden).filter(\.isFolder).map(\.url)
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            }
            return [url] + (try Files.list(virtual.parent, hidden: hidden)).filter(\.isFolder).map(\.url)
        }
        guard url.isFileURL, let parent = Locations.parent(url) else {
            return [Locations.home, Locations.computer, Locations.user]
        }
        if parent == Locations.computer { return Locations.volumes }
        return try Files.list(parent, hidden: hidden)
            .filter(\.isFolder).map(\.url)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func showSiblings(of url: URL, below arrow: ToolButton) {
        lookup?.cancel()
        let hidden = UserDefaults.standard.bool(forKey: "showHidden")
        lookup = Task { [weak self, weak arrow] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try AddressBar.siblings(of: url, hidden: hidden) }
            }.value
            guard !Task.isCancelled, let self, let arrow, arrow.window?.isKeyWindow == true else { return }
            let menu = NSMenu([])
            switch result {
            case .success(let urls):
                for choice in urls {
                    let current = choice.isFileURL ? choice.path == url.path : choice == url
                    let item = ActionItem(Locations.title(choice), checked: current) { [weak self] in
                        self?.onNavigate?(choice)
                    }
                    item.image = choice.isFileURL && url.isFileURL && Locations.parent(url) != Locations.computer
                        ? Icons.folder(16) : Icons.image(choice, size: 16)
                    menu.addItem(item)
                }
                if urls.isEmpty { menu.addItem(ActionItem("No folders", enabled: false) {}) }
            case .failure(let error):
                menu.addItem(ActionItem(error.localizedDescription, enabled: false) {})
            }
            arrow.active = true
            menu.below(arrow)
            arrow.active = false
        }
    }

    // Keep the typed prefix, including relative segments and ~, so another
    // Tab can cycle names without changing the rest of the address.
    nonisolated static func completions(_ text: String, relativeTo base: URL, hidden: Bool) throws -> [String] {
        var path = text
        if path.hasPrefix("\"") {
            path.removeFirst()
            if path.hasSuffix("\"") { path.removeLast() }
        }
        if path.hasPrefix("file://"), let url = URL(string: path) {
            path = url.path + (url.hasDirectoryPath && url.path != "/" ? "/" : "")
        }
        if path == "~" || path == ".." { return [path + "/"] }
        let raw = path as NSString
        let slash = raw.range(of: "/", options: .backwards)
        let split = slash.location == NSNotFound ? 0 : NSMaxRange(slash)
        let prefix = raw.substring(to: split), fragment = raw.substring(from: split)
        guard let parent = Locations.resolve(prefix.isEmpty ? "." : prefix, relativeTo: base),
              parent.isFileURL || parent.archive != nil else { return [] }
        let showAll = hidden || fragment.hasPrefix(".")
        let items = try parent.archive?.items(hidden: showAll) ?? Files.list(parent, hidden: showAll)
        return items
            .filter { fragment.isEmpty || $0.name.range(of: fragment, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil }
            .sorted {
                if $0.isFolder != $1.isFolder { return $0.isFolder }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            .map { prefix + $0.name + ($0.isFolder ? "/" : "") }
    }

    private func complete(_ textView: NSTextView, backwards: Bool) -> Bool {
        let text = textView.string
        guard !text.isEmpty, textView.selectedRange().location == text.utf16.count else { return false }
        if let (paths, index) = completion, paths.count > 1, paths[index] == text {
            let next = (index + (backwards ? paths.count - 1 : 1)) % paths.count
            apply(paths, at: next, to: textView)
            return true
        }
        lookup?.cancel()
        let base = location, hidden = UserDefaults.standard.bool(forKey: "showHidden")
        lookup = Task { [weak self, weak textView] in
            let paths = await Task.detached(priority: .userInitiated) {
                (try? AddressBar.completions(text, relativeTo: base, hidden: hidden)) ?? []
            }.value
            guard !Task.isCancelled, let self, let textView, editor.currentEditor() === textView,
                  textView.string == text, textView.selectedRange().location == text.utf16.count else { return }
            guard !paths.isEmpty else { NSSound.beep(); return }
            apply(paths, at: backwards ? paths.count - 1 : 0, to: textView)
        }
        return true
    }

    private func apply(_ paths: [String], at index: Int, to textView: NSTextView) {
        textView.insertText(paths[index], replacementRange: NSRange(location: 0, length: textView.string.utf16.count))
        completion = (paths, index)
    }

    func applyTheme() {
        fill = ExplorerTheme.isGlass ? nil : Palette.surface
        radius = ExplorerTheme.isGlass ? 17 : 6
        border = editor.isHidden ? (ExplorerTheme.isGlass ? nil : Palette.border) : Palette.accent
        rebuild()
    }

    override func mouseDown(with event: NSEvent) { edit() }
    func edit() {
        lookup?.cancel()
        completion = nil
        trail.isHidden = true
        editor.isHidden = false
        border = Palette.accent
        editor.stringValue = Locations.displayPath(location)
        editor.selectText(nil)
    }
    func finish() {
        lookup?.cancel()
        completion = nil
        editor.isHidden = true
        trail.isHidden = false
        border = ExplorerTheme.isGlass ? nil : Palette.border
    }
    func controlTextDidChange(_ obj: Notification) {
        lookup?.cancel()
        completion = nil
    }
    func controlTextDidEndEditing(_ obj: Notification) { finish() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(insertTab(_:)): return complete(textView, backwards: false)
        case #selector(insertBacktab(_:)): return complete(textView, backwards: true)
        case #selector(insertNewline(_:)):
            let value = editor.stringValue
            finish()
            onCommit?(value)
        case #selector(cancelOperation(_:)):
            finish()
            onCancel?()
        default: return false
        }
        return true
    }
}

final class NavigationBar: Panel {
    let address = AddressBar()
    let search = NSSearchField()
    let back = ToolButton("", tip: "Back")
    let next = ToolButton("", tip: "Forward")
    let up = ToolButton("", tip: "Up one level")
    let refresh = ToolButton("", tip: "Refresh")
    let searchPanel = Panel(Palette.surface)
    private let glass = GlassBackdrop()
    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = Palette.chrome
        for (i, pair) in [(back, "arrow.left"), (next, "arrow.right"), (up, "arrow.up"), (refresh, "arrow.clockwise")].enumerated() {
            let (button, name) = pair
            button.image = Icons.symbol(name, color: .labelColor, size: 15)
            button.frame = NSRect(x: 10 + CGFloat(i)*39, y: 9, width: 34, height: 32)
            addSubview(button)
        }
        addSubview(address)
        addSubview(searchPanel)
        searchPanel.radius = 6
        searchPanel.border = Palette.border
        searchPanel.addSubview(search)
        search.isBordered = false
        search.isBezeled = false
        search.drawsBackground = false
        search.focusRingType = .none
        search.font = .systemFont(ofSize: 13)
        search.sendsWholeSearchString = true
        search.setAccessibilityLabel("Search files and contents. Press Return to search subfolders.")
        NotificationCenter.default.addObserver(self, selector: #selector(updateTips), name: Shortcuts.didChange, object: nil)
        updateTips()
    }
    @objc private func updateTips() {
        back.toolTip = Shortcuts.tip("Back", .back)
        next.toolTip = Shortcuts.tip("Forward", .forward)
        up.toolTip = Shortcuts.tip("Up one level", .up)
        refresh.toolTip = Shortcuts.tip("Refresh", .refresh)
        address.toolTip = Shortcuts.tip("Edit address", .address)
        search.toolTip = Shortcuts.tip("Search names and indexed contents. Try name:report, ext:pdf or content:invoice.", .find)
    }
    required init?(coder: NSCoder) { fatalError() }
    func applyTheme() {
        address.applyTheme()
        searchPanel.fill = ExplorerTheme.isGlass ? nil : Palette.surface
        searchPanel.radius = ExplorerTheme.isGlass ? 17 : 6
        searchPanel.border = search.currentEditor() != nil ? Palette.accent : (ExplorerTheme.isGlass ? nil : Palette.border)
    }

    override func layout() {
        super.layout()
        let width = min(315, floor(bounds.width * 0.245))
        address.frame = NSRect(x: 172, y: 8, width: bounds.width-196-width, height: 34)
        searchPanel.frame = NSRect(x: bounds.width-width-13, y: 8, width: width, height: 34)
        let pad: CGFloat = ExplorerTheme.isGlass ? 10 : 6
        search.frame = NSRect(x: pad, y: 6, width: width-2*pad, height: 22)
        glass.position(in: self, regions: [NSRect(x: 9, y: 8, width: 154, height: 34),
                                           address.frame, searchPanel.frame], radius: 17)
    }
}

final class CommandBar: Panel {
    private let glass = GlassBackdrop()
    private var separators = [NSView]()
    let new = ToolButton("New", icon: "plus.circle", menu: true)
    let cut = ToolButton("", icon: "scissors", tip: "Cut  ⌘X")
    let copy = ToolButton("", icon: "square.on.square", tip: "Copy  ⌘C")
    let paste = ToolButton("", icon: "doc.on.clipboard", tip: "Paste  ⌘V")
    let rename = ToolButton("", icon: "character.cursor.ibeam", tip: "Rename")
    let share = ToolButton("", icon: "square.and.arrow.up", tip: "Share")
    let trash = ToolButton("", icon: "trash", tip: "Move to Trash")
    let sort = ToolButton("Sort", icon: "arrow.up.arrow.down", menu: true)
    let view = ToolButton("View", icon: "list.bullet", menu: true)
    let more = ToolButton("", tip: "More options")
    let split = ToolButton("Split", icon: "rectangle.split.2x1", tip: "Toggle dual panes")
    let extract = ToolButton("Extract", icon: "doc.zipper", tip: "Extract archive", menu: true)
    let undo = ToolButton("", icon: "arrow.uturn.backward", tip: "Undo  ⌘Z", size: 14)
    let redo = ToolButton("", icon: "arrow.uturn.forward", tip: "Redo  ⇧⌘Z", size: 14)
    var showsExtraction = false { didSet { needsLayout = true } }
    let preview = ToolButton("Preview", icon: "sidebar.right", tip: "Preview pane")

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = Palette.surface
        more.image = Icons.symbol("ellipsis", color: .labelColor, size: 15)
        var x: CGFloat = 10
        func place(_ button: NSView, _ width: CGFloat) {
            addSubview(button)
            button.frame = NSRect(x: x, y: 6, width: width, height: 32)
            x += width + 4
        }
        func sep() {
            let bar = Panel(Palette.line)
            separators.append(bar)
            bar.frame = NSRect(x: x+7, y: 11, width: 1, height: 22)
            addSubview(bar)
            x += 20
        }
        place(new, 85)
        sep()
        for b in [cut, copy, paste, rename, share, trash] { place(b, 35) }
        sep()
        place(sort, 84)
        place(view, 89)
        sep()
        place(more, 34)
        [undo, redo, extract, split, preview].forEach(addSubview)
        extract.isHidden = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateTips), name: Shortcuts.didChange, object: nil)
        updateTips()
    }
    @objc private func updateTips() {
        rename.toolTip = Shortcuts.tip("Rename", .rename)
        trash.toolTip = Shortcuts.tip("Move to Trash", .trash)
        split.toolTip = Shortcuts.tip("Toggle dual panes", .split)
        preview.toolTip = Shortcuts.tip("Preview pane", .preview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let w = bounds.width
        let compact = w < 875
        let previewWidth: CGFloat = compact ? 36 : 96
        let splitWidth: CGFloat = compact ? 36 : 78
        preview.title = compact ? "" : "Preview"
        split.title = compact ? "" : "Split"
        preview.frame = NSRect(x: w-previewWidth-10, y: 6, width: previewWidth, height: 32)
        split.frame = NSRect(x: preview.frame.minX-splitWidth-4, y: 6, width: splitWidth, height: 32)
        var x = more.frame.maxX+8
        let room = split.frame.minX - x
        let showHistory = room >= (showsExtraction ? 180 : 78)
        undo.isHidden = !showHistory
        redo.isHidden = !showHistory
        if showHistory {
            undo.frame = NSRect(x: x, y: 6, width: 33, height: 32)
            redo.frame = NSRect(x: x+36, y: 6, width: 33, height: 32)
            x += 74
        }
        extract.isHidden = !showsExtraction
        extract.title = split.frame.minX - x < 102 ? "" : "Extract"
        extract.chevron = !extract.title.isEmpty
        extract.frame = NSRect(x: x, y: 6, width: extract.title.isEmpty ? 36 : 100, height: 32)
        separators.forEach { $0.isHidden = ExplorerTheme.isGlass }
        func capsule(_ first: NSView, _ last: NSView) -> NSRect {
            first.frame.union(last.frame).insetBy(dx: -3, dy: -1)
        }
        let finalCommand = showsExtraction ? extract : showHistory ? redo : more
        glass.position(in: self, regions: [capsule(new, new), capsule(cut, trash),
            capsule(sort, view), capsule(more, finalCommand), capsule(split, preview)], radius: 17)
    }
}
