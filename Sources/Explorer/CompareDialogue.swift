import AppKit

extension ExplorerController {
    func compareFolders() {
        guard !busy else { return }
        renameEditor?.cancel()
        func folder(_ pane: ExplorerPane) -> URL? {
            let visit = pane.visit
            return visit.folder.isFileURL && !visit.searching && pane.loadError == nil ? visit.folder : nil
        }
        let first = folder(ui.split ? ui.leftPane : pane)
        let second = ui.split ? folder(ui.rightPane) : nil
        guard let left = first ?? CompareDialogue.pick("left", near: nil) else { return }
        let other = second?.path == left.path ? nil : second
        guard let right = other ?? CompareDialogue.pick("right", near: left.deletingLastPathComponent()) else { return }
        let requests = CompareDialogue(left: left, right: right).run()
        if !requests.isEmpty { transfer(requests, title: "Synchronise") }
    }
}

/// Keep the reviewed rows in memory until the user has chosen a direction and
/// explicitly confirmed the selected copies. The transfer worker revalidates them.
@MainActor
private final class CompareDialogue: NSObject, NSTableViewDelegate, NSTableViewDataSource {
    private let alert = NSAlert()
    private let table = NSTableView()
    private let mode = NSPopUpButton()
    private let paths = [label("", 12), label("", 12)]
    private let summary = label("", 12, .secondaryLabelColor)
    private let selection = label("", 12, .labelColor, .medium)
    private let spinner = NSProgressIndicator()
    private let all = NSButton(title: "Select All", target: nil, action: nil)
    private let none = NSButton(title: "Clear", target: nil, action: nil)
    private let queue = OperationQueue()
    private var scan: BlockOperation?
    private var folders: [URL]
    private var rows: [FolderDifference] = []
    private var eligible = IndexSet()
    private var checked = IndexSet()
    private var direction: CompareDirection { CompareDirection.allCases[mode.indexOfSelectedItem] }

    static func pick(_ side: String, near url: URL?) -> URL? {
        let picker = NSOpenPanel()
        picker.title = "Choose the \(side) folder"
        picker.prompt = "Choose"
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.resolvesAliases = false
        picker.directoryURL = url
        return picker.runModal() == .OK ? picker.url : nil
    }

    init(left: URL, right: URL) {
        folders = [left, right]
        super.init()
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 1
        alert.messageText = "Compare Folders"
        alert.informativeText = "Only checked items will be copied. Missing folders include all their contents, including hidden files. No items are deleted. Existing names prompt before replacement."
        alert.addButton(withTitle: "Synchronise")
        alert.addButton(withTitle: "Cancel")
        let panel = Panel(frame: NSRect(x: 0, y: 0, width: 740, height: 405))
        alert.accessoryView = panel
        for (index, side) in ["Left", "Right"].enumerated() {
            let y = CGFloat(index * 30)
            let title = label(side, 12, .secondaryLabelColor, .medium)
            title.frame = NSRect(x: 0, y: y + 5, width: 46, height: 20)
            let path = paths[index]
            path.lineBreakMode = .byTruncatingMiddle
            path.frame = NSRect(x: 50, y: y + 5, width: 580, height: 20)
            let choose = NSButton(title: "Choose…", target: self, action: #selector(changeFolder(_:)))
            choose.tag = index
            choose.frame = NSRect(x: 638, y: y, width: 106, height: 28)
            choose.setAccessibilityLabel("Choose \(side.lowercased()) folder")
            [title, path, choose].forEach(panel.addSubview)
        }

        let title = label("Copy", 12, .secondaryLabelColor, .medium)
        title.frame = NSRect(x: 0, y: 72, width: 46, height: 20)
        mode.frame = NSRect(x: 47, y: 65, width: 252, height: 30)
        mode.addItems(withTitles: CompareDirection.allCases.map(\.rawValue))
        mode.setAccessibilityLabel("Copy direction")
        mode.target = self
        mode.action = #selector(directionChanged)
        all.frame = NSRect(x: 456, y: 64, width: 106, height: 30)
        none.frame = NSRect(x: 562, y: 64, width: 76, height: 30)
        all.target = self
        all.action = #selector(selectAllRows)
        none.target = self
        none.action = #selector(clearRows)
        let refresh = NSButton(title: "Refresh", target: self, action: #selector(refreshRows))
        refresh.frame = NSRect(x: 638, y: 64, width: 106, height: 30)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.frame = NSRect(x: 428, y: 72, width: 16, height: 16)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 104, width: 740, height: 244))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        for (name, width) in [("Copy", 40), ("Relative path", 193), ("Difference", 124),
                              ("Left", 128), ("Right", 128), ("Action", 73)] {
            let column = NSTableColumn(identifier: .init(name))
            column.title = name
            column.width = CGFloat(width)
            table.addTableColumn(column)
        }
        table.style = .plain
        table.rowHeight = 36
        table.usesAlternatingRowBackgroundColors = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(toggleFocusedRow)
        table.frame = scroll.contentView.bounds
        table.setAccessibilityLabel("Folder differences")
        scroll.documentView = table
        summary.frame = NSRect(x: 0, y: 355, width: 740, height: 21)
        selection.frame = NSRect(x: 0, y: 380, width: 740, height: 21)
        [title, mode, all, none, refresh, spinner, scroll, summary, selection].forEach(panel.addSubview)
        refreshRows()
    }

    func run() -> [TransferRequest] {
        defer { scan?.cancel() }
        guard alert.runModal() == .alertFirstButtonReturn else { return [] }
        return checked.compactMap { rows[$0].request(direction) }
    }

    @objc private func changeFolder(_ sender: NSButton) {
        let index = sender.tag
        let side = index == 0 ? "left" : "right"
        if let url = Self.pick(side, near: folders[index].deletingLastPathComponent()) {
            folders[index] = url
            refreshRows()
        }
    }

    @objc private func refreshRows() {
        scan?.cancel()
        rows = []
        directionChanged()
        for index in folders.indices {
            paths[index].stringValue = folders[index].path
            paths[index].toolTip = folders[index].path
        }
        spinner.startAnimation(nil)
        summary.stringValue = "Checking files and subfolders, including hidden items. Comparing file contents…"
        summary.textColor = .secondaryLabelColor
        summary.toolTip = nil
        let job = BlockOperation()
        job.addExecutionBlock { [weak self, weak job, folders] in
            guard let job, !job.isCancelled else { return }
            let result = Result { try FolderComparison.scan(folders[0], folders[1]) { job.isCancelled } }
            RunLoop.main.perform(inModes: [.default, .modalPanel]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.scan === job, !job.isCancelled else { return }
                    self.finish(result)
                }
            }
        }
        scan = job
        queue.addOperation(job)
    }

    private func finish(_ result: Result<FolderComparison, Error>) {
        spinner.stopAnimation(nil)
        scan = nil
        switch result {
        case .success(let comparison):
            rows = comparison.differences
            let excluded = rows.filter { $0.status == .excluded }.count
            let count = rows.count - excluded
            let differences = count == 1 ? "1 difference" : "\(count) differences"
            let matches = comparison.matching == 1 ? "1 matching file" : "\(comparison.matching) matching files"
            summary.stringValue = "\(differences)   ·   \(matches)   ·   \(excluded) excluded"
            directionChanged()
        case .failure(let error):
            summary.stringValue = error.localizedDescription
            summary.textColor = .systemRed
        }
        summary.toolTip = summary.stringValue
    }

    @objc private func directionChanged() {
        eligible = IndexSet(rows.indices.filter { rows[$0].action(direction) != nil })
        // Different versions of the same file always require an explicit tick.
        checked = IndexSet(eligible.filter { !rows[$0].existing })
        updateSelection()
    }

    @objc private func selectAllRows() { checked = eligible; updateSelection() }
    @objc private func clearRows() { checked = []; updateSelection() }
    @objc private func toggleFocusedRow() { toggle(table.clickedRow) }
    @objc private func toggleCheckbox(_ sender: NSButton) { toggle(sender.tag) }
    private func toggle(_ index: Int) {
        guard eligible.contains(index) else { return }
        if checked.contains(index) { checked.remove(index) } else { checked.insert(index) }
        updateSelection()
    }

    private func updateSelection() {
        table.reloadData()
        all.isEnabled = checked != eligible
        none.isEnabled = !checked.isEmpty
        alert.buttons.first?.isEnabled = !checked.isEmpty
        let replacements = checked.filter { rows[$0].existing }.count
        if rows.isEmpty {
            selection.stringValue = ""
        } else if eligible.isEmpty {
            selection.stringValue = "No copies in this direction. Choose another direction or refresh."
        } else {
            selection.stringValue = "\(checked.count) of \(eligible.count) selected   ·   \(replacements) existing names to review"
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let item = rows[row]
        let selected = checked.contains(row)
        let action = item.action(direction)
        let target = action == .copyRight ? "→ Right" : "← Left"
        let name = column?.identifier.rawValue
        if name == "Copy" {
            let button = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleCheckbox(_:)))
            button.state = selected ? .on : .off
            button.tag = row
            button.isEnabled = action != nil
            button.setAccessibilityLabel("Copy \(item.path)")
            return button
        }
        let value: String
        switch name {
        case "Relative path": value = item.path
        case "Difference": value = item.reason ?? item.status.rawValue
        case "Left": value = item.leftSummary
        case "Right": value = item.rightSummary
        default: value = selected ? target : "Skip"
        }
        let color: NSColor = action == nil ? .secondaryLabelColor : (name == "Action" && selected ? Palette.accent : .labelColor)
        let text = label(value, 12, color)
        text.lineBreakMode = .byTruncatingMiddle
        if value.contains("\n") {
            text.usesSingleLineMode = false
            text.cell?.wraps = true
            text.maximumNumberOfLines = 2
            text.lineBreakMode = .byTruncatingTail
        }
        text.toolTip = value
        return text
    }
}
