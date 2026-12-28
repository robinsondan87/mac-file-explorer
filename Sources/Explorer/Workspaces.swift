import AppKit

/// Named snapshots are independent of the rolling session saved on quit.
/// Only SavedWindow can be stored, so restoring never resumes a transfer.
struct NamedWorkspace: Codable {
    let name: String
    let windows: [SavedWindow]

    static func clean(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(name.count), name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return name
    }
    private static let key = "Explorer.namedWorkspaces"
    static func all(in defaults: UserDefaults = .standard) -> [NamedWorkspace] {
        guard let data = defaults.data(forKey: key),
              let entries = try? PropertyListDecoder().decode([Self].self, from: data) else { return [] }
        return entries.filter { !$0.windows.isEmpty && clean($0.name) != nil }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    static func find(_ name: String, in defaults: UserDefaults = .standard) -> NamedWorkspace? {
        all(in: defaults).first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }
    static func write(_ name: String, windows: [SavedWindow], in defaults: UserDefaults = .standard) throws {
        guard let name = clean(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        var entries = all(in: defaults).filter { $0.name.caseInsensitiveCompare(name) != .orderedSame }
        if !windows.isEmpty { entries.append(Self(name: name, windows: windows)) }
        defaults.set(try PropertyListEncoder().encode(entries), forKey: key)
    }
}

@MainActor final class Workspaces: NSObject, NSMenuDelegate {
    var snapshot: (Bool) -> [SavedWindow] = { _ in [] }
    var restore: ([SavedWindow]) -> Void = { _ in }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(ActionItem("Save Workspace…", icon: "square.and.arrow.down") { [weak self] in self?.save() })
        let entries = NamedWorkspace.all()
        menu.addItem(.separator())
        if entries.isEmpty {
            menu.addItem(ActionItem("No saved workspaces", enabled: false) {})
            return
        }
        let remove = NSMenuItem(title: "Delete Workspace", action: nil, keyEquivalent: "")
        let choices = NSMenu([])
        for entry in entries {
            let item = ActionItem(entry.name, icon: "macwindow.on.rectangle") { [weak self] in
                self?.restore(entry.windows)
            }
            item.toolTip = "Open in \(entry.windows.count) new " + (entry.windows.count == 1 ? "window" : "windows")
            menu.addItem(item)
            choices.addItem(ActionItem(entry.name) { [weak self] in self?.remove(entry) })
        }
        remove.submenu = choices
        menu.addItem(.separator())
        menu.addItem(remove)
    }
    private func save() {
        let dialog = NSAlert()
        dialog.messageText = "Save workspace"
        dialog.informativeText = "Keep tabs, searches, panes and layouts. Opening this workspace creates new windows."
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 60))
        let field = NameField(string: "")
        field.placeholderString = "Workspace name"
        field.setAccessibilityLabel("Workspace name")
        field.frame = NSRect(x: 0, y: 32, width: 340, height: 24)
        let all = NSButton(checkboxWithTitle: "Include all File Explorer windows", target: nil, action: nil)
        all.frame = NSRect(x: 0, y: 0, width: 340, height: 24)
        view.addSubview(field)
        view.addSubview(all)
        dialog.accessoryView = view
        dialog.window.initialFirstResponder = field
        dialog.addButton(withTitle: "Save")
        dialog.addButton(withTitle: "Cancel")
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        guard let name = NamedWorkspace.clean(field.stringValue) else {
            let alert = NSAlert()
            alert.messageText = "Use a workspace name of 1 to 80 characters."
            alert.runModal()
            return
        }
        let windows = snapshot(all.state == .on)
        guard !windows.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "Open an Explorer window first."
            alert.runModal()
            return
        }
        if NamedWorkspace.find(name) != nil {
            let alert = NSAlert()
            alert.messageText = "Replace “\(name)” with the current layout?"
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        do { try NamedWorkspace.write(name, windows: windows) }
        catch { NSApp.presentError(error) }
    }
    private func remove(_ entry: NamedWorkspace) {
        let prompt = NSAlert()
        prompt.messageText = "Delete the workspace “\(entry.name)”?"
        prompt.informativeText = "Your files and open windows will stay where they are."
        prompt.addButton(withTitle: "Delete").hasDestructiveAction = true
        prompt.addButton(withTitle: "Cancel")
        guard prompt.runModal() == .alertFirstButtonReturn else { return }
        do { try NamedWorkspace.write(entry.name, windows: []) }
        catch { NSApp.presentError(error) }
    }
}
