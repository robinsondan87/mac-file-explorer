import AppKit

/// Logical sizes include each visible file path. Count a selected subtree once,
/// include hidden children, never follow links and never descend into mounts.
struct PropertyTotals {
    var files = 0
    var folders = 0
    var skipped = 0
    var bytes: Int64 = 0
    var allocated: Int64 = 0
    private var lastUpdate: TimeInterval = 0

    private mutating func countFile(_ info: stat) {
        files += 1
        let (total, overflow) = bytes.addingReportingOverflow(max(0, info.st_size))
        let blocks = min(max(0, info.st_blocks), Int64.max / 512)
        let (space, spaceOverflow) = allocated.addingReportingOverflow(blocks * 512)
        bytes = overflow ? Int64.max : total
        allocated = spaceOverflow ? Int64.max : space
    }

    static func measure(_ inputs: [URL], progress: (PropertyTotals) -> Void = { _ in },
                        cancelled: () -> Bool) -> PropertyTotals {
        var totals = PropertyTotals()
        guard !cancelled() else { return totals }
        func publish() {
            let now = ProcessInfo.processInfo.systemUptime
            if now - totals.lastUpdate >= 0.25 {
                progress(totals)
                totals.lastUpdate = now
            }
        }
        for root in Files.topLevel(inputs) {
            guard !cancelled() else { break }
            var info = stat()
            guard root.isFileURL, lstat(root.path, &info) == 0 else { totals.skipped += 1; continue }
            if info.st_mode & S_IFMT != S_IFDIR {
                totals.countFile(info)
                publish()
                continue
            }
            guard info.st_flags & UInt32(SF_DATALESS) == 0 else { totals.skipped += 1; continue }
            var unavailable = 0
            guard let iterator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [],
                errorHandler: { _, _ in unavailable += 1; return true }) else {
                totals.skipped += 1
                continue
            }
            while !cancelled(), let child = iterator.nextObject() as? URL {
                var attributes = stat()
                guard lstat(child.path, &attributes) == 0, attributes.st_dev == info.st_dev else {
                    totals.skipped += 1
                    if child.hasDirectoryPath { iterator.skipDescendants() }
                    continue
                }
                if attributes.st_mode & S_IFMT == S_IFDIR {
                    totals.folders += 1
                    if attributes.st_flags & UInt32(SF_DATALESS) != 0 {
                        totals.skipped += 1
                        iterator.skipDescendants()
                    }
                } else {
                    totals.countFile(attributes)
                }
                publish()
            }
            totals.skipped += unavailable
        }
        return totals
    }
}

struct SelectionProperties {
    typealias Rows = [(String, String)]
    var general: Rows = []
    var details: Rows = []
    var permissions: Rows = []

    static func summary(_ items: [FileItem], cancelled: () -> Bool) -> SelectionProperties {
        var result = SelectionProperties()
        guard let first = items.first, !cancelled() else { return result }
        let urls = items.map(\.url)
        let parents = Set(urls.map { $0.deletingLastPathComponent().path })
        let kinds = Dictionary(grouping: items, by: \.kind).mapValues(\.count)
        let count = items.count
        result.general = [
            ("Type", kinds.count == 1 ? first.kind : "\(kinds.count.formatted()) types"),
            ("Location", parents.count == 1 ? parents.first! : "\(parents.count.formatted()) folders")
        ]
        if count == 1 {
            let url = first.url
            result.details = [("Name", first.name), ("Path", url.path)]
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) {
                for (key, title) in [(FileAttributeKey.creationDate, "Created"), (.modificationDate, "Modified")] {
                    if let date = attrs[key] as? Date { result.general.append((title, date.formatted(date: .long, time: .standard))) }
                }
                result.details.append(("Locked", (attrs[.immutable] as? Bool) == true ? "Yes" : "No"))
            }
            result.details.append(("Hidden", first.isHidden ? "Yes" : "No"))
            if let cloud = first.cloud { result.general.append(("Availability", cloud.label)) }
            if first.isLink {
                if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) {
                    result.details.append(("Link target", target))
                }
            } else if first.cloud?.canRead != false {
                if let info = try? FinderMetadata(url) {
                    if !info.tags.isEmpty { result.details.append(("Finder tags", info.tags.joined(separator: ", "))) }
                    if !info.comment.isEmpty { result.details.append(("Comment", info.comment)) }
                }
                if !url.onExternalVolume, first.canReadForPreview, let metadata = NSMetadataItem(url: url) {
                    for (name, key) in [("Content type", "ContentType"), ("Title", "Title"), ("Authors", "Authors"),
                                        ("Width (px)", "PixelWidth"), ("Height (px)", "PixelHeight"),
                                        ("Pages", "NumberOfPages"), ("Duration (s)", "DurationSeconds")] {
                        if let value = metadata.value(forAttribute: "kMDItem" + key) {
                            let text = (value as? [String])?.joined(separator: ", ") ?? String(describing: value)
                            if !text.isEmpty { result.details.append((name, text)) }
                        }
                    }
                }
            }
        } else {
            result.general.insert(("Selection", "\(count.formatted()) items"), at: 0)
            result.details = kinds.sorted { $0.key < $1.key }.map { ($0.key, $0.value.formatted()) }
            if let earliest = items.compactMap(\.modified).min(), let latest = items.compactMap(\.modified).max() {
                result.details += [("First modified", earliest.formatted()), ("Last modified", latest.formatted())]
            }
        }
        var owners = Set<String>(), groups = Set<String>(), modes = Set<Int>(), access = Set<String>()
        var missed = 0
        for item in items {
            guard !cancelled() else { return result }
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: item.url.path) else {
                missed += 1
                continue
            }
            owners.insert((attrs[.ownerAccountName] as? String) ?? (attrs[.ownerAccountID] as? NSNumber)?.stringValue ?? "Unknown")
            groups.insert((attrs[.groupOwnerAccountName] as? String) ?? (attrs[.groupOwnerAccountID] as? NSNumber)?.stringValue ?? "Unknown")
            if let mode = attrs[.posixPermissions] as? NSNumber { modes.insert(mode.intValue) }
            if !item.isLink {
                let readable = FileManager.default.isReadableFile(atPath: item.url.path)
                let writable = FileManager.default.isWritableFile(atPath: item.url.path)
                access.insert(readable ? (writable ? "Read and write" : "Read only") : (writable ? "Write only" : "No access"))
            }
        }
        func summary(_ set: Set<String>) -> String { set.count > 1 ? "Mixed" : set.first ?? "Unavailable" }
        result.permissions = [("Your access", summary(access)), ("Owner", summary(owners)), ("Group", summary(groups))]
        if modes.count == 1, let mode = modes.first {
            result.permissions.append(("POSIX mode", String(format: "%04o", mode & 0o7777)))
            for (label, shift) in [("Owner bits", 6), ("Group bits", 3), ("Other bits", 0)] {
                let bits = (mode >> shift) & 7
                let names = [("Read",4), ("Write",2), ("Execute / traverse",1)].compactMap { (bits & $1) == 0 ? nil : $0 }
                result.permissions.append((label, names.isEmpty ? "None" : names.joined(separator: ", ")))
            }
        } else { result.permissions.append(("POSIX mode", modes.isEmpty ? "Unavailable" : "Mixed")) }
        if missed > 0 { result.permissions.append(("Unavailable", missed.formatted())) }
        result.permissions.append(("Applies to", "Selected items only. Access can also depend on ACLs and macOS privacy settings."))
        return result
    }
}

@MainActor
final class PropertiesSheet: NSObject, NSWindowDelegate {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 504, height: 406),
                                styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let tabs = NSTabView(frame: NSRect(x: 17, y: 52, width: 470, height: 302))
    private let stop = NSButton(title: "Stop Counting", target: nil, action: nil)
    private let job = BlockOperation()
    private let items: [FileItem]
    private let pages = [NSTextView(), NSTextView(), NSTextView()]
    private var summary = SelectionProperties()
    private var latest: PropertyTotals?
    private var finished = false

    init(_ items: [FileItem]) {
        self.items = items
        super.init()
        panel.delegate = self
        panel.title = "Properties"
        panel.isReleasedWhenClosed = false
        let heading = label(items.count == 1 ? items[0].name : "\(items.count.formatted()) items selected", 16, .labelColor, .semibold)
        heading.frame = NSRect(x: 24, y: 365, width: 456, height: 24)
        heading.lineBreakMode = .byTruncatingMiddle
        panel.contentView?.addSubview(heading)
        for (index, title) in ["General", "Details", "Permissions"].enumerated() {
            let page = NSTabViewItem(identifier: title)
            page.label = title
            let scroller = NSScrollView(frame: tabs.contentRect)
            scroller.drawsBackground = false
            scroller.hasVerticalScroller = true
            scroller.autohidesScrollers = true
            let text = pages[index]
            text.isEditable = false
            text.drawsBackground = false
            text.textContainerInset = NSSize(width: 8, height: 12)
            text.isHorizontallyResizable = false
            text.isVerticallyResizable = true
            text.autoresizingMask = [.width]
            text.textContainer?.widthTracksTextView = true
            text.frame = scroller.contentView.bounds
            text.setAccessibilityLabel(title)
            scroller.documentView = text
            page.view = scroller
            tabs.addTabViewItem(page)
            setRows([("Status", "Reading properties…")], on: index)
        }
        panel.contentView?.addSubview(tabs)
        let copy = NSButton(title: items.count == 1 ? "Copy Path" : "Copy Paths", target: self, action: #selector(copyPaths))
        copy.frame = NSRect(x: 15, y: 10, width: 110, height: 34)
        stop.target = self
        stop.action = #selector(cancelCount)
        stop.frame = NSRect(x: 251, y: 10, width: 137, height: 34)
        let done = NSButton(title: "Done", target: self, action: #selector(dismiss))
        done.frame = NSRect(x: 392, y: 10, width: 96, height: 34)
        done.keyEquivalent = "\r"
        [copy, stop, done].forEach { panel.contentView?.addSubview($0) }
    }

    func present(in window: NSWindow) {
        window.beginSheet(panel) { [self] _ in job.cancel() }
        job.addExecutionBlock { [items, weak self, weak job] in
            guard let job, !job.isCancelled else { return }
            let summary = SelectionProperties.summary(items, cancelled: { job.isCancelled })
            DispatchQueue.main.async { [weak self] in
                guard let self, !job.isCancelled else { return }
                self.summary = summary
                self.setRows(summary.details, on: 1)
                self.setRows(summary.permissions, on: 2)
                self.updateGeneral()
            }
            let totals = PropertyTotals.measure(items.map(\.url), progress: { [weak self] partial in
                DispatchQueue.main.async { [weak self] in
                    guard let self, !job.isCancelled, !self.finished else { return }
                    self.latest = partial
                    self.updateGeneral()
                }
            }, cancelled: { job.isCancelled })
            DispatchQueue.main.async { [weak self] in
                guard let self, !job.isCancelled else { return }
                self.latest = totals
                self.finished = true
                self.stop.isHidden = true
                self.updateGeneral()
            }
        }
        DispatchQueue.global(qos: .userInitiated).async { [job] in job.start() }
    }

    private func updateGeneral() {
        var rows = summary.general
        if let totals = latest {
            let size = ByteCountFormatter.string(fromByteCount: totals.bytes, countStyle: .file)
            rows.append(("Size", size + " (\(totals.bytes.formatted()) bytes)"))
            rows.append(("Size on disk", ByteCountFormatter.string(fromByteCount: totals.allocated, countStyle: .file)))
            if items.count > 1 || items.first?.isFolder == true || totals.folders > 0 {
                rows.append(("Contents", "\(totals.files.formatted()) files, \(totals.folders.formatted()) subfolders"))
            }
            if totals.skipped > 0 { rows.append(("Skipped", "\(totals.skipped.formatted()) unavailable items or nested volumes")) }
        }
        if !finished {
            let status = job.isCancelled ? "Stopped. Totals are incomplete." : "Calculating…"
            rows.append(("Status", status))
            if job.isCancelled && summary.general.isEmpty {
                setRows(rows, on: 1)
                setRows(rows, on: 2)
            }
        }
        setRows(rows, on: 0)
    }

    private func setRows(_ rows: SelectionProperties.Rows, on index: Int) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = 9
        paragraph.headIndent = 127
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: 127)]
        let output = NSMutableAttributedString()
        for (key, value) in rows {
            output.append(NSAttributedString(string: key + "\t", attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor]))
            output.append(NSAttributedString(string: value + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]))
        }
        output.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: output.length))
        pages[index].textStorage?.setAttributedString(output)
    }

    @objc private func cancelCount() {
        job.cancel()
        stop.isHidden = true
        updateGeneral()
    }

    @objc private func copyPaths() {
        let clipboard = FileClipboard.pasteboard
        clipboard.clearContents()
        clipboard.setString(items.map { $0.url.path }.joined(separator: "\n"), forType: .string)
    }

    @objc private func dismiss() {
        job.cancel()
        panel.sheetParent?.endSheet(panel)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { dismiss(); return false }
}
