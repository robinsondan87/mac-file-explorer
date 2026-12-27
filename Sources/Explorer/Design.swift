import AppKit
import UniformTypeIdentifiers

extension NSColor {
    convenience init(hex: Int) {
        self.init(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                  blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    static func pair(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            NSColor(hex: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        }
    }
}

enum Palette {
    static let surface = NSColor.pair(0xffffff, 0x202020)
    static let sidebar = NSColor.pair(0xfcfcfc, 0x232323)
    static let chrome = NSColor.pair(0xf4f6fa, 0x2a2b2e)
    static let tabStrip = NSColor.pair(0xe3e9f2, 0x18191c)
    static let line = NSColor.pair(0xe3e5e9, 0x393939)
    static let border = NSColor.pair(0xd6dae1, 0x494949)
    static let selection = NSColor.pair(0xdceeff, 0x23425f)
    static let hover = NSColor.pair(0xeff2f6, 0x343639)
    static let accent = NSColor.pair(0x096dc7, 0x65b9ff)
    static let muted = NSColor.pair(0x5b616a, 0xb6bdc7)
}

enum Icons {
    static func symbol(_ name: String, color: NSColor, size: CGFloat) -> NSImage {
        let source = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "doc", accessibilityDescription: nil)!
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            .applying(.init(paletteColors: [color]))
        let result = source.withSymbolConfiguration(config) ?? source
        result.isTemplate = false
        return result
    }

    private static let artwork: [String: (String, Int)] = [
        "Desktop": ("desktopcomputer", 0x2889dc), "Documents": ("doc.text", 0x4696e3),
        "Downloads": ("arrow.down.to.line.compact", 0x0aa684), "Pictures": ("photo", 0x2088d4),
        "Music": ("music.note", 0xe34669), "Movies": ("play.rectangle", 0x9054dd),
        "Applications": ("square.grid.2x2.fill", 0x267bdc), "Public": ("person.2.fill", 0x4a9dca),
        "Projects": ("chevron.left.forwardslash.chevron.right", 0x4657a8)
    ]
    @MainActor static func image(_ url: URL, size: CGFloat) -> NSImage {
        if let archive = url.archive {
            if archive.path.isEmpty { return symbol("doc.zipper", color: Palette.accent, size: size * 0.85) }
            if archive.folder { return folder(size) }
            let image = NSWorkspace.shared.icon(for: UTType(filenameExtension: url.pathExtension) ?? .data)
            image.size = NSSize(width: size, height: size)
            return image
        }
        if url == Locations.trash { return symbol("trash", color: .systemGray, size: size * 0.86) }
        if url == Locations.network { return symbol("network", color: .systemBlue, size: size * 0.86) }
        if ["smb", "https", "http"].contains(url.scheme ?? "") {
            return symbol("externaldrive.connected.to.line.below", color: Palette.accent, size: size * 0.9)
        }
        if url == Locations.home { return symbol("house.fill", color: .systemBlue, size: size * 0.87) }
        if url == Locations.computer { return symbol("desktopcomputer", color: .systemBlue, size: size * 0.85) }
        if url.path == "/" || url.deletingLastPathComponent().path == "/Volumes" {
            return symbol("externaldrive.fill", color: .systemGray, size: size * 0.9)
        }
        if url.onExternalVolume {
            return url.hasDirectoryPath ? folder(size) : NSWorkspace.shared.icon(for: UTType(filenameExtension: url.pathExtension) ?? .data)
        }
        if url.path == Locations.cloud?.path || url.deletingLastPathComponent().lastPathComponent == "CloudStorage" {
            return symbol("cloud.fill", color: .systemBlue, size: size * 0.86)
        }
        if url.path == Locations.user.path { return folder(size, badge: ("person.fill", 0x2e8de1)) }
        if url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            if (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) != true {
                let standard = url.deletingLastPathComponent().path == Locations.user.path || url.path == "/Applications"
                let detail = standard ? artwork[url.lastPathComponent] : nil
                if size <= 24, let (icon, color) = detail {
                    return symbol(icon, color: NSColor(hex: color), size: size * 0.87)
                }
                return folder(size, badge: detail)
            }
        }
        let icon: NSImage
        if !url.hasDirectoryPath, let type = UTType(filenameExtension: url.pathExtension), !type.conforms(to: .application) {
            icon = NSWorkspace.shared.icon(for: type)
        } else {
            icon = NSWorkspace.shared.icon(forFile: url.path)
        }
        icon.size = NSSize(width: size, height: size)
        return icon
    }

    // Draw at the destination scale so small table icons stay crisp on Retina displays.
    @MainActor static func folder(_ size: CGFloat, badge: (String, Int)? = nil) -> NSImage {
        if ExplorerTheme.isGlass {
            let image = NSWorkspace.shared.icon(for: .folder)
            image.size = NSSize(width: size, height: size)
            return image
        }
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { frame in
            let transform = NSAffineTransform()
            transform.scale(by: frame.width / 64)
            transform.concat()
            func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ c: Int) {
                NSColor(hex: c).setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r).fill()
            }
            box(2, 8, 60, 43, 5, 0xe89713)
            box(2, 40, 27, 16, 5, 0xf3a819)
            box(6, 19, 52, 29, 3, 0xfff5da)
            box(2, 7, 60, 35, 5, 0xeaa521)
            let front = NSBezierPath(roundedRect: NSRect(x: 2, y: 8, width: 60, height: 35), xRadius: 5, yRadius: 5)
            NSGradient(starting: NSColor(hex: 0xffc134), ending: NSColor(hex: 0xffe17b))!.draw(in: front, angle: 90)
            if let (icon, color) = badge {
                box(31, 3, 32, 31, 7, color)
                let symbol = symbol(icon, color: .white, size: 18)
                let scale = min(24 / symbol.size.width, 22 / symbol.size.height)
                let w = symbol.size.width * scale, h = symbol.size.height * scale
                symbol.draw(in: NSRect(x: 47 - w/2, y: 18 - h/2, width: w, height: h))
            }
            return true
        }
    }
}

class Panel: NSView {
    override var isFlipped: Bool { true }
    var fill: NSColor? { didSet { needsDisplay = true } }
    var border: NSColor? { didSet { needsDisplay = true } }
    var radius: CGFloat = 0
    convenience init(_ color: NSColor) {
        self.init(frame: .zero)
        fill = color
    }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        if let fill {
            fill.setFill()
            if radius > 0 { path.fill() } else { bounds.fill() }
        }
        if let border { border.setStroke(); path.stroke() }
    }
}

func label(_ text: String, _ size: CGFloat = 13, _ color: NSColor = .labelColor,
           _ weight: NSFont.Weight = .regular) -> NSTextField {
    let value = NSTextField(labelWithString: text)
    value.font = .systemFont(ofSize: size, weight: weight)
    value.textColor = color
    value.lineBreakMode = .byTruncatingTail
    return value
}

class ToolButton: NSButton {
    var handler: (() -> Void)?
    private var tracking: NSTrackingArea?
    var hovering = false { didSet { needsDisplay = true } }
    var active = false { didSet { needsDisplay = true } }
    var chevron = false
    var tint = NSColor.labelColor
    var fontSize: CGFloat = 13

    convenience init(_ text: String, icon: String? = nil, tip: String? = nil,
                     size: CGFloat = 15, menu: Bool = false, action: (() -> Void)? = nil) {
        self.init(frame: .zero)
        title = text
        clipsToBounds = true
        if let icon { image = Icons.symbol(icon, color: Palette.accent, size: size) }
        toolTip = tip ?? text
        setAccessibilityLabel(tip ?? text)
        chevron = menu
        isBordered = false
        focusRingType = .exterior
        self.action = #selector(clicked)
        self.target = self
        handler = action
    }
    @objc private func clicked() { handler?() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (active || hovering || isHighlighted) {
            (active || isHighlighted ? Palette.selection : Palette.hover).setFill()
            let radius: CGFloat = ExplorerTheme.isGlass ? bounds.height/2 : 5
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        var x: CGFloat = 9
        let color = isEnabled ? tint : NSColor.disabledControlTextColor
        if let image {
            let width = min(21, image.size.width), height = min(20, image.size.height)
            if title.isEmpty { x = (bounds.width - width) / 2 }
            image.draw(in: NSRect(x: x, y: (bounds.height-height)/2, width: width, height: height),
                from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.5, respectFlipped: true, hints: nil)
            x += width + 6
        }
        if !title.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: color]
            let text = title as NSString
            let h = text.size(withAttributes: attrs).height
            text.draw(at: NSPoint(x: x, y: (bounds.height-h)/2), withAttributes: attrs)
        }
        if chevron {
            let arrow = Icons.symbol("chevron.down", color: color, size: 9)
            arrow.draw(in: NSRect(x: bounds.width - 19, y: (bounds.height-arrow.size.height)/2,
                                   width: arrow.size.width, height: arrow.size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}

final class ActionItem: NSMenuItem {
    private var handler: () -> Void
    init(_ name: String, icon: String? = nil, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
         enabled: Bool = true, checked: Bool = false, action: @escaping () -> Void) {
        handler = action
        super.init(title: name, action: #selector(invoke), keyEquivalent: key)
        target = self
        keyEquivalentModifierMask = modifiers
        isEnabled = enabled
        state = checked ? .on : .off
        if let icon { image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func invoke() { handler() }
}

extension NSMenu {
    convenience init(_ items: [NSMenuItem]) {
        self.init()
        autoenablesItems = false
        for item in items { addItem(item) }
    }
    @MainActor func below(_ view: NSView) {
        Shortcuts.updateMenu(self)
        popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.height + 4 : -4), in: view)
    }
}
