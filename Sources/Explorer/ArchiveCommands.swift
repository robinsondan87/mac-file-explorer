import AppKit

extension ExplorerController {
    func compressionMenuItem(enabled: Bool) -> NSMenuItem {
        let parent = ActionItem("Compress to", icon: "doc.zipper", enabled: enabled) { }
        parent.submenu = NSMenu(ArchiveFormat.allCases.map { format in
            ActionItem(format.rawValue + " file", enabled: enabled) { [weak self] in
                self?.compressSelection(format)
            }
        })
        return parent
    }

    var selectedArchive: URL? {
        if let archive = visit.folder.archive { return archive.source }
        guard selected.count == 1, let item = selected.first,
              !item.isFolder, item.url.isFileURL, ArchiveReader.supports(item.url) else { return nil }
        return item.url
    }

    func extractionMenu() -> NSMenu {
        let menu = NSMenu([])
        if visit.inArchive && !selected.isEmpty {
            menu.addItem(ActionItem("Extract selected items…", icon: "square.and.arrow.down", enabled: !busy) {
                self.chooseExtractionFolder(all: false)
            })
            if ui.split && ui.other.visit.folder.isFileURL && !ui.other.visit.searching {
                menu.addItem(ActionItem("Extract to other pane", icon: "rectangle.split.2x1", enabled: !busy) {
                    self.sendAcross(move: false)
                })
            }
        }
        menu.addItem(ActionItem("Extract all…", icon: "doc.zipper", enabled: !busy) {
            self.chooseExtractionFolder(all: true)
        })
        return menu
    }

    func archiveMenu() -> NSMenu {
        let menu = extractionMenu()
        if selected.count == 1, let entry = selected.first {
            menu.insertItem(ActionItem(entry.isFolder ? "Open" : "Preview", icon: entry.isFolder ? "folder" : "eye") {
                self.open(entry)
            }, at: 0)
            if entry.isFolder {
                menu.insertItem(ActionItem("Open in new tab", icon: "plus.square") { self.newTab(entry.url) }, at: 1)
                menu.insertItem(ActionItem("Open in other pane", icon: "rectangle.split.2x1") { self.openOpposite(entry.url) }, at: 2)
            }
        }
        if let archive = visit.folder.archive {
            menu.addItem(.separator())
            menu.addItem(ActionItem("Open archive location", icon: "folder") {
                self.navigate(archive.source.deletingLastPathComponent(), selecting: [archive.source])
            })
        }
        return menu
    }

    func chooseExtractionFolder(all: Bool) {
        guard let source = selectedArchive, !busy else { return }
        let paths = all ? [] : selected.compactMap { $0.url.archive?.path }
        guard all || !paths.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.title = all ? "Extract all" : "Extract selected items"
        panel.message = "Choose a destination for “\(source.lastPathComponent)”. Existing files will be kept."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Extract"
        panel.directoryURL = ui.split && ui.other.visit.folder.isFileURL ? ui.other.visit.folder : source.deletingLastPathComponent()
        if panel.runModal() == .OK, let folder = panel.url {
            extract(source, paths: paths, to: folder)
        }
    }

    func extractSelected(to folder: URL) {
        guard let archive = visit.folder.archive else { return }
        let paths = selected.compactMap { $0.url.archive?.path }
        guard !paths.isEmpty else { return }
        extract(archive.source, paths: paths, to: folder)
    }

    func extract(_ source: URL, paths: [String], to destination: URL) {
        guard !busy, destination.isFileURL else { return }
        busy = true
        operationStatus = "Extracting " + source.lastPathComponent + "…"
        let original = tab
        updateUI()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { () -> ([URL], [RestorePoint], String?) in
                let outputs: [URL]
                var warning: String?
                do {
                    outputs = try ArchiveLocation(source: source).reader().extract(paths, to: destination)
                } catch let partial as ArchivePartialExtraction {
                    outputs = partial.outputs
                    warning = partial.localizedDescription
                }
                return (outputs, FileHistory.createdChanges(outputs), warning)
            }
            DispatchQueue.main.async {
                self.busy = false
                do {
                    let (outputs, changes, warning) = try result.get()
                    self.history.record(changes, title: "Extract")
                    if let visible = self.visiblePanes.first(where: {
                        $0.visit.folder.isFileURL && !$0.visit.searching && $0.visit.folder.path == destination.path
                    }) {
                        visible.tab.current.selection = outputs
                    } else if self.tab === original && !outputs.isEmpty {
                        self.newTab(destination)
                        self.tab.current.selection = outputs
                    }
                    self.refresh(allPanes: true)
                    if let warning { self.alert("Some items couldn’t be extracted", warning) }
                } catch {
                    self.refresh(allPanes: true)
                    self.alert("Couldn’t extract “" + source.lastPathComponent + "”", error.localizedDescription)
                }
            }
        }
    }
}
