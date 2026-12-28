import AppKit
import NetFS

extension DriveList {
    static func entry(for url: URL) -> Entry? {
        if let share = NetworkShare.saved().first(where: { $0.url == url }) {
            return snapshot().first { $0.source.map(share.matches) ?? false }
        }
        guard url.onExternalVolume, url.pathComponents.count == 3 else { return nil }
        return snapshot().first { $0.root.path == url.path }
    }
}

extension URL {
    func belongs(to root: URL) -> Bool {
        guard isFileURL && root.isFileURL else { return false }
        return path == root.path || path.hasPrefix(root.path + "/")
    }
}

/// Reconnect only drives that were both in use and explicitly remembered.
/// A wake never prompts for credentials, changes the active tab or replays I/O.
@MainActor final class WakeDrives {
    static let shared = WakeDrives()
    private var pending: [URL: NetworkShare] = [:]
    private var requests: [URL: AsyncRequestID] = [:]
    private var generation = UUID()

    func prepare(_ urls: [URL]) {
        cancel()
        let saved = NetworkShare.saved()
        for entry in DriveList.snapshot() {
            guard let origin = entry.source, urls.contains(where: { $0.belongs(to: entry.root) }),
                  let share = saved.first(where: { $0.matches(origin) }) else { continue }
            pending[entry.root] = share
        }
    }

    func cancel() {
        generation = UUID()
        for request in requests.values { NetFSMountURLCancel(request) }
        requests.removeAll()
        pending.removeAll()
    }

    func wake() {
        let token = generation
        for delay in [2.0, 12, 35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.generation == token else { return }
                self.recover()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 65) { [weak self] in
            guard self?.generation == token else { return }
            self?.cancel()
        }
    }

    func recover() {
        let token = generation
        let mounts = DriveList.snapshot()
        for (root, share) in pending where requests[root] == nil {
            guard NetworkShare.saved().contains(share) else { pending[root] = nil; continue }
            if let mounted = mounts.first(where: { $0.source.map(share.matches) ?? false }) {
                ready(root, at: mounted.root)
                continue
            }
            var handle: AsyncRequestID?
            let options = NSMutableDictionary(dictionary: ["UIOption": "NoUI"])
            if share.guest { options["Guest"] = true }
            let status = NetFSMountURLAsync(share.url as CFURL, nil, nil, nil, options,
                NetworkShare.mountOptions(), &handle, .main) { [weak self] code, _, points in
                let paths = points as? [String] ?? []
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { return }
                    self.requests[root] = nil
                    if (code == 0 || code == EEXIST), let path = paths.first, path.hasPrefix("/Volumes/") {
                        self.ready(root, at: URL(fileURLWithPath: path, isDirectory: true))
                    }
                }
            }
            if status == 0 { requests[root] = handle }
        }
    }

    private func ready(_ old: URL, at new: URL) {
        pending[old] = nil
        for controller in ExplorerController.openExplorers {
            for pane in controller.ui.panes {
                for tab in pane.tabs where tab.current.folder.belongs(to: old) {
                    let suffix = tab.current.folder.pathComponents.dropFirst(old.pathComponents.count)
                    if old.path != new.path {
                        tab.current = Visit(folder: suffix.reduce(new) { $0.appendingPathComponent($1, isDirectory: true) },
                                            query: tab.current.query, area: tab.current.searchArea)
                    }
                }
                if pane.visit.folder.belongs(to: new), controller.visiblePanes.contains(where: { $0 === pane }) {
                    controller.render(pane)
                }
            }
        }
    }
}

extension ExplorerController {
    static var openExplorers: [ExplorerController] {
        NSApp.windows.compactMap { $0.windowController as? ExplorerController }
    }

    func chooseDriveToEject() {
        let drives = DriveList.snapshot()
        guard !drives.isEmpty else { alert("No drives to eject", "Connect a drive or network share first."); return }
        let prompt = NSAlert()
        prompt.messageText = "Eject drive"
        prompt.informativeText = "Close files on the selected drive first. Explorer will keep your saved network connections."
        let choices = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 330, height: 28))
        for drive in drives { choices.addItem(withTitle: drive.root.lastPathComponent) }
        if let index = drives.firstIndex(where: { visit.folder.belongs(to: $0.root) }) { choices.selectItem(at: index) }
        prompt.accessoryView = choices
        prompt.addButton(withTitle: "Eject")
        prompt.addButton(withTitle: "Cancel")
        if prompt.runModal() == .alertFirstButtonReturn { eject(drives[choices.indexOfSelectedItem]) }
    }

    func eject(_ drive: DriveList.Entry) {
        let root = drive.root
        guard let current = DriveList.entry(for: root), current.source == drive.source, current.local == drive.local else { return }
        let hosts = Self.openExplorers
        guard !hosts.contains(where: { $0.busy }) else {
            alert("File operation in progress", "Wait for transfers to finish before ejecting a drive.")
            return
        }
        WakeDrives.shared.cancel()
        var suspended = Set<ObjectIdentifier>()
        for host in hosts {
            for p in host.ui.panes where p.visit.folder.belongs(to: root) || p.visit.folder.archive?.source.belongs(to: root) == true {
                p.stop()
                suspended.insert(ObjectIdentifier(p))
                p.loading = true
                p.setMessage("Ejecting drive…")
                if p === host.pane { host.ui.inspector.show([]) }
            }
        }
        let stopped = suspended
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try NSWorkspace.shared.unmountAndEjectDevice(at: root) }
            DispatchQueue.main.async {
                for host in Self.openExplorers {
                    for p in host.ui.panes {
                        for tab in p.tabs where tab.current.folder.belongs(to: root) || tab.current.folder.archive?.source.belongs(to: root) == true {
                            if case .success = result { tab.go(Visit(folder: Locations.computer)) }
                        }
                        if stopped.contains(ObjectIdentifier(p)) && p.message.stringValue == "Ejecting drive…" { host.render(p) }
                    }
                    host.sidebar.refresh(hidden: host.hidden)
                }
                if case .failure(let error) = result { self?.alert("Couldn’t eject " + root.lastPathComponent, error.localizedDescription) }
            }
        }
    }
}

extension NetworkShare {
    static func mountOptions() -> NSMutableDictionary {
        NSMutableDictionary(dictionary: ["SoftMount": true])
    }
}
