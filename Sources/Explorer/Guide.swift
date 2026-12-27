import AppKit

/// The same illustrated Markdown is shipped with the app and read on GitHub.
struct GuideChapter: Equatable {
    let title: String
    let lines: [String]

    static func parse(_ text: String) -> [GuideChapter] {
        var result = [GuideChapter]()
        var title = "", body = [String]()
        func save() {
            if !title.isEmpty { result.append(GuideChapter(title: title, lines: body)) }
        }
        for line in text.components(separatedBy: .newlines) {
            if line.hasPrefix("## ") {
                save()
                title = String(line.dropFirst(3))
                body = []
            } else if !line.isEmpty { body.append(line) }
        }
        save()
        return result
    }

    func matches(_ query: String) -> Bool {
        let text = ([title] + lines).joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { text.localizedStandardContains(String($0)) }
    }

    static func illustration(_ line: String) -> String? {
        guard line.hasPrefix("!["), let split = line.range(of: "]("), line.last == ")" else { return nil }
        let file = String(line[split.upperBound...].dropLast())
        return file.hasSuffix(".png") && file == (file as NSString).lastPathComponent ? file : nil
    }
}

final class GuideWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .shift, .option])
        if event.keyCode == 53 && flags.isEmpty { performClose(nil); return true }
        if flags == .command || flags == .control {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w": performClose(nil); return true
            case "f": (windowController as? GuideController)?.search(); return true
            case "c", "a", "x", "v":
                guard let field = firstResponder as? NSTextView else { return true }
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "a": field.selectAll(nil)
                case "c": field.copy(nil)
                case "v": if field.isEditable { field.paste(nil) }
                default: if field.isEditable { field.cut(nil) }
                }
                return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor final class GuideController: NSWindowController, NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate {
    static let shared = GuideController()
    let directory: URL
    private let chapters: [GuideChapter]
    private var results: [GuideChapter] = []
    private let topics = NSTableView()
    private let filter = NSSearchField()
    private let page = NSTextView()
    private let content = NSScrollView()
    private var previousWidth: CGFloat = 0

    init(directory override: URL? = nil) {
        let local = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("Documentation", isDirectory: true)
        let path = override ?? (Bundle.main.bundleURL.pathExtension == "app"
            ? Bundle.main.resourceURL?.appendingPathComponent("Guide", isDirectory: true) : nil) ?? local
        directory = path
        let text = try? String(contentsOf: path.appendingPathComponent("Guide.md"), encoding: .utf8)
        chapters = GuideChapter.parse(text ?? "## Guide unavailable\nRun Scripts/build.sh to bundle the guide with File Explorer.")
        let window = GuideWindow(contentRect: NSRect(x: 0, y: 0, width: 890, height: 650),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "File Explorer Guide"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 690, height: 440)
        window.center()
        let root = window.contentView!
        let side = NSVisualEffectView()
        side.material = .sidebar
        side.blendingMode = .behindWindow
        let nav = NSScrollView()
        nav.drawsBackground = false
        nav.hasVerticalScroller = true
        nav.autohidesScrollers = true
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Topic"))
        column.resizingMask = .autoresizingMask
        topics.addTableColumn(column)
        topics.frame = NSRect(x: 0, y: 0, width: 215, height: 500)
        topics.headerView = nil
        topics.style = .sourceList
        topics.rowHeight = 31
        topics.backgroundColor = .clear
        topics.focusRingType = .none
        topics.delegate = self
        topics.dataSource = self
        topics.setAccessibilityLabel("Guide topics")
        nav.documentView = topics
        filter.placeholderString = "Search the guide"
        filter.setAccessibilityLabel("Search the guide")
        filter.delegate = self
        content.hasVerticalScroller = true
        content.autohidesScrollers = true
        content.backgroundColor = .textBackgroundColor
        page.isEditable = false
        page.isSelectable = true
        page.isVerticallyResizable = true
        page.isHorizontallyResizable = false
        page.textContainerInset = NSSize(width: 23, height: 22)
        page.autoresizingMask = [.width]
        page.textContainer?.widthTracksTextView = true
        page.textContainer?.containerSize = NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude)
        page.setAccessibilityLabel("Guide article")
        content.documentView = page
        for view in [side, filter, nav, content] { view.translatesAutoresizingMaskIntoConstraints = false }
        root.addSubview(side)
        root.addSubview(content)
        side.addSubview(filter)
        side.addSubview(nav)
        NSLayoutConstraint.activate([
            side.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            side.widthAnchor.constraint(equalToConstant: 230),
            side.topAnchor.constraint(equalTo: root.topAnchor), side.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            filter.leadingAnchor.constraint(equalTo: side.leadingAnchor, constant: 13),
            filter.trailingAnchor.constraint(equalTo: side.trailingAnchor, constant: -13),
            filter.topAnchor.constraint(equalTo: side.topAnchor, constant: 17),
            nav.topAnchor.constraint(equalTo: filter.bottomAnchor, constant: 10),
            nav.leadingAnchor.constraint(equalTo: side.leadingAnchor),
            nav.trailingAnchor.constraint(equalTo: side.trailingAnchor), nav.bottomAnchor.constraint(equalTo: side.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: side.trailingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor), content.topAnchor.constraint(equalTo: root.topAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        root.layoutSubtreeIfNeeded()
        NotificationCenter.default.addObserver(self, selector: #selector(resize),
            name: NSWindow.didResizeNotification, object: window)
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }
    func open() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(topics)
    }
    func search() { window?.makeFirstResponder(filter); filter.selectText(nil) }
    @objc private func resize() {
        if abs(content.contentSize.width - previousWidth) > 1 { display(reset: false) }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { results.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let name = results[row].title
        let field = label(name, 13, .labelColor, .medium)
        field.toolTip = name
        let cell = NSTableCellView()
        cell.addSubview(field)
        cell.textField = field
        field.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) { display() }
    func controlTextDidChange(_ obj: Notification) { reload() }

    private func reload() {
        results = chapters.filter { $0.matches(filter.stringValue) }
        topics.reloadData()
        if !results.isEmpty { topics.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
        display()
    }

    private func pictureNamed(_ file: String) -> NSImage? {
        if window?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua,
           let dark = ["details.png": "dark.png", "glass.png": "glass-dark.png"][file],
           let image = NSImage(contentsOf: directory.appendingPathComponent(dark)) { return image }
        return NSImage(contentsOf: directory.appendingPathComponent(file))
    }

    private func display(reset: Bool = true) {
        previousWidth = content.contentSize.width
        let chapter = results.indices.contains(topics.selectedRow) ? results[topics.selectedRow] :
            GuideChapter(title: "No matching topics", lines: ["Try a shorter phrase or clear the search box."])
        let article = NSMutableAttributedString()
        let width = max(300, min(1000, previousWidth - 64))
        func paragraph(_ line: String, size: CGFloat = 15, weight: NSFont.Weight = .regular, before: CGFloat = 0) {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 3
            style.paragraphSpacingBefore = before
            style.paragraphSpacing = size >= 22 ? 16 : 10
            if line.hasPrefix("• ") { style.headIndent = 15 }
            let text = NSMutableAttributedString()
            let plain = NSFont.systemFont(ofSize: size, weight: weight)
            var rest = line[...]
            while let start = rest.firstIndex(where: { $0 == "*" || $0 == "\u{60}" }) {
                let marker = rest[start...].hasPrefix("**") ? "**" : "\u{60}"
                guard rest[start...].hasPrefix(marker),
                      let end = rest[start...].dropFirst(marker.count).range(of: marker) else { break }
                text.append(NSAttributedString(string: String(rest[..<start]), attributes: [.font: plain, .foregroundColor: NSColor.labelColor]))
                let code = marker.count == 1
                let value = String(rest[start..<end.lowerBound].dropFirst(marker.count))
                text.append(NSAttributedString(string: value, attributes: [
                    .font: code ? NSFont.monospacedSystemFont(ofSize: 14, weight: .medium) : NSFont.systemFont(ofSize: size, weight: .semibold),
                    .foregroundColor: code ? NSColor.systemBlue : NSColor.labelColor]))
                rest = rest[end.upperBound...]
            }
            text.append(NSAttributedString(string: String(rest) + "\n", attributes: [.font: plain, .foregroundColor: NSColor.labelColor]))
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
            article.append(text)
        }
        paragraph(chapter.title, size: 27, weight: .bold)
        for line in chapter.lines {
            if let file = GuideChapter.illustration(line), let image = pictureNamed(file) {
                let picture = NSTextAttachment()
                picture.image = image
                picture.bounds = NSRect(x: 0, y: 0, width: width, height: width * image.size.height / max(1,image.size.width))
                article.append(NSAttributedString(attachment: picture))
                paragraph("")
            } else if line.hasPrefix("### ") {
                paragraph(String(line.dropFirst(4)), size: 18, weight: .semibold, before: 10)
            } else {
                paragraph(line.hasPrefix("- ") ? "• " + line.dropFirst(2) : line)
            }
        }
        for word in filter.stringValue.split(whereSeparator: \.isWhitespace) {
            let value = article.string as NSString
            var range = NSRange(location: 0, length: value.length)
            while range.length > 0 {
                let match = value.range(of: String(word), options: [.caseInsensitive, .diacriticInsensitive], range: range)
                guard match.location != NSNotFound, match.length > 0 else { break }
                article.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.33), range: match)
                range = NSRange(location: NSMaxRange(match), length: value.length - NSMaxRange(match))
            }
        }
        page.frame.size.width = content.contentSize.width
        page.textStorage?.setAttributedString(article)
        if reset { page.scrollToBeginningOfDocument(nil) }
    }
}
