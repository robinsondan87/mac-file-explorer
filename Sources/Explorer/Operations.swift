import AppKit

@MainActor
enum FileClipboard {
    static var pasteboard = NSPasteboard.general
    private static var change = -1
    private static var cut: [URL] = []
    static var cutURLs: [URL] { change == FileClipboard.pasteboard.changeCount ? cut : [] }
    static var canPaste: Bool { FileClipboard.pasteboard.types?.contains(.fileURL) == true }
    static func write(_ urls: [URL], move: Bool) {
        let board = FileClipboard.pasteboard
        board.clearContents()
        guard board.writeObjects(urls as [NSURL]) else { return }
        cut = move ? urls : []
        change = board.changeCount
    }
    static func read() -> [URL] {
        FileClipboard.pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    static func finishMove(_ count: Int, retry: [URL] = []) {
        if count == change && count == FileClipboard.pasteboard.changeCount {
            if !retry.isEmpty { write(retry, move: true); return }
            cut = []
            FileClipboard.pasteboard.clearContents()
        }
    }
}

struct RestorePoint {
    let original: URL
    let current: URL
    let device: dev_t
    let inode: ino_t
    init?(_ from: URL, _ to: URL) {
        var info = stat()
        guard from.path.utf8.elementsEqual(to.path.utf8) == false, lstat(to.path, &info) == 0 else { return nil }
        original = from
        current = to
        device = info.st_dev
        inode = info.st_ino
    }
    func restore() throws -> URL {
        var info = stat()
        guard lstat(current.path, &info) == 0, info.st_dev == device, info.st_ino == inode else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSURLErrorKey: current])
        }
        try Files.moveExclusive(current, to: original)
        return original
    }
}

// Edit commands must remain local to the text field inside a modal alert.
private final class NameField: NSTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard flags == .command || flags == .control, let editor = currentEditor() else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "a": editor.selectAll(nil)
        case "c": editor.copy(nil)
        case "x": editor.cut(nil)
        case "v": editor.paste(nil)
        case "z": editor.undoManager?.undo()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

extension ExplorerController {
    func alert(_ title: String, _ detail: String) {
        let dialog = NSAlert()
        dialog.messageText = title
        dialog.informativeText = detail
        dialog.addButton(withTitle: "OK")
        dialog.runModal()
    }

    func editName(_ item: FileItem? = nil, folder: Bool = true) {
        guard !busy, item != nil || writableLocation else { return }
        let target = visit.folder
        let dialog = NSAlert()
        dialog.messageText = item != nil ? "Rename" : folder ? "New folder" : "New text document"
        let suggestion = item?.name ?? Files.uniqueName(folder ? "New folder" : "New Text Document.txt", in: target)
        let field = NameField(string: suggestion)
        field.frame = NSRect(x: 0, y: 0, width: 325, height: 24)
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel("Name")
        dialog.accessoryView = field
        dialog.addButton(withTitle: item == nil ? "Create" : "Rename")
        dialog.addButton(withTitle: "Cancel")
        dialog.window.initialFirstResponder = field
        DispatchQueue.main.async {
            let base = (item?.isFolder ?? folder) ? suggestion : (suggestion as NSString).deletingPathExtension
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: base.utf16.count)
        }
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue
        do {
            let url: URL
            if let item {
                if name.utf8.elementsEqual(item.name.utf8) { return }
                url = try Files.rename(item.url, to: name)
                undoBatch = [RestorePoint(item.url, url)].compactMap { $0 }
                if sidebar.isPinned(item.url) {
                    sidebar.togglePin(item.url)
                    sidebar.togglePin(url)
                }
            } else {
                url = try folder ? Files.createFolder(in: target, name: name) : Files.createFile(in: target, name: name)
                undoBatch = []
            }
            tab.current.selection = [url]
            refresh()
            focus()
        } catch { alert("Couldn’t save “" + name + "”", error.localizedDescription) }
    }

    func compressSelection() {
        let urls = selected.map(\.url)
        guard writableLocation, let first = urls.first else { return }
        performBatch("Compressing", inputs: [first], recordUndo: false) { _ in try Files.compress(urls) }
    }

    func trashSelected() {
        let urls = Files.topLevel(selected.map(\.url))
        guard !urls.isEmpty, !busy else { return }
        let dialog = NSAlert()
        dialog.messageText = urls.count == 1 ? "Move “\(urls[0].lastPathComponent)” to the Trash?" : "Move \(urls.count) items to the Trash?"
        dialog.informativeText = "You can recover them from the Trash."
        dialog.addButton(withTitle: "Move to Trash")
        dialog.addButton(withTitle: "Cancel")
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        performBatch("Moving to Trash", inputs: urls, recordUndo: true) { try Files.trash($0) }
    }

    func transfer(_ urls: [URL], to folder: URL, move: Bool, pasteboard: Int? = nil) {
        guard !urls.isEmpty, !busy, folder.isFileURL else { return }
        performBatch(move ? "Moving" : "Copying", inputs: Files.topLevel(urls), recordUndo: move, pasteboard: pasteboard) { url in
            try Files.transfer(url, to: folder, move: move, keepBoth: true)
        }
    }

    func undo() {
        guard !busy, !undoBatch.isEmpty else { return }
        let batch = Array(undoBatch.reversed())
        performBatch("Restoring", inputs: batch.map(\.current), recordUndo: false, restoring: true) { item in
            guard let point = batch.first(where: { $0.current == item }) else { throw CocoaError(.fileNoSuchFile) }
            return try point.restore()
        }
    }

    private func performBatch(_ verb: String, inputs: [URL], recordUndo: Bool,
                              pasteboard: Int? = nil, restoring: Bool = false, operation: @escaping (URL) throws -> URL) {
        guard !busy else { return }
        busy = true
        let originalTab = tab
        operationStatus = "\(verb) \(inputs.count) item" + (inputs.count == 1 ? "…" : "s…")
        updateUI()
        DispatchQueue.global(qos: .userInitiated).async {
            var errors: [String] = []
            var changes: [RestorePoint] = []
            var failed: [URL] = []
            var outputs: [URL] = []
            for (i, url) in inputs.enumerated() {
                if inputs.count > 1, i % max(1, inputs.count / 100) == 0 {
                    DispatchQueue.main.async {
                        self.ui.status.status.stringValue = "\(verb) \(i+1) of \(inputs.count)    |    " + url.lastPathComponent
                    }
                }
                do {
                    let result = try operation(url)
                    outputs.append(result)
                    if recordUndo, let restore = RestorePoint(url, result) { changes.append(restore) }
                } catch {
                    failed.append(url)
                    errors.append(url.lastPathComponent + " · " + error.localizedDescription)
                }
            }
            DispatchQueue.main.async { [outputs, errors, changes, failed] in
                self.busy = false
                if restoring {
                    let retry = Set(failed)
                    self.undoBatch.removeAll { !retry.contains($0.current) }
                } else if !outputs.isEmpty { self.undoBatch = changes }
                if let pasteboard { FileClipboard.finishMove(pasteboard, retry: failed) }
                if originalTab === self.tab && !outputs.isEmpty {
                    self.tab.current.selection = outputs.filter {
                        $0.deletingLastPathComponent().path == self.visit.folder.path
                    }
                }
                self.refresh()
                self.updateClipboard()
                if !errors.isEmpty {
                    self.alert("Couldn’t finish \(errors.count) of \(inputs.count) items", errors.prefix(6).joined(separator: "\n"))
                }
            }
        }
    }

    func updateClipboard() {
        browser.cutURLs = Set(FileClipboard.cutURLs)
        tools.paste.isEnabled = writableLocation && FileClipboard.canPaste
    }
    func copy(_ move: Bool) {
        let urls = selected.map(\.url)
        guard !urls.isEmpty, !busy else { return }
        FileClipboard.write(urls, move: move)
        updateClipboard()
    }
    func copyPath() {
        let urls = selected.isEmpty ? [visit.folder] : selected.map(\.url)
        guard urls.first?.isFileURL == true else { return }
        let board = FileClipboard.pasteboard
        board.clearContents()
        board.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
        updateClipboard()
    }
    func paste() {
        guard writableLocation else { return }
        let cut = FileClipboard.cutURLs
        let urls = cut.isEmpty ? FileClipboard.read() : cut
        transfer(urls, to: visit.folder, move: !cut.isEmpty, pasteboard: cut.isEmpty ? nil : FileClipboard.pasteboard.changeCount)
    }
    func properties() {
        let items = selected
        guard let item = items.first, items.count == 1 else { return }
        let dialog = NSAlert()
        dialog.messageText = item.name
        dialog.icon = Icons.image(item.url, size: 64)
        var lines = [item.kind, item.url.path]
        if let size = item.size {
            lines.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file) + " (\(size.formatted()) bytes)")
        }
        if let info = try? item.url.resourceValues(forKeys: [.creationDateKey, .isWritableKey]) {
            if let created = info.creationDate { lines.append("Created " + created.formatted()) }
            if let modified = item.modified { lines.append("Modified " + modified.formatted()) }
            if let writable = info.isWritable { lines.append(writable ? "Read and write" : "Read only") }
        }
        dialog.informativeText = lines.joined(separator: "\n\n")
        dialog.addButton(withTitle: "OK")
        dialog.addButton(withTitle: "Copy path")
        if dialog.runModal() == .alertSecondButtonReturn { copyPath() }
    }
    func share() {
        guard !selected.isEmpty else { return }
        NSSharingServicePicker(items: selected.map(\.url)).show(relativeTo: tools.share.bounds, of: tools.share, preferredEdge: .minY)
    }
}
