import AppKit

/// Keep one tab per parent, preserving the order in which the caller supplied
/// the files. Revealing a package never launches it or opens its contents.
struct RevealGroup {
    let folder: URL
    var files: [URL]

    static func groups(for urls: [URL], revealFolders: Bool) -> [Self] {
        var groups: [Self] = []
        var indexes: [String: Int] = [:]
        var seen = Set<String>()
        for url in urls where url.isFileURL && url.path.hasPrefix("/") && seen.insert(url.path).inserted {
            let openInside = url.path == "/" || (!revealFolders && url.hasDirectoryPath)
            let folder = openInside ? url : url.deletingLastPathComponent()
            let key = folder.path
            if indexes[key] == nil {
                indexes[key] = groups.count
                groups.append(Self(folder: folder, files: []))
            }
            if !openInside, let i = indexes[key] { groups[i].files.append(url) }
        }
        return groups
    }
}

/// The global preference is changed exclusively by a confirmed user action.
/// Save the previous choice locally. Never replace a subsequent third-party
/// choice when the user wants to undo their change.
struct ViewerPreference {
    var identifier: String
    var read: () -> String?
    var write: (String?) -> Bool
    var defaults: UserDefaults
    private let previousKey = "Explorer.previousViewer"

    var active: Bool { !identifier.isEmpty && read() == identifier }
    func set(_ enabled: Bool) -> Bool {
        guard !identifier.isEmpty else { return false }
        let value = read()
        if enabled {
            guard value != identifier else { return true }
            defaults.set(value, forKey: previousKey)
            return write(identifier)
        }
        guard value == identifier else { return false }
        guard write(defaults.string(forKey: previousKey)) else { return false }
        defaults.removeObject(forKey: previousKey)
        return true
    }
}

@MainActor enum FinderBridge {
    static let viewer = ViewerPreference(identifier: Bundle.main.bundleIdentifier ?? "", read: {
        CFPreferencesCopyValue("NSFileViewer" as CFString, kCFPreferencesAnyApplication,
                               kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String
    }, write: { value in
        CFPreferencesSetValue("NSFileViewer" as CFString, value as CFString?, kCFPreferencesAnyApplication,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }, defaults: .standard)

    static func show(_ urls: [URL]) {
        // Sending another general reveal while we're the viewer would loop
        // straight back to Explorer. Target Finder's own folder handler.
        if viewer.active, let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") {
            let folders = RevealGroup.groups(for: urls, revealFolders: true).map(\.folder)
            NSWorkspace.shared.open(folders, withApplicationAt: finder, configuration: .init()) { _, error in
                if let error { DispatchQueue.main.async { NSApp.presentError(error) } }
            }
        } else { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }
}

extension ExplorerApp {
    @objc func toggleViewer(_ item: NSMenuItem) {
        let option = FinderBridge.viewer
        let enable = !option.active
        let prompt = NSAlert()
        prompt.messageText = enable ? "Handle “Show in Finder” in File Explorer?" : "Restore the previous file viewer?"
        prompt.informativeText = enable
            ? "Changes the file viewer preference for this Mac account. Compatible apps can reveal files here. Finder still handles the desktop. To undo, turn this off before uninstalling. Some apps require a restart or always use Finder."
            : "Future requests will use your previous viewer or the macOS default. Restart other apps if necessary."
        prompt.addButton(withTitle: enable ? "Use File Explorer" : "Restore")
        prompt.addButton(withTitle: "Cancel")
        guard prompt.runModal() == .alertFirstButtonReturn else { return }
        if !option.set(enable) || option.active != enable {
            let error = NSAlert()
            error.messageText = "macOS could not apply the file viewer preference."
            error.runModal()
        }
        item.state = option.active ? .on : .off
    }

    @objc func revealInExplorer(_ board: NSPasteboard, userData: String?,
                                error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !files.isEmpty else {
            error.pointee = "Select files or folders to reveal."
            return
        }
        receive(files, revealFolders: true)
    }
}

extension ExplorerWindow: NSServicesMenuRequestor {
    private var serviceFiles: [URL] {
        guard attachedSheet == nil, !(firstResponder is NSTextView),
              let controller = windowController as? ExplorerController else { return [] }
        return controller.selected.map(\.url).filter(\.isFileURL)
    }

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        if sendType == .fileURL, returnType == nil, !serviceFiles.isEmpty { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func writeSelection(to board: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let urls = serviceFiles
        guard types.contains(.fileURL), !urls.isEmpty else { return false }
        board.clearContents()
        return board.writeObjects(urls as [NSURL])
    }
}

extension ExplorerController {
    var terminalFolder: URL? {
        if selected.count == 1, selected[0].isFolder, selected[0].url.isFileURL { return selected[0].url }
        return visit.folder.isFileURL ? visit.folder : nil
    }
    func openTerminal() {
        guard let folder = terminalFolder, let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
        else { NSSound.beep(); return }
        // Pass a folder URL directly. No path is evaluated as a shell command.
        NSWorkspace.shared.open([folder], withApplicationAt: terminal, configuration: .init()) { _, error in
            if let error { DispatchQueue.main.async { NSApp.presentError(error) } }
        }
    }
}
