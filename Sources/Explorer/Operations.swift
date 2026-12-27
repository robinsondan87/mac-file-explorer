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

// Edit commands must remain local to the text field inside a modal alert.
final class NameField: NSTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard let editor = currentEditor() else { return super.performKeyEquivalent(with: event) }
        let key = event.charactersIgnoringModifiers?.lowercased()
        if (flags == [.command, .shift] || flags == [.control, .shift]) && key == "z" {
            editor.undoManager?.redo()
            return true
        }
        guard flags == .command || flags == .control else { return super.performKeyEquivalent(with: event) }
        switch key {
        case "a": editor.selectAll(nil)
        case "c": editor.copy(nil)
        case "x": editor.cut(nil)
        case "v": editor.paste(nil)
        case "z": editor.undoManager?.undo()
        case "y": editor.undoManager?.redo()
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
        guard !busy, item?.url.isFileURL ?? writableLocation else { return }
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
                if let change = RestorePoint(item.url, url) {
                    history.record([change], title: "Rename")
                    updateLocations([change])
                }
            } else {
                url = try folder ? Files.createFolder(in: target, name: name) : Files.createFile(in: target, name: name)
                history.recordCreated([url], title: folder ? "New Folder" : "New Text Document")
            }
            tab.current.selection = [url]
            refresh(allPanes: true)
            focus()
        } catch { alert("Couldn’t save “" + name + "”", error.localizedDescription) }
    }

    func compressSelection() {
        let urls = selected.map(\.url)
        guard writableLocation, let first = urls.first, urls.allSatisfy(\.isFileURL) else { return }
        performBatch("Compressing", inputs: [first], title: "Compress") { _, _ in
            let result = try Files.compress(urls)
            return (result, .created(result))
        }
    }

    func trashSelected() {
        let selection = selected.map(\.url)
        guard !selection.isEmpty, !busy, selection.allSatisfy(\.isFileURL) else { return }
        let urls = Files.topLevel(selection)
        let dialog = NSAlert()
        dialog.messageText = urls.count == 1 ? "Move “\(urls[0].lastPathComponent)” to the Trash?" : "Move \(urls.count) items to the Trash?"
        dialog.informativeText = "You can recover them from the Trash."
        dialog.addButton(withTitle: "Move to Trash")
        dialog.addButton(withTitle: "Cancel")
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        performBatch("Moving to Trash", inputs: urls, title: "Move to Trash") { _, url in
            let result = try Files.trash(url)
            return (result, .trashed(url, result))
        }
    }

    func transfer(_ urls: [URL], to folder: URL, move: Bool, pasteboard: Int? = nil) {
        guard !urls.isEmpty, !busy, folder.isFileURL, urls.allSatisfy(\.isFileURL) else { return }
        let requests = Files.topLevel(urls).map { TransferRequest(source: $0, folder: folder, move: move) }
        transfer(requests, title: move ? "Move" : "Copy", pasteboard: pasteboard)
    }

    func transfer(_ requests: [TransferRequest], title: String, pasteboard: Int? = nil) {
        guard !busy, !requests.isEmpty else { return }
        busy = true
        operationStatus = "Preparing " + title.lowercased() + "…"
        let visible = visiblePanes.map { ($0.tab, $0.visit.folder) }
        let progress = TransferPanel(title, owner: self)
        let job = TransferEngine(control: progress.control, resolve: { conflict in
            DispatchQueue.main.sync {
                self.resolveTransferConflict?(conflict) ?? progress.resolve(conflict)
            }
        }, progress: { update in
            DispatchQueue.main.async { progress.update(update) }
        })
        updateUI()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = job.run(requests)
            DispatchQueue.main.async {
                progress.finish()
                self.busy = false
                self.history.record(result.changes, title: title)
                self.updateLocations(result.changes)
                if let pasteboard { FileClipboard.finishMove(pasteboard, retry: result.retry) }
                self.reveal(result.outputs, in: visible)
                if !result.errors.isEmpty {
                    self.alert("Couldn’t finish the transfer", result.errors.prefix(6).joined(separator: "\n"))
                }
            }
        }
    }

    private func reveal(_ outputs: [URL], in visible: [(ExplorerTab, URL)]) {
        for (tab, folder) in visible where folder.isFileURL && tab.current.folder == folder && !tab.current.searching {
            let created = outputs.filter { $0.deletingLastPathComponent().path == folder.path }
            if !created.isEmpty { tab.current.selection = created }
        }
        refresh(allPanes: true)
        updateClipboard()
    }

    func undo() { replay(.undo) }
    func redo() { replay(.redo) }

    private func replay(_ direction: FileHistory.Direction) {
        guard !busy, let batch = history.next(direction) else { return }
        let verb = direction == .undo ? "Undoing" : "Redoing"
        performBatch(verb, inputs: batch.points.map(\.current), title: batch.title, replay: direction) { index, _ in
            let point = batch.points[index]
            let result = try point.restore()
            return (result, point.inverse(at: result))
        }
    }

    /// A successful operation returns the actual path and its inverse. Collect
    /// these together off the main thread, including metadata for copied trees.
    private func performBatch(_ verb: String, inputs: [URL], title: String,
                              replay: FileHistory.Direction? = nil,
                              operation: @escaping (Int, URL) throws -> (URL, RestorePoint?)) {
        guard !busy else { return }
        busy = true
        let visible = visiblePanes.map { ($0.tab, $0.visit.folder) }
        operationStatus = "\(verb) \(inputs.count) item" + (inputs.count == 1 ? "…" : "s…")
        updateUI()
        DispatchQueue.global(qos: .userInitiated).async {
            var errors: [String] = []
            var changes: [RestorePoint] = []
            var failed: [Int] = []
            var outputs: [URL] = []
            for (i, url) in inputs.enumerated() {
                if inputs.count > 1, i % max(1, inputs.count / 100) == 0 {
                    DispatchQueue.main.async {
                        self.ui.status.status.stringValue = "\(verb) \(i+1) of \(inputs.count)    |    " + url.lastPathComponent
                    }
                }
                do {
                    let (result, inverse) = try operation(i, url)
                    outputs.append(result)
                    if let inverse { changes.append(inverse) }
                } catch {
                    failed.append(i)
                    errors.append(url.lastPathComponent + " · " + error.localizedDescription)
                }
            }
            DispatchQueue.main.async { [outputs, errors, changes, failed] in
                if let replay, let batch = self.history.next(replay) {
                    let retry = errors.isEmpty || self.keepForRetry(errors) ? failed.map { batch.points[$0] } : []
                    self.history.finish(replay, inverses: changes, retry: retry)
                } else {
                    self.history.record(changes, title: title)
                }
                self.busy = false
                self.updateLocations(changes)
                self.reveal(outputs, in: visible)
                if replay == nil && !errors.isEmpty {
                    self.alert("Couldn’t finish \(errors.count) of \(inputs.count) items", errors.prefix(6).joined(separator: "\n"))
                }
            }
        }
    }

    /// A missing file or occupied name can sometimes be fixed. Let the user
    /// skip a failed step when it would otherwise block all earlier history.
    private func keepForRetry(_ errors: [String]) -> Bool {
        let dialog = NSAlert()
        dialog.messageText = "Couldn’t restore \(errors.count) " + (errors.count == 1 ? "item" : "items")
        dialog.informativeText = errors.prefix(6).joined(separator: "\n")
            + "\n\nKeep the failed changes in history to try again, or skip them to continue."
        dialog.addButton(withTitle: "Keep in History")
        dialog.addButton(withTitle: "Skip Failed Items")
        return dialog.runModal() == .alertFirstButtonReturn
    }

    func updateLocations(_ changes: [RestorePoint]) {
        let moves = changes.compactMap(\.relocation)
        guard !moves.isEmpty else { return }
        func relocated(_ url: URL) -> URL {
            guard url.isFileURL else { return url }
            for (from, to) in moves {
                if url.path == from.path { return to }
                if url.path.hasPrefix(from.path + "/") {
                    let parts = url.pathComponents.dropFirst(from.pathComponents.count)
                    return to.appendingPathComponent(parts.joined(separator: "/"), isDirectory: url.hasDirectoryPath)
                }
            }
            return url
        }
        let previous = recent
        let updated = previous.map(relocated)
        if previous != updated { recent = updated }
        for pin in sidebar.pinned {
            let next = relocated(pin)
            guard next.path != pin.path else { continue }
            sidebar.togglePin(pin)
            if !sidebar.isPinned(next) { sidebar.togglePin(next) }
        }
    }

    func updateClipboard() {
        let cut = Set(FileClipboard.cutURLs)
        for browser in allBrowsers { browser.cutURLs = cut }
        tools.paste.isEnabled = writableLocation && FileClipboard.canPaste
    }
    func copy(_ move: Bool) {
        let urls = selected.map(\.url)
        guard !urls.isEmpty, !busy, urls.allSatisfy(\.isFileURL) else { return }
        FileClipboard.write(urls, move: move)
        updateClipboard()
    }
    func copyPath() {
        let urls = selected.isEmpty ? [visit.folder] : selected.map(\.url)
        guard urls.allSatisfy(\.isFileURL) else { return }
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
        if item.url.isFileURL, let info = try? item.url.resourceValues(forKeys: [.creationDateKey, .isWritableKey]) {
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
        guard !selected.isEmpty, selected.allSatisfy({ $0.url.isFileURL }) else { return }
        NSSharingServicePicker(items: selected.map(\.url)).show(relativeTo: tools.share.bounds, of: tools.share, preferredEdge: .minY)
    }
}
