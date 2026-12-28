import AppKit

/// Only a live in-process source is accepted. No paths, bookmarks or tab
/// contents are written to the drag pasteboard.
@MainActor protocol ExplorerTabSource: AnyObject {
    var origin: ExplorerController? { get }
    var draggedTab: ExplorerTab? { get }
}

extension NSPasteboard.PasteboardType {
    static let explorerTab = Self("io.github.robinsondan87.MacFileExplorer.tab")
}

extension ExplorerController {
    @discardableResult
    func moveTab(_ moving: ExplorerTab, from origin: ExplorerController, to target: ExplorerPane, before slot: Int) -> Bool {
        guard !origin.busy, !busy, visiblePanes.contains(where: { $0 === target }),
              let source = origin.visiblePanes.first(where: { p in p.tabs.contains { $0 === moving } }),
              let old = source.tabs.firstIndex(where: { $0 === moving }),
              (0...target.tabs.count).contains(slot) else { return false }
        origin.renameEditor?.cancel()
        renameEditor?.cancel()
        if source === target {
            target.tabs.remove(at: old)
            let new = slot > old ? slot - 1 : slot
            target.tabs.insert(moving, at: new)
            target.index = new
        } else {
            let active = source.tab
            source.tabs.remove(at: old)
            if source.tabs.isEmpty {
                // Keep both sides available when moving the last tab out of a pane.
                source.tabs = [ExplorerTab(Locations.home)]
            }
            source.index = source.tabs.firstIndex(where: { $0 === active }) ?? min(old, source.tabs.count - 1)
            origin.render(source)
            target.tabs.insert(moving, at: slot)
            target.index = slot
        }
        if target !== pane { ui.rightActive = target === ui.rightPane }
        render(target)
        updateUI()
        window?.makeKeyAndOrderFront(nil)
        return true
    }

    func transferTabToOtherPane(_ moving: ExplorerTab) {
        guard ui.split else { return }
        moveTab(moving, from: self, to: ui.other, before: ui.other.tabs.count)
    }
}

extension ExplorerPane {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let drag = sender.draggingSource as? ExplorerTabSource, drag.origin?.busy == false,
              (window?.windowController as? ExplorerController)?.busy == false else { return [] }
        border = Palette.accent
        return .move
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { border = nil }
    override func draggingEnded(_ sender: NSDraggingInfo) { border = nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { border = nil }
        guard let drag = sender.draggingSource as? ExplorerTabSource,
              let source = drag.origin, let moving = drag.draggedTab,
              let owner = window?.windowController as? ExplorerController else { return false }
        return owner.moveTab(moving, from: source, to: self, before: tabs.count)
    }
}

extension ExplorerController {
    func rememberClosedTab(_ tab: ExplorerTab) {
        closedTabs.append(tab)
        if closedTabs.count > 25 { closedTabs.removeFirst() }
    }

    func reopenClosedTab() {
        guard let restored = closedTabs.popLast() else { NSSound.beep(); return }
        tabs.append(restored)
        chooseTab(tabs.count - 1)
    }

    func duplicateTab(_ i: Int) {
        guard tabs.indices.contains(i) else { return }
        let old = tabs[i]
        let copy = ExplorerTab(old.current.folder, grid: old.grid)
        // Copy the visits so a search keeps its scope and Back works independently.
        let route = old.back + [old.current] + old.forward.reversed()
        copy.current = route[0]
        for visit in route.dropFirst() { copy.go(visit) }
        for _ in old.forward { copy.previous() }
        copy.folderViews = old.folderViews
        copy.viewMode = old.viewMode
        copy.iconSize = old.iconSize
        copy.sortKey = old.sortKey
        copy.ascending = old.ascending
        tabs.insert(copy, at: i + 1)
        chooseTab(i + 1)
    }

    func detachTab(_ moving: ExplorerTab, near point: NSPoint? = nil) {
        guard !busy, tabs.contains(where: { $0 === moving }), let app = NSApp.delegate as? ExplorerApp else { return }
        if tabs.count == 1 && !ui.split {
            if let point { window?.setFrameTopLeftPoint(point) }
            return
        }
        let target = app.newWindow(Locations.home)
        guard target.receiveDetachedTab(moving, from: self) else {
            target.window?.performClose(nil)
            return
        }
        if let point, let window = target.window {
            window.setFrameTopLeftPoint(NSPoint(x: point.x - 160, y: point.y + 18))
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) {
                window.setFrame(window.constrainFrameRect(window.frame, to: screen), display: true)
            }
        }
    }

    /// Replace only the initial blank tab. Existing windows use moveTab
    /// directly and must never have a tab silently removed.
    @discardableResult
    func receiveDetachedTab(_ moving: ExplorerTab, from source: ExplorerController) -> Bool {
        guard source !== self, tabs.count == 1, visit.folder == Locations.home, !visit.searching else { return false }
        let placeholder = tab
        guard moveTab(moving, from: source, to: pane, before: 0) else { return false }
        tabs.removeAll { $0 === placeholder }
        syncChrome()
        return true
    }
}
