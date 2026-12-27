import AppKit

final class ExplorerWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, attachedSheet == nil,
           let explorer = windowController as? ExplorerController, explorer.handleKey(event) { return }
        if event.type == .otherMouseDown, let explorer = windowController as? ExplorerController {
            if event.buttonNumber == 3 { explorer.back(); return }
            if event.buttonNumber == 4 { explorer.forward(); return }
        }
        super.sendEvent(event)
    }
}

final class ExplorerController: NSWindowController, NSWindowDelegate, NSSearchFieldDelegate {
    let ui = ExplorerLayout()
    var browser: FileBrowser { ui.browser }
    var sidebar: Sidebar { ui.sidebar }
    var tools: CommandBar { ui.tools }
    var nav: NavigationBar { ui.nav }
    var tabs: [ExplorerTab]
    var index = 0
    var tab: ExplorerTab { tabs[index] }
    var visit: Visit { tab.current }
    var selected: [FileItem] { visit.overview ? [] : browser.selected }
    var writableLocation: Bool { visit.folder.isFileURL && !visit.searching && !busy }
    var busy = false
    var operationStatus = ""
    var undoBatch: [RestorePoint] = []
    var hidden = UserDefaults.standard.bool(forKey: "showHidden")
    var didClose: (() -> Void)?
    private let watcher = FolderObserver()
    private var job: BlockOperation?
    private var generation = UUID()
    private var loading = false
    private var switching = false
    private var loadError: String?
    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private let searchLimit = 5_000
    private static let recentChanged = Notification.Name("Explorer.recentChanged")
    @objc private func syncRecent(_ notification: Notification) {
        if notification.object as? ExplorerController !== self { updateOverview() }
    }
    var recent: [URL] {
        get { (UserDefaults.standard.stringArray(forKey: "recentItems") ?? []).compactMap { URL(string: $0) } }
        set {
            UserDefaults.standard.set(newValue.prefix(15).map(\.absoluteString), forKey: "recentItems")
            NotificationCenter.default.post(name: Self.recentChanged, object: self)
        }
    }

    init(folder: URL = Locations.home) {
        tabs = [ExplorerTab(folder, grid: UserDefaults.standard.bool(forKey: "grid"))]
        let window = ExplorerWindow(contentRect: NSRect(x: 0, y: 0, width: 1160, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.tabbingMode = .disallowed
        window.backgroundColor = Palette.surface
        window.minSize = NSSize(width: 770, height: 470)
        window.contentView = ui
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("ExplorerWindow")
        browser.compact = UserDefaults.standard.bool(forKey: "compact")
        ui.showSidebar = !UserDefaults.standard.bool(forKey: "hideSidebar")
        NotificationCenter.default.addObserver(self, selector: #selector(syncRecent), name: Self.recentChanged, object: nil)
        setUpNavigation()
        setUpCommands()
        if hidden { sidebar.refresh(hidden: true) }
        render()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func setUpNavigation() {
        nav.back.handler = { [weak self] in self?.back() }
        nav.next.handler = { [weak self] in self?.forward() }
        nav.up.handler = { [weak self] in self?.up() }
        nav.refresh.handler = { [weak self] in self?.refresh() }
        nav.address.onNavigate = { [weak self] in self?.navigate($0) }
        nav.address.onCommit = { [weak self] text in
            guard let self else { return }
            focus()
            guard let url = Locations.resolve(text, relativeTo: visit.folder) else { return }
            openURL(url)
        }
        nav.address.onCancel = { [weak self] in self?.focus() }
        nav.search.delegate = self
        nav.search.target = self
        nav.search.action = #selector(runSearch)
        ui.strip.choose = { [weak self] in self?.chooseTab($0) }
        ui.strip.close = { [weak self] in self?.closeTab($0) }
        ui.strip.add = { [weak self] in self?.newTab() }
        ui.strip.duplicate = { [weak self] index in
            guard let self else { return }
            newTab(tabs[index].current.folder)
        }
        sidebar.onNavigate = { [weak self] url in self?.navigate(url) }
        sidebar.onNewTab = { [weak self] url in self?.newTab(url) }
        sidebar.canDrop = { [weak self] _ in self?.busy == false }
        browser.canDrop = { [weak self] folder in
            guard let self else { return false }
            return !busy && (folder != nil || writableLocation)
        }
        sidebar.onDrop = { [weak self] urls, target, move in self?.transfer(urls, to: target, move: move) }
        sidebar.onPinsChanged = { [weak self] in self?.updateOverview() }
        sidebar.onVolumesChanged = { [weak self] in self?.updateOverview() }
        ui.overview.onOpen = { [weak self] url in self?.openURL(url) }
        ui.overview.onNewTab = { [weak self] url in self?.newTab(url) }
        ui.overview.isPinned = { [weak self] url in self?.sidebar.isPinned(url) ?? false }
        ui.overview.onPin = { [weak self] url in self?.sidebar.togglePin(url) }
        ui.overview.onClear = { [weak self] in self?.recent = []; self?.updateOverview() }
        ui.overview.onForget = { [weak self] url in self?.recent.removeAll { $0 == url }; self?.updateOverview() }
        browser.onSelection = { [weak self] in self?.selectionChanged() }
        browser.onOpen = { [weak self] item in self?.open(item) }
        browser.onDrop = { [weak self] urls, folder, move in
            guard let self, folder != nil || writableLocation else { return }
            transfer(urls, to: folder ?? visit.folder, move: move)
        }
        browser.makeMenu = { [weak self] in self?.contextMenu() ?? NSMenu() }
    }

    func windowDidBecomeKey(_ notification: Notification) { updateClipboard() }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if busy { alert("File operation in progress", "Please wait until the transfer finishes."); return false }
        return true
    }
    func windowWillClose(_ notification: Notification) {
        job?.cancel()
        NotificationCenter.default.removeObserver(self)
        watcher.stop()
        ui.inspector.show([])
        didClose?()
    }
    func focus() {
        if visit.overview { window?.makeFirstResponder(ui.overview) }
        else { browser.focus() }
    }

    func openURL(_ url: URL) {
        guard url.isFileURL else { navigate(url); return }
        do { open(try Files.item(url)) }
        catch { alert("Couldn’t open “" + url.lastPathComponent + "”", error.localizedDescription) }
    }

    func open(_ item: FileItem) {
        if item.isFolder { navigate(item.url) }
        else if NSWorkspace.shared.open(item.url) { remember(item.url) }
        else { alert("Couldn’t open “" + item.name + "”", "Check the file permissions and its default application.") }
    }
    private func remember(_ url: URL) {
        guard url.isFileURL else { return }
        recent = [url] + recent.filter { $0.path != url.path }
    }
    func navigate(_ url: URL, selecting: [URL] = []) {
        if url.isFileURL, url != visit.folder { remember(url) }
        tab.go(Visit(folder: url, selection: selecting))
        render()
    }
    func back() {
        guard !tab.back.isEmpty else { return }
        tab.previous()
        render()
    }
    func forward() {
        guard !tab.forward.isEmpty else { return }
        tab.next()
        render()
    }
    func up() {
        if visit.searching { clearSearch(); return }
        if let url = Locations.parent(visit.folder) { navigate(url, selecting: [visit.folder]) }
    }
    func refresh() {
        sidebar.refresh(hidden: hidden)
        load(preserving: true)
    }
    func newTab(_ url: URL = Locations.home) {
        tabs.append(ExplorerTab(url, grid: UserDefaults.standard.bool(forKey: "grid")))
        chooseTab(tabs.count-1)
    }
    func chooseTab(_ i: Int) {
        guard tabs.indices.contains(i) else { return }
        index = i
        render()
    }
    func closeTab(_ i: Int) {
        guard tabs.indices.contains(i) else { return }
        guard tabs.count > 1 else { window?.performClose(nil); return }
        tabs.remove(at: i)
        if i < index || index == tabs.count { index -= 1 }
        render()
    }
    func find() {
        window?.makeFirstResponder(nav.search)
        nav.search.selectText(nil)
    }
    @objc func runSearch() {
        let query = nav.search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { clearSearch(); return }
        tab.go(Visit(folder: visit.folder, query: query))
        render()
    }
    func clearSearch() {
        if visit.searching {
            if let last = tab.back.last, last.folder == visit.folder && !last.searching { back() }
            else { navigate(visit.folder) }
        } else { nav.search.stringValue = ""; focus() }
    }
    func controlTextDidBeginEditing(_ obj: Notification) { nav.searchPanel.border = Palette.accent }
    func controlTextDidEndEditing(_ obj: Notification) { nav.searchPanel.border = Palette.border }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if command == #selector(NSResponder.cancelOperation(_:)) { clearSearch(); return true }
        return false
    }

    func render() {
        switching = true
        ui.strip.tabs = tabs
        ui.strip.index = index
        ui.strip.rebuild()
        nav.address.location = visit.folder
        nav.back.isEnabled = !tab.back.isEmpty
        nav.next.isEnabled = !tab.forward.isEmpty
        nav.up.isEnabled = visit.searching || Locations.parent(visit.folder) != nil
        nav.search.placeholderAttributedString = NSAttributedString(string: "Search " + Locations.title(visit.scope),
            attributes: [.foregroundColor: Palette.muted, .font: NSFont.systemFont(ofSize: 13)])
        nav.search.stringValue = visit.query
        window?.title = visit.title + " – File Explorer"
        sidebar.select(visit.folder)
        ui.overview.isHidden = !visit.overview
        browser.isHidden = visit.overview
        if visit.overview && ui.inspecting { ui.inspecting = false; ui.layoutSubtreeIfNeeded() }
        browser.currentFolder = visit.folder.isFileURL && !visit.searching ? visit.folder : nil
        browser.iconSize = tab.iconSize
        browser.grid = tab.grid
        browser.display([], search: visit.searching, selecting: [])
        browser.sort(by: tab.sortKey, ascending: tab.ascending)
        switching = false
        focus()
        watcher.watch(visit.folder.isFileURL && !visit.searching ? visit.folder : nil) { [weak self] in
            guard let self, !busy else { return }
            load(preserving: true)
            sidebar.refresh(hidden: hidden)
        }
        load()
    }

    func updateOverview() {
        if visit.overview {
            ui.overview.display(visit.folder, pins: sidebar.pinned, recent: recent)
            updateUI()
        }
    }

    func load(preserving: Bool = false) {
        job?.cancel()
        generation = UUID()
        loadError = nil
        ui.message.isHidden = true
        if visit.overview {
            loading = false
            updateOverview()
            return
        }
        loading = true
        if !preserving { setMessage(visit.searching ? "Searching…   Press Esc to cancel." : "Working on it…") }
        updateUI()
        let request = generation, target = visit, hidden = self.hidden, limit = searchLimit
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let operation, !operation.isCancelled else { return }
            let result = Result {
                if target.searching {
                    return try Files.search(target.scope, query: target.query, hidden: hidden, limit: limit,
                        progress: { [weak self] matches in
                            DispatchQueue.main.async { [weak self] in
                                guard let self, generation == request, !operation.isCancelled else { return }
                                setMessage(nil)
                                let selection = visit.selection
                                switching = true
                                browser.display(matches, search: true, selecting: selection, preserveScroll: true)
                                switching = false
                                updateUI()
                            }
                        }, cancelled: { operation.isCancelled })
                }
                return try Files.list(target.folder, hidden: hidden)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == request, !operation.isCancelled else { return }
                loading = false
                do {
                    let files = try result.get()
                    browser.display(files, search: target.searching, selecting: visit.selection, preserveScroll: preserving || target.searching)
                    setMessage(files.isEmpty ? (target.searching ? "No items match your search." : "This folder is empty.") : nil)
                } catch {
                    loadError = error.localizedDescription
                    browser.display([], search: target.searching, selecting: [])
                    setMessage("Couldn’t read “" + Locations.title(target.scope) + "”\n\n" + error.localizedDescription)
                }
                updateUI()
            }
        }
        job = operation
        Self.workers.addOperation(operation)
    }

    private func setMessage(_ message: String?) {
        ui.message.stringValue = message ?? ""
        ui.message.isHidden = message == nil
    }
    private func selectionChanged() {
        guard !switching else { return }
        tab.current.selection = selected.map(\.url)
        tab.sortKey = browser.sortKey
        tab.ascending = browser.ascending
        updateUI()
    }
    func updateUI() {
        let items = selected
        let folder = !visit.overview
        let canAct = !items.isEmpty && !busy
        tools.new.isEnabled = writableLocation
        tools.cut.isEnabled = canAct
        tools.copy.isEnabled = canAct
        tools.rename.isEnabled = canAct && items.count == 1
        tools.trash.isEnabled = canAct
        tools.share.isEnabled = canAct
        tools.paste.isEnabled = writableLocation && FileClipboard.canPaste
        tools.sort.isEnabled = folder
        tools.preview.isEnabled = folder
        tools.preview.active = ui.inspecting
        ui.inspector.show(items)
        let bar = ui.status
        bar.list.isEnabled = folder
        bar.grid.isEnabled = folder
        bar.list.active = folder && !browser.grid
        bar.grid.active = folder && browser.grid
        if busy || loading { bar.progress.startAnimation(nil) } else { bar.progress.stopAnimation(nil) }
        var text: String
        if busy { text = operationStatus }
        else if loading { text = visit.searching ? "Searching…    |    \(browser.items.count) found    |    Esc to cancel" : "Loading folder…" }
        else if loadError != nil { text = "Folder unavailable" }
        else if !folder {
            let count = Locations.volumes.count
            text = visit.folder == Locations.home ? "\(sidebar.pinned.count) pinned folders    |    " : ""
            text += "\(count) " + (count == 1 ? "drive" : "drives")
        } else {
            let count = browser.items.count
            text = count == 1 ? "1 item" : "\(count) items"
            if visit.searching && count == searchLimit { text = "First \(searchLimit) matches" }
            if !items.isEmpty {
                text += "    |    \(items.count) selected"
                let bytes = items.compactMap(\.size)
                if !bytes.isEmpty { text += "    " + ByteCountFormatter.string(fromByteCount: bytes.reduce(0, +), countStyle: .file) }
            }
        }
        bar.status.stringValue = text
    }
}
