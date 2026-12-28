import AppKit

/// Only navigation and presentation state survives a restart. Pending writes,
/// the cut clipboard and undo points must never be replayed on launch.
struct SavedWindow: Codable {
    struct Tab: Codable {
        let visit: Visit
        let mode: FileViewMode?
        let grid: Bool
        let iconSize: Int
        let preferences: FolderViewSettings?

        init(_ tab: ExplorerTab) {
            var current = tab.current
            current.selection = Array(current.selection.prefix(100))
            visit = current
            mode = tab.viewMode
            grid = tab.grid
            iconSize = tab.iconSize
            preferences = tab.folderViews[FolderViewSettings.key(for: current)]
        }

        func makeTab() -> ExplorerTab {
            let location = visit.folder
            guard location.isFileURL || location == Locations.home || location == Locations.computer ||
                    location.archive != nil else { return ExplorerTab(Locations.home) }
            let tab = ExplorerTab(location, grid: grid)
            tab.viewMode = mode
            tab.current = visit
            if [32, 48, 74, 128].contains(iconSize) { tab.iconSize = iconSize }
            if let preferences { tab.folderViews[FolderViewSettings.key(for: visit)] = preferences }
            return tab
        }
    }

    struct Pane: Codable {
        let tabs: [Tab]
        let index: Int

        @MainActor init(_ pane: ExplorerPane) {
            tabs = pane.tabs.map(Tab.init)
            index = pane.index
        }

        @MainActor func restore(_ pane: ExplorerPane) {
            pane.tabs = tabs.isEmpty ? [ExplorerTab(Locations.home)] : tabs.map { $0.makeTab() }
            pane.index = min(max(0, index), pane.tabs.count - 1)
            pane.hasRendered = true
        }
    }

    let left: Pane?
    let right: Pane?
    let rightActive: Bool
    let split: Bool
    let fraction: CGFloat
    let preview: Bool
    let details: Bool?
    let sidebar: Bool
    let sidebarWidth: CGFloat
    let previewWidth: CGFloat
    let frame: String?

    @MainActor init(_ controller: ExplorerController) {
        let ui = controller.ui
        left = ui.leftPane.hasRendered ? Pane(ui.leftPane) : nil
        right = ui.rightPane.hasRendered ? Pane(ui.rightPane) : nil
        rightActive = ui.rightActive
        split = ui.split
        fraction = ui.fraction
        sidebar = ui.showSidebar
        preview = ui.inspecting
        details = ui.inspector.details
        sidebarWidth = ui.sidebarWidth
        previewWidth = ui.inspectorWidth
        frame = controller.window?.frameDescriptor
    }

    @MainActor func restore(_ controller: ExplorerController) {
        let ui = controller.ui
        if let frame { controller.window?.setFrame(from: frame) }
        left?.restore(ui.leftPane)
        right?.restore(ui.rightPane)
        ui.rightActive = rightActive && right != nil
        ui.split = split && left != nil && right != nil
        ui.fraction = min(0.78, max(0.22, fraction))
        ui.showSidebar = sidebar
        ui.inspector.details = details ?? false
        ui.inspecting = preview && !controller.visit.overview
        ui.sidebarWidth = max(164, min(440, sidebarWidth))
        ui.inspectorWidth = max(205, min(800, previewWidth))
        ui.layoutSubtreeIfNeeded()
        if ui.split { controller.render(ui.other) }
        controller.render()
    }
}

enum SessionStore {
    static let enabledKey = "reopenWindows"
    static let dataKey = "savedWorkspace"
    static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        (defaults.object(forKey: enabledKey) as? Bool) ?? true
    }
    static func enable(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: enabledKey)
        if !enabled { defaults.removeObject(forKey: dataKey) }
    }
    static func save(_ windows: [SavedWindow], defaults: UserDefaults = .standard) {
        guard isEnabled(defaults), !windows.isEmpty,
              let data = try? PropertyListEncoder().encode(windows) else {
            defaults.removeObject(forKey: dataKey)
            return
        }
        defaults.set(data, forKey: dataKey)
    }
    static func read(_ defaults: UserDefaults = .standard) -> [SavedWindow] {
        guard isEnabled(defaults), let data = defaults.data(forKey: dataKey) else { return [] }
        return (try? PropertyListDecoder().decode([SavedWindow].self, from: data)) ?? []
    }
}
