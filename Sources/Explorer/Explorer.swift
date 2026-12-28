import AppKit

final class ExplorerWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type),
           let explorer = windowController as? ExplorerController, explorer.ui.split {
            let other = explorer.ui.other
            if other.bounds.contains(other.convert(event.locationInWindow, from: nil)) {
                explorer.activate(other)
            }
        }
        if event.type == .leftMouseDown, event.modifierFlags.contains(.control), attachedSheet == nil,
           let explorer = windowController as? ExplorerController, explorer.browser.controlClick(event) { return }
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
    var browser: FileBrowser { pane.browser }
    var sidebar: Sidebar { ui.sidebar }
    var tools: CommandBar { ui.tools }
    var nav: NavigationBar { ui.nav }
    var tabs: [ExplorerTab] {
        get { pane.tabs }
        set { pane.tabs = newValue }
    }
    var index: Int {
        get { pane.index }
        set { pane.index = newValue }
    }
    var tab: ExplorerTab { tabs[index] }
    var visit: Visit { tab.current }
    var selected: [FileItem] { visit.overview ? [] : browser.selected }
    var writableLocation: Bool { visit.folder.isFileURL && !visit.searching && !busy && pane.loadError == nil && !(pane.loading && visit.folder.mayBlockOnAccess) }
    var busy = false
    lazy var transfers = TransferManager(owner: self)
    var closedTabs: [ExplorerTab] = []
    var resolveTransferConflict: ((TransferConflict) -> TransferDecision)?
    var renameEditor: RenameEditor?
    var connection: NetworkConnection?
    var operationStatus = ""
    let history = FileHistory()
    var hidden = UserDefaults.standard.bool(forKey: "showHidden")
    var didClose: (() -> Void)?
    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()
    // A pending system authorisation or stalled network read should never
    // consume the workers responsible for local folders.
    private static let volumeReaders: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private let searchLimit = 5_000
    private static let recentChanged = Notification.Name("Explorer.recentChanged")
    @objc private func syncRecent(_ notification: Notification) {
        if visiblePanes.contains(where: { $0.visit.overview }) { updateOverview() }
    }
    var recent: [URL] {
        get { (UserDefaults.standard.stringArray(forKey: "recentItems") ?? []).compactMap { URL(string: $0) } }
        set {
            UserDefaults.standard.set(newValue.prefix(15).map(\.absoluteString), forKey: "recentItems")
            NotificationCenter.default.post(name: Self.recentChanged, object: self)
        }
    }

    init(folder: URL = Locations.home) {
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
        tabs = [ExplorerTab(folder, grid: UserDefaults.standard.bool(forKey: "grid"))]
        ui.panes.forEach(setUpPane)
        ui.showSidebar = !UserDefaults.standard.bool(forKey: "hideSidebar")
        NotificationCenter.default.addObserver(self, selector: #selector(syncRecent), name: Self.recentChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(syncRecent), name: HomeStore.changed, object: nil)
        setUpNavigation()
        setUpCommands()
        NotificationCenter.default.addObserver(self, selector: #selector(changeTheme), name: ExplorerTheme.didChange, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(changeTheme),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        ui.applyTheme()
        if hidden { sidebar.refresh(hidden: true) }
        render()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func changeTheme() {
        ui.applyTheme()
        updateOverview()
    }

    private func setUpNavigation() {
        nav.back.handler = { [weak self] in self?.back() }
        nav.next.handler = { [weak self] in self?.forward() }
        nav.up.handler = { [weak self] in self?.up() }
        nav.refresh.handler = { [weak self] in self?.refresh() }
        nav.address.onNavigate = { [weak self] in self?.navigate($0) }
        nav.address.onCommit = { [weak self] text in
            guard let self else { return }
            focus()
            let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.lowercased().hasPrefix("sftp://") { SFTPBrowser.open(raw); return }
            if raw.hasPrefix("\\\\") || raw.hasPrefix("//") ||
                ["https://", "http://", "smb://"].contains(where: { raw.lowercased().hasPrefix($0) }) {
                if ShareDiscovery.server(raw) != nil { showNetwork(raw); return }
                guard let share = NetworkShare(raw) else {
                    alert("Check the address", "Use a valid share path without a username or password.")
                    return
                }
                showNetwork(share.url.absoluteString)
                return
            }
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
        ui.strip.duplicate = { [weak self] in self?.duplicateTab($0) }
        sidebar.onNavigate = { [weak self] url in self?.openPlace(url, inNewTab: false) }
        sidebar.onNewTab = { [weak self] url in self?.openPlace(url, inNewTab: true) }
        sidebar.canDrop = { [weak self] _ in self?.canEnqueue == true }
        sidebar.onDrop = { [weak self] urls, target, move in self?.transfer(urls, to: target, move: move) }
        sidebar.onPinsChanged = { [weak self] in self?.updateOverview() }
        sidebar.onVolumesChanged = { [weak self] in self?.updateOverview() }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        FileShelf.shared.target(self)
        updateClipboard()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if busy { alert("File operation in progress", "Please wait until the transfer finishes."); return false }
        return true
    }
    func windowWillClose(_ notification: Notification) {
        FileShelf.shared.closed(self)
        transfers.close()
        connection?.cancel()
        renameEditor?.cancel()
        ui.panes.forEach { $0.stop() }
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        ui.inspector.show([])
        didClose?()
    }
    func focus() {
        if visit.overview { window?.makeFirstResponder(pane.overview) }
        else { browser.focus() }
    }

    func openURL(_ url: URL) {
        guard url.isFileURL else { navigate(url); return }
        if url.mayBlockOnAccess {
            let destination = pane
            let token = destination.generation
            let request = UUID()
            destination.openRequest = request
            DispatchQueue.global(qos: .userInitiated).async { [weak self, weak destination] in
                let archive = ArchiveLocation.resolve(url.path)
                let result = archive == nil ? Result { try Files.item(url) } : nil
                DispatchQueue.main.async { [weak self, weak destination] in
                    guard let self, let destination, destination === pane, destination.generation == token,
                          destination.openRequest == request else { return }
                    destination.openRequest = nil
                    if let archive { navigate(archive); return }
                    guard let result else { return }
                    switch result {
                    case .success(let item):
                        if item.isFolder { navigate(URL(fileURLWithPath: url.path, isDirectory: true)) }
                        else { open(item) }
                    case .failure(let error): alert("Couldn’t open “" + url.lastPathComponent + "”", error.localizedDescription)
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self, weak destination] in
                guard let self, let destination, destination === pane, destination.generation == token,
                      destination.openRequest == request else { return }
                destination.openRequest = nil
                alert("This location didn’t respond", "Check the drive or sync app and try opening the path again.")
            }
            return
        }
        do { open(try Files.item(url)) }
        catch { alert("Couldn’t open “" + url.lastPathComponent + "”", error.localizedDescription) }
    }

    func open(_ item: FileItem) {
        if item.isFolder { navigate(item.url) }
        else if item.url.archive != nil {
            if !ui.inspecting || ui.inspector.details { togglePreview() }
            else { updateUI() }
        }
        else if ArchiveReader.supports(item.url) {
            remember(item.url)
            navigate(ArchiveLocation(source: item.url).url)
        }
        else if NSWorkspace.shared.open(item.url) { remember(item.url) }
        else { alert("Couldn’t open “" + item.name + "”", "Check the file permissions and its default application.") }
    }
    private func remember(_ url: URL) {
        guard url.isFileURL else { return }
        recent = [url] + recent.filter { $0.path != url.path }
    }
    func navigate(_ url: URL, selecting: [URL] = []) {
        if url.isFileURL, url != visit.folder { remember(url); HomeStore.record(url) }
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
        if let url = Locations.parent(visit.folder) {
            let item = visit.folder.archive.flatMap { $0.path.isEmpty ? $0.source : nil } ?? visit.folder
            navigate(url, selecting: [item])
        }
    }
    func refresh(allPanes: Bool = false) {
        sidebar.refresh(hidden: hidden)
        for p in (allPanes ? visiblePanes : [pane]) { load(p, preserving: true) }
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
        if tabs.count > 1 || ui.split { rememberClosedTab(tabs[i]) }
        if tabs.count == 1 && ui.split {
            let closing = pane
            activate(ui.other)
            toggleSplit()
            closing.hasRendered = false
            return
        }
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
        startSearch()
    }
    func clearSearch() {
        if visit.searching {
            if let last = tab.back.last, last.folder == visit.folder && !last.searching { back() }
            else { navigate(visit.folder) }
        } else { nav.search.stringValue = ""; focus() }
    }
    func controlTextDidBeginEditing(_ obj: Notification) { nav.searchPanel.border = Palette.accent }
    func controlTextDidEndEditing(_ obj: Notification) { nav.searchPanel.border = ExplorerTheme.isGlass ? nil : Palette.border }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if command == #selector(NSResponder.cancelOperation(_:)) { clearSearch(); return true }
        return false
    }

    func syncChrome() {
        ui.strip.tabs = tabs
        ui.strip.index = index
        ui.strip.rebuild()
        nav.address.location = visit.folder
        nav.back.isEnabled = !tab.back.isEmpty
        nav.next.isEnabled = !tab.forward.isEmpty
        nav.up.isEnabled = visit.searching || Locations.parent(visit.folder) != nil
        updateSearchOptions()
        nav.search.stringValue = visit.query
        window?.title = visit.title + " – File Explorer"
        sidebar.select(visit.folder.archive?.source.deletingLastPathComponent() ?? visit.folder)
    }

    func render(_ target: ExplorerPane? = nil) {
        let p = target ?? pane
        let visit = p.visit, browser = p.browser, tab = p.tab
        p.switching = true
        p.hasRendered = true
        if p === pane { renameEditor?.cancel(); syncChrome() }
        p.overview.isHidden = !visit.overview
        browser.isHidden = visit.overview
        if p === pane && visit.overview && ui.inspecting { ui.inspecting = false; ui.layoutSubtreeIfNeeded() }
        browser.currentFolder = visit.folder.isFileURL && !visit.searching ? visit.folder : nil
        browser.configure(for: visit, tab: tab)
        p.switching = false
        if p === pane { focus() }
        let watched = visit.folder.archive?.source ?? (visit.folder.isFileURL && !visit.searching ? visit.folder : nil)
        p.watcher.watch(watched) { [weak self, weak p] in
            guard let self, let p, !busy else { return }
            load(p, preserving: true)
            sidebar.refresh(hidden: hidden)
        }
        load(p)
    }

    func updateOverview() {
        for p in visiblePanes where p.visit.overview {
            p.overview.display(p.visit.folder, pins: sidebar.pinned, recent: recent)
        }
        updateUI()
    }

    private enum Loaded {
        case listing([FileItem])
        case archiveFile(URL, parent: URL)
    }

    func load(_ p: ExplorerPane, preserving: Bool = false) {
        p.openRequest = nil
        p.job?.cancel()
        p.generation = UUID()
        p.loadError = nil
        p.setMessage(nil)
        if p.visit.overview {
            p.loading = false
            updateOverview()
            return
        }
        p.loading = true
        p.stage = p.visit.inArchive ? "Reading archive" : p.visit.searching ? "Searching Spotlight" : "Loading folder"
        if !preserving { p.setMessage(p.stage + "…") }
        updateUI()
        let request = p.generation, target = p.visit, hidden = self.hidden, limit = searchLimit
        let showProgress = !preserving || p.browser.items.isEmpty
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak p, weak operation] in
            guard let operation, !operation.isCancelled else { return }
            let result = Result { () -> Loaded in
                if let archive = target.folder.archive {
                    // A path typed in the address bar can end in a file. Resolve it
                    // on this worker so a large archive never blocks text entry.
                    if !archive.path.isEmpty, let entry = try archive.reader().member(at: archive.path), !entry.isFolder {
                        return .archiveFile(archive.item(entry).url, parent: archive.parent)
                    }
                    return .listing(try archive.items(hidden: hidden, query: target.query, limit: limit))
                }
                if target.searching {
                    let results = try IndexedSearch.run(target.scope, query: target.query, hidden: hidden, limit: limit, area: target.searchArea,
                        status: { stage in
                            DispatchQueue.main.async { [weak self, weak p] in
                                guard let self, let p, p.generation == request else { return }
                                p.stage = stage.rawValue
                                if !p.message.isHidden { p.setMessage(p.stage + "…") }
                                updateUI()
                            }
                        },
                        progress: { matches in
                            guard showProgress else { return }
                            DispatchQueue.main.async { [weak self, weak p] in
                                guard let self, let p, p.generation == request, !operation.isCancelled else { return }
                                p.setMessage(nil)
                                p.switching = true
                                p.browser.display(matches, search: true, selecting: p.visit.selection, preserveScroll: true)
                                p.switching = false
                                updateUI()
                            }
                        }, cancelled: { operation.isCancelled })
                    return .listing(results)
                }
                return .listing(try Files.list(target.folder, hidden: hidden))
            }
            DispatchQueue.main.async { [weak self, weak p] in
                guard let self, let p, p.generation == request, !operation.isCancelled else { return }
                p.loading = false
                p.job = nil
                do {
                    switch try result.get() {
                    case .archiveFile(let url, let parent):
                        p.tab.current = Visit(folder: parent, selection: [url])
                        if p === pane && (!ui.inspecting || ui.inspector.details) { togglePreview() }
                        render(p)
                        return
                    case .listing(let files):
                        p.browser.display(files, search: target.searching, selecting: p.visit.selection, preserveScroll: preserving || target.searching)
                        let empty = target.inArchive && target.query.lowercased().hasPrefix("content:")
                            ? "Search by name inside archives. Extract files to search their contents."
                            : (target.searching ? "No items match your search." : CloudStatus.emptyMessage(for: target.folder))
                        p.setMessage(files.isEmpty ? empty : nil)
                    }
                } catch {
                    p.loadError = error.localizedDescription
                    p.browser.display([], search: target.searching, selecting: [])
                    p.setMessage("Couldn’t read “" + Locations.title(target.scope) + "”\n\n" + error.localizedDescription)
                }
                updateUI()
            }
        }
        p.job = operation
        if target.folder.mayBlockOnAccess {
            Self.volumeReaders.addOperation(operation)
            guard !target.searching else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak p] in
                guard let p, p.generation == request, p.loading else { return }
                if let provider = CloudStatus.Provider.at(target.folder) {
                    p.setMessage("Waiting for " + provider.rawValue + "…\n\nCheck the sync app. Press Esc to stop waiting.")
                } else {
                    p.setMessage("Waiting for the drive…\n\nCheck for a macOS access prompt. Press Esc to stop waiting.")
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self, weak p] in
                guard let p, p.generation == request else { return }
                self?.stopWaiting(for: p, timedOut: true)
            }
        } else { Self.workers.addOperation(operation) }
    }

    func stopWaiting(for p: ExplorerPane, timedOut: Bool) {
        guard p.loading, p.visit.folder.mayBlockOnAccess, !p.visit.searching else { return }
        p.job?.cancel()
        p.job = nil
        p.generation = UUID()
        p.loading = false
        let cloud = CloudStatus.Provider.at(p.visit.folder)
        let name = cloud?.rawValue ?? "the drive"
        let summary = timedOut ? (cloud?.rawValue ?? "The drive") + " didn’t respond in time." : "Stopped waiting for " + name + "."
        p.loadError = summary
        p.switching = true
        p.browser.display([], search: false, selecting: [])
        p.switching = false
        let hint = cloud == nil ? "Check the connection and macOS volume permissions" : "Check your sync app and account"
        p.setMessage(summary + "\n\n" + hint + ", then press F5 or Refresh.")
        updateUI()
    }

    func selectionChanged(in p: ExplorerPane) {
        guard !p.switching else { return }
        p.tab.current.selection = p.browser.selected.map(\.url)
        p.tab.sortKey = p.browser.sortKey
        p.tab.ascending = p.browser.ascending
        updateUI()
    }

    func updateUI() {
        let items = selected
        let folder = !visit.overview
        let canAct = !items.isEmpty && !busy && !visit.inArchive
        let loading = pane.loading
        tools.split.active = ui.split
        tools.undo.isEnabled = history.canUndo && !busy
        tools.redo.isEnabled = history.canRedo && !busy
        tools.undo.toolTip = history.undoTitle + "  ⌘Z"
        tools.redo.toolTip = history.redoTitle + "  ⇧⌘Z"
        tools.undo.setAccessibilityLabel(history.undoTitle)
        tools.redo.setAccessibilityLabel(history.redoTitle)
        tools.showsExtraction = selectedArchive != nil
        tools.extract.isEnabled = !busy && pane.loadError == nil
        if ui.split {
            pane.header.show(pane, active: true, other: ui.other, busy: !canEnqueue || (busy && pane.visit.inArchive))
            ui.other.header.show(ui.other, active: false, other: pane, busy: !canEnqueue || (busy && ui.other.visit.inArchive))
        }
        tools.new.isEnabled = writableLocation
        tools.cut.isEnabled = !items.isEmpty && !visit.inArchive && canEnqueue
        tools.copy.isEnabled = tools.cut.isEnabled
        tools.rename.isEnabled = canAct
        tools.trash.isEnabled = canAct
        tools.share.isEnabled = canAct
        tools.paste.isEnabled = canPasteHere && FileClipboard.canPaste
        tools.sort.isEnabled = folder
        tools.preview.isEnabled = folder
        FileShelf.shared.update()
        tools.preview.active = ui.inspecting && !ui.inspector.details
        ui.inspector.show(items)
        let bar = ui.status
        bar.list.isEnabled = folder
        bar.grid.isEnabled = folder
        bar.list.active = folder && !browser.grid
        bar.grid.active = folder && browser.viewMode == .icons
        if busy || loading { bar.progress.startAnimation(nil) } else { bar.progress.stopAnimation(nil) }
        var text: String
        if busy { text = operationStatus }
        else if loading { text = pane.stage + "…" + (visit.searching ? "    |    \(browser.items.count) found    |    Esc to cancel" : "") }
        else if pane.loadError != nil { text = "Folder unavailable" }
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
        if visit.inArchive { text += "    |    Read-only archive" }
        bar.status.stringValue = text
    }
}
