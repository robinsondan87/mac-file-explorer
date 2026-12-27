import AppKit

/// Appearance is app-wide. Navigation, open tabs and file history live in the
/// existing window controllers and never need to be recreated for a theme change.
@MainActor
enum ExplorerTheme: String, CaseIterable {
    case windows, liquidGlass

    static let preferenceKey = "explorerTheme"
    static let didChange = Notification.Name("Explorer.themeChanged")
    static private(set) var current = UserDefaults.standard.string(forKey: preferenceKey)
        .flatMap(Self.init(rawValue:)) ?? .windows
    static var isGlass: Bool { current == .liquidGlass }
    static var usesSolidMaterials: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ||
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    static func select(_ theme: ExplorerTheme) {
        UserDefaults.standard.set(theme.rawValue, forKey: preferenceKey)
        guard current != theme else { return }
        current = theme
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static func menu() -> NSMenu {
        let menu = ThemeMenu(title: "Theme")
        menu.configure()
        return menu
    }

    static func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "paintpalette", accessibilityDescription: nil)
        item.submenu = menu()
        return item
    }
}

private final class ThemeMenu: NSMenu {
    @MainActor func configure() {
        autoenablesItems = false
        for theme in ExplorerTheme.allCases {
            let windows = theme == .windows
            addItem(ActionItem(windows ? "Windows" : "Apple Liquid Glass",
                               icon: windows ? "rectangle.split.3x1" : "drop") {
                ExplorerTheme.select(theme)
            })
        }
        updateSelection()
        NotificationCenter.default.addObserver(self, selector: #selector(updateSelection),
                                               name: ExplorerTheme.didChange, object: nil)
    }
    @MainActor @objc private func updateSelection() {
        for (item, theme) in zip(items, ExplorerTheme.allCases) {
            item.state = theme == ExplorerTheme.current ? .on : .off
        }
    }
}

/// Draw grouped material below the existing controls. Keeping the controls in
/// place preserves the field editor, key loop, hover tracking and drop targets.
final class GlassBackdrop: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    private var plates: [NSView] = []
    private var group: NSView?
    private var host: NSView?
    private var opaquePlates = false

    func position(in parent: NSView, regions: [NSRect], radius: CGFloat = 18, below sibling: NSView? = nil) {
        guard ExplorerTheme.isGlass, !regions.isEmpty else {
            removeFromSuperview()
            return
        }
        if superview !== parent { parent.addSubview(self, positioned: .below, relativeTo: sibling) }
        frame = parent.bounds
        let opaque = ExplorerTheme.usesSolidMaterials
        if opaque != opaquePlates || group == nil {
            opaquePlates = opaque
            group?.removeFromSuperview()
            plates = []
            let content = Panel(frame: bounds)
            content.autoresizingMask = [.width, .height]
            host = content
            #if compiler(>=6.2)
            if #available(macOS 26.0, *), !opaque {
                let container = NSGlassEffectContainerView(frame: bounds)
                container.contentView = content
                container.spacing = 0
                group = container
            } else { group = content }
            #else
            group = content
            #endif
            if let group {
                group.autoresizingMask = [.width, .height]
                addSubview(group)
            }
        }
        while plates.count > regions.count { plates.removeLast().removeFromSuperview() }
        while plates.count < regions.count {
            let plate = makePlate(radius: radius)
            plates.append(plate)
            host?.addSubview(plate)
        }
        for (plate, region) in zip(plates, regions) { plate.frame = region }
    }

    private func makePlate(radius: CGFloat) -> NSView {
        if opaquePlates {
            let solid = Panel(.controlBackgroundColor)
            solid.radius = radius
            solid.border = .secondaryLabelColor
            return solid
        }
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: .zero)
            glass.style = .regular
            glass.cornerRadius = radius
            glass.contentView = NSView(frame: .zero)
            return glass
        }
        #endif
        let material = NSVisualEffectView()
        material.blendingMode = .withinWindow
        material.material = .popover
        material.wantsLayer = true
        material.layer?.cornerRadius = radius
        material.layer?.masksToBounds = true
        material.layer?.borderWidth = 0.75
        material.layer?.borderColor = NSColor.gray.withAlphaComponent(0.28).cgColor
        return material
    }
}
