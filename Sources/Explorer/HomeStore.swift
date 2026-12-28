import AppKit

/// Only explicitly starred files and the last 200 folder visits are retained.
/// Frequency uses a sliding window so an old project eventually falls away.
enum HomeStore {
    static let changed = Notification.Name("Explorer.homeChanged")
    private static let filesKey = "Explorer.favouriteFiles"
    private static let visitsKey = "Explorer.frequentFolders"
    private static let startupKey = "Explorer.startup"

    static func favourites(_ defaults: UserDefaults = .standard) -> [URL] {
        (defaults.stringArray(forKey: filesKey) ?? []).map { URL(fileURLWithPath: $0, isDirectory: false) }
    }

    static func toggle(_ file: URL, defaults: UserDefaults = .standard) {
        guard file.isFileURL, file.path != "/" else { return }
        var paths = favourites(defaults).map(\.path)
        if paths.contains(file.path) { paths.removeAll { $0 == file.path } }
        else { paths.insert(file.path, at: 0) }
        defaults.set(paths, forKey: filesKey)
        NotificationCenter.default.post(name: changed, object: defaults)
    }

    static func record(_ folder: URL, defaults: UserDefaults = .standard) {
        guard folder.isFileURL else { return }
        var paths = defaults.stringArray(forKey: visitsKey) ?? []
        paths.insert(folder.path, at: 0)
        defaults.set(Array(paths.prefix(200)), forKey: visitsKey)
        NotificationCenter.default.post(name: changed, object: defaults)
    }

    static func frequent(excluding pins: [URL], defaults: UserDefaults = .standard) -> [URL] {
        let paths = defaults.stringArray(forKey: visitsKey) ?? []
        let pinned = Set(pins.map(\.path))
        let visits = Dictionary(grouping: paths.indices, by: { paths[$0] })
        return visits.keys.filter { !pinned.contains($0) && visits[$0]!.count > 1 }
            .sorted {
                let a = visits[$0]!, b = visits[$1]!
                return a.count == b.count ? a[0] < b[0] : a.count > b.count
            }
            .prefix(6).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static func clearFrequency(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: visitsKey)
        NotificationCenter.default.post(name: changed, object: defaults)
    }

    static func startup(_ defaults: UserDefaults = .standard) -> URL {
        guard let raw = defaults.string(forKey: startupKey),
              let url = URL(string: raw), url == Locations.computer || (url.isFileURL && url.hasDirectoryPath)
        else { return Locations.home }
        return url
    }

    static func setStartup(_ url: URL, defaults: UserDefaults = .standard) {
        guard url == Locations.home || url == Locations.computer || (url.isFileURL && url.hasDirectoryPath) else { return }
        defaults.set(url.absoluteString, forKey: startupKey)
    }

    static func relocate(defaults: UserDefaults = .standard, using next: (URL) -> URL) {
        var modified = false
        for key in [filesKey, visitsKey] {
            guard let paths = defaults.stringArray(forKey: key) else { continue }
            var moved = paths.map { next(URL(fileURLWithPath: $0, isDirectory: key == visitsKey)).path }
            guard moved != paths else { continue }
            if key == filesKey {
                var known = Set<String>()
                moved = moved.filter { known.insert($0).inserted }
            }
            defaults.set(moved, forKey: key)
            modified = true
        }
        let folder = startup(defaults)
        if folder.isFileURL {
            let moved = next(folder)
            if folder.path != moved.path {
                setStartup(URL(fileURLWithPath: moved.path, isDirectory: true), defaults: defaults)
            }
        }
        let sources = GalleryLibrary.folders(defaults)
        let moved = sources.map(next)
        if sources != moved { GalleryLibrary.setFolders(moved, defaults: defaults) }
        if modified { NotificationCenter.default.post(name: changed, object: defaults) }
    }

    @MainActor static func favouriteItem(_ url: URL) -> NSMenuItem {
        let saved = favourites().contains { $0.path == url.path }
        return ActionItem(saved ? "Remove from Favourites" : "Add to Favourites",
                          icon: saved ? "star.slash" : "star") { toggle(url) }
    }

    @MainActor static func startupMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Open New Windows In", action: nil, keyEquivalent: "")
        let menu = StartupMenu(title: item.title)
        menu.delegate = menu
        menu.menuNeedsUpdate(menu)
        item.submenu = menu
        return item
    }
}

private final class StartupMenu: NSMenu, NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        removeAllItems()
        autoenablesItems = false
        let current = HomeStore.startup()
        let places = [Locations.home, Locations.computer] + ["Documents", "Downloads"].map {
            Locations.user.appendingPathComponent($0, isDirectory: true)
        }
        for location in places {
            addItem(ActionItem(Locations.title(location), checked: current == location) {
                HomeStore.setStartup(location)
            })
        }
        if !places.contains(current) {
            addItem(ActionItem((current.path as NSString).abbreviatingWithTildeInPath, checked: true) {})
        }
        addItem(.separator())
        addItem(ActionItem("Choose Folder…") {
            let picker = NSOpenPanel()
            picker.canChooseDirectories = true
            picker.canChooseFiles = false
            picker.prompt = "Use Folder"
            picker.message = "New windows open here. Restored tabs keep their own folders."
            if picker.runModal() == .OK, let folder = picker.url {
                HomeStore.setStartup(URL(fileURLWithPath: folder.path, isDirectory: true))
            }
        })
    }
}
