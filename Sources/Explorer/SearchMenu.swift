import AppKit

/// Save the query and its original scope, never a list of result paths.
struct SavedSearch: Codable, Equatable {
    let name: String
    let folder: URL
    let area: SearchArea
    let query: String

    var visit: Visit { Visit(folder: folder, query: query, area: area) }
    private static let key = "Explorer.savedSearches"

    static func read(_ store: UserDefaults = .standard) -> [SavedSearch] {
        guard let data = store.data(forKey: key),
              let list = try? PropertyListDecoder().decode([SavedSearch].self, from: data) else { return [] }
        return list.filter { item in
            let folder = item.folder
            return !item.name.isEmpty && !item.query.isEmpty &&
                (folder.isFileURL || folder == Locations.home || folder == Locations.computer || folder.archive != nil)
        }
    }

    func save(_ store: UserDefaults = .standard) {
        let list = [self] + Self.read(store).filter { $0.name.caseInsensitiveCompare(name) != .orderedSame }
        if let data = try? PropertyListEncoder().encode(list) { store.set(data, forKey: Self.key) }
    }

    func remove(_ store: UserDefaults = .standard) {
        let list = Self.read(store).filter { $0 != self }
        if list.isEmpty { store.removeObject(forKey: Self.key) }
        else if let data = try? PropertyListEncoder().encode(list) { store.set(data, forKey: Self.key) }
    }
}

extension ExplorerController {
    func startSearch() {
        let query = nav.search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { clearSearch(); return }
        guard SearchFilter(query) != nil else {
            alert("Check the search terms", "Try kind:picture, tag:Red, ext:pdf size:>1MB or datemodified:this week.")
            find()
            return
        }
        tab.go(Visit(folder: visit.folder, query: query, area: visit.searchArea))
        render()
    }

    func updateSearchOptions() {
        let label: String
        switch visit.searchArea {
        case .mac: label = "This Mac"
        case .recursive: label = Locations.title(visit.scope)
        case .folder: label = Locations.title(visit.scope) + " only"
        }
        let field = nav.search
        field.placeholderAttributedString = NSAttributedString(string: "Search " + label,
            attributes: [.foregroundColor: Palette.muted, .font: NSFont.systemFont(ofSize: 13)])
        field.toolTip = visit.inArchive ? "Search names and file types in this archive" :
            "Search " + label + ". Use the magnifying glass to change scope or save a search. Try kind:picture or tag:Red."
        field.setAccessibilityLabel("Search " + label + ". " + visit.searchArea.rawValue)
        field.searchMenuTemplate = searchOptionsMenu()
    }

    func showSearchOptions() {
        searchOptionsMenu().below(nav.search)
    }

    // NSSearchField copies its menu template. Give each copy a stable target
    // and a value payload rather than a closure targeting the original item.
    func searchOptionsMenu() -> NSMenu {
        let menu = NSMenu([])
        func item(_ title: String, action: Selector, value: Any) -> NSMenuItem {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = self
            entry.representedObject = value
            return entry
        }

        if !visit.inArchive {
            let location = Locations.title(visit.scope)
            for area in SearchArea.allCases {
                let title = area == .mac ? area.rawValue : area.rawValue + " · " + location
                let entry = item(title, action: #selector(changeSearchArea(_:)), value: area.rawValue)
                if area == visit.searchArea { entry.state = .on }
                menu.addItem(entry)
            }
            menu.addItem(.separator())
        }
        menu.addItem(item("Save Search…", action: #selector(saveSearch(_:)), value: ""))
        let saved = SavedSearch.read()
        if !saved.isEmpty {
            menu.addItem(.separator())
            let remove = NSMenu([])
            for search in saved {
                let entry = item(search.name, action: #selector(loadSearch(_:)), value: search)
                entry.toolTip = search.query + "\n" + (search.area == .mac ? "This Mac" : Locations.displayPath(search.visit.scope))
                menu.addItem(entry)
                remove.addItem(item(search.name, action: #selector(removeSearch(_:)), value: search))
            }
            menu.addItem(.separator())
            let holder = NSMenuItem(title: "Remove Saved Search", action: nil, keyEquivalent: "")
            holder.submenu = remove
            menu.addItem(holder)
        }
        return menu
    }

    @objc private func changeSearchArea(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String, let area = SearchArea(rawValue: value) else { return }
        let query = nav.search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            tab.go(Visit(folder: visit.folder, query: query, area: area))
            render()
        } else {
            if visit.searching { clearSearch() }
            tab.current.area = area
            updateSearchOptions()
            find()
        }
    }

    @objc private func saveSearch(_ sender: NSMenuItem) {
        let query = nav.search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, SearchFilter(query) != nil else {
            alert("Enter a search first", "Type a query in the search box, then choose Save Search.")
            find()
            return
        }
        let dialog = NSAlert()
        dialog.messageText = "Save Search"
        let path = visit.searchArea == .mac ? "" : "\n" + Locations.displayPath(visit.scope)
        dialog.informativeText = query + "\n" + visit.searchArea.rawValue + path
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        input.stringValue = query
        input.setAccessibilityLabel("Saved search name")
        dialog.accessoryView = input
        dialog.window.initialFirstResponder = input
        dialog.addButton(withTitle: "Save")
        dialog.addButton(withTitle: "Cancel")
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        let name = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { alert("Search not saved", "Enter a name for this search."); return }
        if SavedSearch.read().contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            let replace = NSAlert()
            replace.messageText = "Replace the saved search “" + name + "”?"
            replace.addButton(withTitle: "Replace")
            replace.addButton(withTitle: "Cancel")
            guard replace.runModal() == .alertFirstButtonReturn else { return }
        }
        SavedSearch(name: name, folder: visit.folder, area: visit.searchArea, query: query).save()
        refreshSearchMenus()
    }

    @objc private func loadSearch(_ sender: NSMenuItem) {
        guard let saved = sender.representedObject as? SavedSearch else { return }
        tab.go(saved.visit)
        render()
    }

    @objc private func removeSearch(_ sender: NSMenuItem) {
        guard let saved = sender.representedObject as? SavedSearch else { return }
        saved.remove()
        refreshSearchMenus()
    }

    private func refreshSearchMenus() {
        for window in NSApp.windows {
            guard let controller = window.windowController as? ExplorerController else { continue }
            controller.nav.search.searchMenuTemplate = controller.searchOptionsMenu()
        }
    }
}
