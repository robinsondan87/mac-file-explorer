import AppKit

extension ExplorerController {
    var pane: ExplorerPane { ui.active }
    var allBrowsers: [FileBrowser] { ui.panes.map(\.browser) }
    var visiblePanes: [ExplorerPane] { ui.split ? ui.panes : [pane] }

    func setUpPane(_ p: ExplorerPane) {
        let browser = p.browser
        browser.compact = UserDefaults.standard.bool(forKey: "compact")
        p.overview.onOpen = { [weak self, weak p] url in
            self?.activate(p)
            self?.openURL(url)
        }
        p.overview.onNewTab = { [weak self, weak p] url in self?.activate(p); self?.newTab(url) }
        p.overview.isPinned = { [weak self] url in self?.sidebar.isPinned(url) ?? false }
        p.overview.onPin = { [weak self] url in self?.sidebar.togglePin(url) }
        p.overview.onClear = { [weak self] in self?.recent = [] }
        p.overview.onForget = { [weak self] url in self?.recent.removeAll { $0 == url } }
        browser.onSelection = { [weak self, weak p] in
            if let p { self?.selectionChanged(in: p) }
        }
        browser.onOpen = { [weak self, weak p] item in self?.activate(p); self?.open(item) }
        browser.canDrop = { [weak self, weak p] folder in
            guard let self, canEnqueue, let p, !p.visit.inArchive, p.loadError == nil else { return false }
            return folder?.isFileURL ?? (p.visit.folder.isFileURL && !p.visit.searching)
        }
        browser.onDrop = { [weak self, weak p] urls, folder, move in
            guard let self, let p else { return }
            activate(p)
            transfer(urls, to: folder ?? p.visit.folder, move: move)
        }
        browser.makeMenu = { [weak self, weak p] in
            self?.activate(p)
            return self?.contextMenu() ?? NSMenu()
        }
        p.header.path.handler = { [weak self, weak p] in self?.activate(p); self?.nav.address.edit() }
        p.header.up.handler = { [weak self, weak p] in self?.activate(p); self?.up() }
        p.header.close.handler = { [weak self, weak p] in
            guard let self, let p else { return }
            if p === pane { activate(ui.other) }
            toggleSplit()
        }
        p.header.copyAcross.handler = { [weak self, weak p] in self?.activate(p); self?.sendAcross(move: false) }
        p.header.moveAcross.handler = { [weak self, weak p] in self?.activate(p); self?.sendAcross(move: true) }
    }

    func activate(_ target: ExplorerPane?) {
        guard let target, ui.split, target !== pane else { return }
        renameEditor?.cancel()
        ui.rightActive = target === ui.rightPane
        syncChrome()
        focus()
        updateUI()
    }

    func toggleSplit() {
        ui.split.toggle()
        ui.strip.rebuild()
        if ui.split {
            let other = ui.other
            if !other.hasRendered {
                let destination = selected.count == 1 && selected[0].isFolder ? selected[0].url :
                    (visit.folder.isFileURL ? visit.folder : Locations.user)
                other.index = 0
                other.tabs = [ExplorerTab(destination, grid: tab.grid)]
                other.tab.iconSize = tab.iconSize
                other.tab.viewMode = tab.viewMode
            }
            ui.layoutSubtreeIfNeeded()
            render(other)
        } else {
            ui.other.stop()
            ui.layoutSubtreeIfNeeded()
        }
        focus()
        updateUI()
    }

    func openOpposite(_ url: URL) {
        if !ui.split { toggleSplit() }
        activate(ui.other)
        navigate(url)
    }

    func sendAcross(move: Bool) {
        guard ui.split, canEnqueue, !selected.isEmpty else { return }
        let destination = ui.other.visit
        guard destination.folder.isFileURL, !destination.searching, ui.other.loadError == nil,
              !(ui.other.loading && destination.folder.onExternalVolume) else { return }
        if visit.inArchive {
            if !move && !busy { extractSelected(to: destination.folder) }
        } else {
            transfer(selected.map(\.url), to: destination.folder, move: move)
        }
    }
}
