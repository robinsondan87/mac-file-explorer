import AppKit

/// A key picker and standard modifier controls avoid monitoring the keyboard
/// and can also assign keys (such as F13) that are absent from a laptop.
@MainActor final class ShortcutsDialogue: NSObject, NSTableViewDelegate, NSTableViewDataSource {
    private let alert = NSAlert()
    private let table = NSTableView()
    private let commands = ShortcutCommand.allCases
    private let modifiers: [(String, NSEvent.ModifierFlags)] = [
        ("⌃ Control", .control), ("⌥ Option", .option), ("⇧ Shift", .shift), ("⌘ Command", .command)
    ]
    private let key = NSPopUpButton()
    private var checks: [NSButton] = []
    private let selected = label("", 13, .labelColor, .medium)
    private let feedback = label("", 12, .secondaryLabelColor)
    private let clear = NSButton(title: "Clear", target: nil, action: nil)
    private var draft: ShortcutSettings
    // Preserve entries already edited on other rows when a proposed chord
    // is invalid. The current row is applied only once its selection is valid.
    private var baseline: ShortcutSettings
    private var command: ShortcutCommand { commands[max(0, table.selectedRow)] }

    init(_ settings: ShortcutSettings, error: String?) {
        draft = settings
        baseline = settings
        super.init()
        alert.messageText = "Keyboard Shortcuts"
        alert.informativeText = "Select a command, then choose a key and modifiers. Changing a command replaces all shortcuts listed for it. Restore Defaults resets every command."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let panel = Panel(frame: NSRect(x: 0, y: 0, width: 558, height: 391))
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 558, height: 238))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        for (title, width) in [("Command", 223), ("Shortcuts", 293)] {
            let column = NSTableColumn(identifier: .init(title))
            column.title = title
            column.width = CGFloat(width)
            table.addTableColumn(column)
        }
        table.rowHeight = 24
        table.style = .plain
        table.allowsColumnReordering = false
        table.allowsEmptySelection = false
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.frame = scroll.contentView.bounds
        table.setAccessibilityLabel("Commands and keyboard shortcuts")
        scroll.documentView = table
        selected.frame = NSRect(x: 0, y: 249, width: 550, height: 20)
        key.frame = NSRect(x: -3, y: 271, width: 120, height: 29)
        key.addItem(withTitle: "Choose Key")
        key.addItems(withTitles: ShortcutBinding.keys)
        key.target = self
        key.action = #selector(edit)
        key.setAccessibilityLabel("Shortcut key")
        for (index, modifier) in modifiers.enumerated() {
            let check = NSButton(checkboxWithTitle: modifier.0, target: self, action: #selector(edit))
            check.frame = NSRect(x: 125 + CGFloat(index * 103), y: 274, width: 122, height: 24)
            checks.append(check)
            panel.addSubview(check)
        }
        feedback.usesSingleLineMode = false
        feedback.cell?.wraps = true
        feedback.maximumNumberOfLines = 2
        feedback.frame = NSRect(x: 0, y: 307, width: 558, height: 40)
        let reset = NSButton(title: "Restore Defaults", target: self, action: #selector(resetAll))
        reset.frame = NSRect(x: -5, y: 351, width: 154, height: 31)
        let single = NSButton(title: "Use Default", target: self, action: #selector(resetRow))
        single.frame = NSRect(x: 349, y: 351, width: 125, height: 31)
        clear.frame = NSRect(x: 474, y: 351, width: 88, height: 31)
        clear.target = self
        clear.action = #selector(clearRow)
        [scroll, key, selected, feedback, reset, single, clear].forEach(panel.addSubview)
        alert.accessoryView = panel
        alert.window.initialFirstResponder = table
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        configureSelection()
        if let error { showError(error) }
    }

    func run() -> ShortcutSettings? {
        alert.runModal() == .alertFirstButtonReturn ? draft : nil
    }

    func tableViewSelectionDidChange(_ notification: Notification) { configureSelection() }

    private func configureSelection() {
        baseline = draft
        let primary = draft.bindings(command).first
        selected.stringValue = command.rawValue
        if let primary { key.selectItem(withTitle: primary.key) } else { key.selectItem(at: 0) }
        for (button, modifier) in zip(checks, modifiers) {
            button.state = primary?.modifiers.contains(modifier.1) == true ? .on : .off
        }
        clear.isEnabled = command != .launcher && primary != nil
        feedback.stringValue = command == .launcher
            ? "Use at least two of Control, Option and Command. Turn the global shortcut on or off in the File Explorer menu."
            : "Use a function key alone, or combine a key with Control, Option or Command."
        feedback.textColor = .secondaryLabelColor
        alert.buttons[0].isEnabled = true
    }

    @objc private func edit() {
        draft = baseline
        defer { reloadSelection() }
        guard key.indexOfSelectedItem > 0, let name = key.titleOfSelectedItem else {
            showError("Choose a key, or use Clear to remove the shortcut.")
            return
        }
        var flags: NSEvent.ModifierFlags = []
        for (button, modifier) in zip(checks, modifiers) where button.state == .on { flags.insert(modifier.1) }
        let proposed = ShortcutBinding(name, flags)
        do {
            if draft.bindings(command).first != proposed { try draft.assign(proposed, to: command) }
            feedback.stringValue = command.rawValue + "    " + draft.bindings(command).map(\.display).joined(separator: "   ·   ")
            feedback.textColor = .secondaryLabelColor
            alert.buttons[0].isEnabled = true
            clear.isEnabled = command != .launcher
        } catch { showError(error.localizedDescription) }
    }

    private func showError(_ message: String) {
        feedback.stringValue = message
        feedback.textColor = .systemRed
        alert.buttons[0].isEnabled = false
    }

    private func reloadSelection() {
        if table.selectedRow >= 0 {
            table.reloadData(forRowIndexes: IndexSet(integer: table.selectedRow), columnIndexes: IndexSet(integer: 1))
        }
    }

    @objc private func clearRow() {
        do {
            try draft.assign(nil, to: command)
            configureSelection()
            reloadSelection()
        } catch { showError(error.localizedDescription) }
    }

    @objc private func resetRow() {
        do {
            try draft.reset(command)
            configureSelection()
            reloadSelection()
        } catch { showError(error.localizedDescription) }
    }

    @objc private func resetAll() {
        draft = ShortcutSettings()
        configureSelection()
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { commands.count }
    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        commands[row].rawValue
    }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let action = commands[row]
        if column === table.tableColumns.first { return label(action.rawValue) }
        let shortcuts = draft.bindings(action).map(\.display).joined(separator: "   ·   ")
        let field = label(shortcuts.isEmpty ? "—" : shortcuts, 13, shortcuts.isEmpty ? .secondaryLabelColor : .labelColor)
        field.toolTip = shortcuts
        return field
    }
}
