import AppKit

/// Preview every selected item before committing the batch as one undo step.
@MainActor
final class RenameDialogue: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let alert = NSAlert()
    private let panel = Panel()
    private let table = NSTableView()
    private let mode = NSPopUpButton()
    private let first = NameField()
    private let second = NameField()
    private let firstLabel = label("")
    private let secondLabel = label("")
    private let status = label("", 12)
    private let sources: [RenameSource]
    private var names: [String] = []
    private var plan: RenamePlan?
    private var check: BlockOperation?
    private let checks = OperationQueue()

    init(items: [FileItem]) throws {
        sources = try items.map(RenameSource.init)
        super.init()
        checks.maxConcurrentOperationCount = 1
        checks.qualityOfService = .userInitiated
        alert.messageText = "Batch Rename"
        alert.informativeText = "Preview the new names below. File extensions stay the same."
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        panel.frame = NSRect(x: 0, y: 0, width: 490, height: 304)
        let rule = label("Format", 12, .secondaryLabelColor, .medium)
        rule.frame = NSRect(x: 0, y: 6, width: 64, height: 19)
        mode.addItems(withTitles: ["Name and number", "Find and replace", "Add prefix", "Add suffix"])
        mode.frame = NSRect(x: 62, y: 1, width: 202, height: 28)
        mode.setAccessibilityLabel("Batch format")
        mode.target = self
        mode.action = #selector(changeMode)
        firstLabel.frame = NSRect(x: 0, y: 40, width: 255, height: 17)
        secondLabel.frame = NSRect(x: 268, y: 40, width: 222, height: 17)
        first.frame = NSRect(x: 0, y: 60, width: 255, height: 24)
        second.frame = NSRect(x: 268, y: 60, width: 222, height: 24)
        for field in [first, second] {
            field.delegate = self
            field.usesSingleLineMode = true
            field.cell?.isScrollable = true
        }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 98, width: 490, height: 174))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        for name in ["Current name", "New name"] {
            let column = NSTableColumn(identifier: .init(name))
            column.width = 230
            column.title = name
            table.addTableColumn(column)
        }
        table.style = .plain
        table.rowHeight = 22
        table.usesAlternatingRowBackgroundColors = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.delegate = self
        table.dataSource = self
        table.frame = scroll.contentView.bounds
        scroll.documentView = table
        status.frame = NSRect(x: 0, y: 279, width: 490, height: 20)
        status.setAccessibilityLabel("Rename preview status")
        [rule, mode, firstLabel, secondLabel, first, second, scroll, status].forEach(panel.addSubview)
        alert.accessoryView = panel
        alert.window.initialFirstResponder = first
        changeMode()
    }

    func run() -> RenamePlan? {
        defer { check?.cancel() }
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return plan
    }

    @objc private func changeMode() {
        let index = mode.indexOfSelectedItem
        firstLabel.stringValue = ["Base name", "Find", "Prefix", "Suffix"][index]
        secondLabel.stringValue = index == 0 ? "Start at" : "Replace with"
        first.setAccessibilityLabel(firstLabel.stringValue)
        second.setAccessibilityLabel(secondLabel.stringValue)
        first.frame.size.width = index < 2 ? 255 : 490
        secondLabel.isHidden = index >= 2
        second.isHidden = index >= 2
        first.stringValue = index == 0 ? (sources.first?.stem ?? "") : ""
        second.stringValue = index == 0 ? "1" : ""
        updatePreview()
        if alert.window.isVisible { first.selectText(nil) }
    }

    private func rule() throws -> RenameRule {
        switch mode.indexOfSelectedItem {
        case 0:
            guard let start = Int(second.stringValue) else { throw RenameProblem("Enter a starting number.") }
            return .numbered(base: first.stringValue, start: start)
        case 1: return .replace(find: first.stringValue, with: second.stringValue)
        case 2: return .prefix(first.stringValue)
        default: return .suffix(first.stringValue)
        }
    }

    func controlTextDidChange(_ obj: Notification) { updatePreview() }
    private func updatePreview() {
        check?.cancel()
        check = nil
        plan = nil
        names = []
        alert.buttons.first?.isEnabled = false
        defer { table.reloadData() }
        do {
            names = try rule().names(for: sources)
        } catch { finish(.failure(error)); return }

        // Rechecking thousands of paths on a slow volume should not block typing.
        status.stringValue = "Checking names…"
        status.textColor = .secondaryLabelColor
        status.toolTip = nil
        let current = BlockOperation()
        current.addExecutionBlock { [weak self, weak current, sources, names] in
            guard let current, !current.isCancelled else { return }
            let result = Result { try RenamePlan(sources: sources, names: names, cancelled: { current.isCancelled }) }
            RunLoop.main.perform(inModes: [.default, .modalPanel]) { [weak self] in
                MainActor.assumeIsolated {
                    if let self, self.check === current, !current.isCancelled { self.finish(result) }
                }
            }
        }
        check = current
        checks.addOperation(current)
    }

    private func finish(_ result: Result<RenamePlan, Error>) {
        switch result {
        case .success(let preview):
            plan = preview
            let count = preview.changed.count
            status.stringValue = count == 1 ? "1 item will be renamed." : "\(count) items will be renamed."
            status.textColor = .secondaryLabelColor
        case .failure(let error):
            status.stringValue = error.localizedDescription
            status.textColor = .systemRed
        }
        status.toolTip = status.stringValue
        alert.buttons.first?.isEnabled = plan != nil
    }

    func numberOfRows(in tableView: NSTableView) -> Int { sources.count }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let old = sources[row].item.name
        let name = column === tableView.tableColumns.first ? old : names.indices.contains(row) ? names[row] : ""
        let text = label(name)
        text.lineBreakMode = .byTruncatingMiddle
        text.toolTip = name
        return text
    }
}
