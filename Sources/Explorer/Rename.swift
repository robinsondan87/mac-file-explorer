import AppKit

extension ExplorerController {
    func startRename() {
        guard !busy, renameEditor == nil, let item = selected.first,
              selected.allSatisfy({ $0.url.isFileURL }) else { return }
        if selected.count > 1 { batchRename(); return }
        guard let anchor = browser.renameAnchor() else { return }
        do {
            let editor = try RenameEditor(controller: self, item: item)
            renameEditor = editor
            editor.begin(at: anchor)
        } catch { alert("Couldn’t rename “" + item.name + "”", error.localizedDescription) }
    }

    func handleRenameKey(_ event: NSEvent) -> Bool {
        guard let editor = renameEditor else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .shift, .option])
        if flags.contains(.command) || flags.contains(.control) {
            return editor.field.performKeyEquivalent(with: event)
        }
        guard flags.isEmpty, (editor.field.currentEditor() as? NSTextView)?.hasMarkedText() != true else {
            return false
        }
        switch event.keyCode {
        case 53: editor.cancel(); focus()
        case 36, 76: editor.save()
        default: return false
        }
        return true
    }

    func batchRename() {
        guard !busy, renameEditor == nil, !selected.isEmpty, selected.allSatisfy({ $0.url.isFileURL }) else { return }
        let items = selected
        let original = tab
        let origin = visit
        do {
            let dialogue = try RenameDialogue(items: items)
            guard let plan = dialogue.run(), tab === original, visit == origin,
                  selected.map(\.url) == items.map(\.url) else { return }
            busy = true
            operationStatus = "Renaming items…"
            updateUI()
            DispatchQueue.global(qos: .userInitiated).async {
                let result = plan.apply()
                DispatchQueue.main.async {
                    self.busy = false
                    self.acceptRename(result, original: original, origin: origin, title: "Batch Rename")
                    if let error = result.error { self.alert("Couldn’t finish renaming", error) }
                }
            }
        } catch { alert("Couldn’t rename the selection", error.localizedDescription) }
    }

    fileprivate func acceptRename(_ result: RenameResult, original: ExplorerTab, origin: Visit, title: String) {
        history.record(result.changes, title: title)
        updateLocations(result.changes)
        // A long-running batch must not overwrite a newer selection or steal focus.
        let unchanged = original.current == origin
        if unchanged { original.current.selection = result.outputs }
        refresh(allPanes: true)
        if unchanged && tab === original { focus() }
    }
}

/// The editor sits over the selected name in either the list or the icon grid.
/// The original entry is captured once, so a refresh cannot redirect a rename.
@MainActor
final class RenameEditor: NSObject, NSTextFieldDelegate {
    private weak var controller: ExplorerController?
    private weak var browser: FileBrowser?
    private let source: RenameSource
    let field = NameField()
    private let feedback = NSTextField(wrappingLabelWithString: "")
    private var confirming = false

    init(controller: ExplorerController, item: FileItem) throws {
        self.controller = controller
        self.browser = controller.browser
        self.source = try RenameSource(item)
        super.init()
    }

    func begin(at anchor: NSRect) {
        guard let browser else { cancel(); return }
        let width = min(max(148, anchor.width + 8), max(30, browser.bounds.width - 12))
        let x = max(6, min(anchor.minX - 4, browser.bounds.width - 6 - width))
        let y = max(4, min(floor(anchor.midY - 12), browser.bounds.height - 28))
        field.frame = NSRect(x: x, y: y, width: width, height: 24)
        field.delegate = self
        field.stringValue = source.item.name
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.isBezeled = true
        field.toolTip = "Press Return to rename or Esc to cancel."
        field.setAccessibilityLabel("Rename")
        browser.addSubview(field)
        field.selectText(nil)
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: source.stem.utf16.count)

        // An overlay must never be left pointing at a different row after scrolling.
        NotificationCenter.default.addObserver(self, selector: #selector(geometryChanged),
                                              name: NSView.frameDidChangeNotification, object: browser)
        for case let scroll as NSScrollView in browser.subviews where !scroll.isHidden {
            let clip = scroll.contentView
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(geometryChanged),
                                                  name: NSView.boundsDidChangeNotification, object: clip)
        }
    }

    @objc private func geometryChanged() { if !confirming { cancel() } }

    func cancel() {
        NotificationCenter.default.removeObserver(self)
        field.delegate = nil
        field.removeFromSuperview()
        feedback.removeFromSuperview()
        if controller?.renameEditor === self { controller?.renameEditor = nil }
    }

    private func showProblem(_ text: String) {
        guard let browser else { return }
        feedback.stringValue = text
        feedback.toolTip = text
        feedback.font = .systemFont(ofSize: 12, weight: .medium)
        feedback.textColor = .systemRed
        feedback.drawsBackground = true
        feedback.backgroundColor = .controlBackgroundColor
        let width = min(370, browser.bounds.width - 8)
        let x = min(field.frame.minX, browser.bounds.width - width - 4)
        let height: CGFloat = min(86, max(26, ceil(feedback.sizeThatFits(NSSize(width: width, height: 200)).height) + 6))
        let y = field.frame.minY >= height + 5 ? field.frame.minY - height - 3 : field.frame.maxY + 3
        feedback.frame = NSRect(x: x, y: y, width: width, height: height)
        browser.addSubview(feedback)
        NSAccessibility.post(element: field, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func save() {
        guard let controller, controller.renameEditor === self, !controller.busy,
              controller.browser === browser, controller.selected.map(\.url) == [source.item.url] else {
            cancel()
            return
        }
        let name = field.stringValue
        if name.utf8.elementsEqual(source.item.name.utf8) { cancel(); controller.focus(); return }
        do {
            let plan = try RenamePlan(sources: [source], names: [name])
            if source.changesExtension(to: name) {
                confirming = true
                let prompt = NSAlert()
                prompt.messageText = "Change the file extension?"
                prompt.informativeText = "Changing “" + source.item.name + "” to “" + name + "” may change which app opens it."
                prompt.addButton(withTitle: "Change Extension")
                prompt.addButton(withTitle: "Cancel")
                let accepted = prompt.runModal() == .alertFirstButtonReturn
                confirming = false
                guard controller.renameEditor === self else { return }
                guard accepted else { field.selectText(nil); return }
            }
            let result = plan.apply()
            if let error = result.error { showProblem(error); return }
            cancel()
            controller.acceptRename(result, original: controller.tab, origin: controller.visit, title: "Rename")
        } catch { showProblem(error.localizedDescription) }
    }

    func controlTextDidChange(_ obj: Notification) { feedback.removeFromSuperview() }
    func controlTextDidEndEditing(_ obj: Notification) { if !confirming { cancel() } }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if command == #selector(NSResponder.cancelOperation(_:)) { cancel(); controller?.focus(); return true }
        if command == #selector(NSResponder.insertNewline(_:)) { save(); return true }
        return false
    }
}
