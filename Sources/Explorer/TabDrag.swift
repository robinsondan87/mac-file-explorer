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
