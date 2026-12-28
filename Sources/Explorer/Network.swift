import AppKit
import NetFS

struct NetworkShare: Equatable {
    let url: URL
    let guest: Bool

    init?(_ path: String, guest: Bool = false) {
        var raw = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("\\\\") || raw.hasPrefix("//") {
            raw = "smb:" + raw.replacingOccurrences(of: "\\", with: "/")
        }
        guard !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              var parts = URLComponents(string: raw), let scheme = parts.scheme?.lowercased(),
              ["smb", "https", "http"].contains(scheme),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil, parts.query == nil,
              !(parts.port.map { !(1...65535).contains($0) } ?? false),
              !parts.percentEncodedPath.lowercased().contains("%2f"),
              !parts.path.contains("\\"), !parts.path.contains("\0") else { return nil }
        let pieces = parts.path.split(separator: "/")
        guard scheme != "smb" || !pieces.isEmpty, !pieces.contains("."), !pieces.contains("..") else { return nil }
        parts.scheme = scheme
        parts.host = host.lowercased()
        parts.path = "/" + pieces.joined(separator: "/")
        guard let url = parts.url else { return nil }
        self.url = url
        // Never request or send account details over cleartext WebDAV.
        self.guest = guest || scheme == "http"
    }

    var title: String {
        let path = url.path
        return (url.host ?? "") + (url.port.map { ":" + String($0) } ?? "") + (path == "/" ? "" : path)
    }

    func matches(_ mounted: URL) -> Bool {
        guard var components = URLComponents(url: mounted, resolvingAgainstBaseURL: false) else { return false }
        components.user = nil
        components.password = nil
        guard let string = components.string, let candidate = NetworkShare(string) else { return false }
        return candidate.url == url
    }

    static let changed = Notification.Name("Explorer.networkChanged")
    private static let key = "Explorer.networkShares"
    static func saved(_ store: UserDefaults = .standard) -> [NetworkShare] {
        (store.array(forKey: key) as? [[String: String]] ?? []).compactMap {
            NetworkShare($0["location"] ?? "", guest: $0["guest"] == "1")
        }
    }

    func remember(_ remember: Bool, in store: UserDefaults = .standard) {
        var items = Self.saved(store).filter { $0.url != url }
        if remember { items.insert(self, at: 0) }
        store.set(items.map { ["location": $0.url.absoluteString, "guest": $0.guest ? "1" : "0"] }, forKey: Self.key)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}

@MainActor final class NetworkConnection {
    private var request: AsyncRequestID?
    private var timeout: DispatchWorkItem?
    private var completed = false
    private weak var owner: ExplorerController?
    private let progress = NSAlert()
    private let share: NetworkShare
    private let newTab: Bool

    init(_ share: NetworkShare, owner: ExplorerController, newTab: Bool) {
        self.share = share
        self.owner = owner
        self.newTab = newTab
    }

    func start() {
        guard let window = owner?.window else { return }
        progress.messageText = "Connecting to " + share.title
        progress.informativeText = share.guest ? "Connecting as a guest…" : "Use the macOS sign-in prompt if asked."
        progress.addButton(withTitle: "Cancel")
        progress.beginSheetModal(for: window) { [weak self] _ in self?.cancel() }
        // Both querying a remote volume and waiting for authentication can
        // stall. Keep those operations off the app's main thread.
        let check = share
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let existing = Self.mounted(check)
            DispatchQueue.main.async { [weak self] in
                guard let self, !completed else { return }
                if let existing { finish(existing) } else { mount() }
            }
        }
        let timer = DispatchWorkItem { [weak self] in
            self?.cancel("Connection timed out. Check the server address and your network, then try again.")
        }
        timeout = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: timer)
    }

    private nonisolated static func mounted(_ share: NetworkShare) -> URL? {
        DriveList.snapshot().first { entry in
            entry.source.map(share.matches) ?? false
        }?.root
    }

    private func mount() {
        let options = NSMutableDictionary()
        options["UIOption"] = share.guest ? "NoUI" : "AllowUI"
        if share.guest { options["Guest"] = true }
        let status = NetFSMountURLAsync(share.url as CFURL, nil, nil, nil, options, NetworkShare.mountOptions(), &request, .main) {
            [weak self] status, _, points in
            let paths = points as? [String] ?? []
            DispatchQueue.main.async { [weak self] in
                guard let self, !completed else { return }
                request = nil
                if status == 0 || status == EEXIST, let path = paths.first, path.hasPrefix("/") {
                    finish(URL(fileURLWithPath: path, isDirectory: true))
                } else if status == EEXIST, let existing = Self.mounted(share) { finish(existing) }
                else { fail(status) }
            }
        }
        if status != 0 { request = nil; fail(status) }
    }

    private func fail(_ code: Int32) {
        if code == -128 { finish(nil); return }
        let detail = code > 0 ? String(cString: strerror(code)) : "macOS returned error \(code)."
        finish(nil, error: detail + "\nCheck the server, share name and sign-in method, then try again.")
    }

    func cancel(_ message: String? = nil) {
        guard !completed else { return }
        if let request { NetFSMountURLCancel(request) }
        request = nil
        finish(nil, error: message)
    }

    private func finish(_ directory: URL?, error: String? = nil) {
        guard !completed else { return }
        completed = true
        timeout?.cancel()
        guard let owner else { return }
        if let window = progress.window.sheetParent { window.endSheet(progress.window) }
        owner.connection = nil
        if directory == nil { owner.sidebar.select(owner.visit.folder) }
        if let error { owner.alert("Couldn’t connect to " + share.title, error) }
        if let directory {
            owner.sidebar.refresh(hidden: owner.hidden)
            if newTab { owner.newTab(directory) } else { owner.navigate(directory) }
        }
    }
}

extension ExplorerController {
    func showNetwork(_ suggested: String = "", inNewTab: Bool = false) {
        guard connection == nil else { return }
        let dialog = NSAlert()
        dialog.messageText = "Map network drive"
        dialog.informativeText = "Enter a server such as smb://nas to list shares, or enter a full SMB, Windows or WebDAV path. macOS handles sign-in."
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 150))
        let saved = NetworkShare.saved()
        let list = NSPopUpButton(frame: NSRect(x: -2, y: 119, width: 322, height: 29))
        list.addItem(withTitle: "New connection")
        for item in saved { list.addItem(withTitle: item.url.absoluteString) }
        list.setAccessibilityLabel("Saved network drives")
        let field = NameField(string: suggested)
        field.frame = NSRect(x: 0, y: 82, width: 416, height: 26)
        field.placeholderString = #"smb://server/share or \\server\share"#
        field.setAccessibilityLabel("Network address")
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        let remember = NSButton(checkboxWithTitle: "Remember in the navigation pane", target: nil, action: nil)
        let guest = NSButton(checkboxWithTitle: "Connect as guest", target: nil, action: nil)
        remember.frame = NSRect(x: 0, y: 46, width: 390, height: 24)
        guest.frame = NSRect(x: 0, y: 16, width: 390, height: 24)
        remember.state = suggested.isEmpty ? .on : .off
        let forget = NSButton(title: "Forget", target: nil, action: nil)
        forget.frame = NSRect(x: 322, y: 118, width: 98, height: 32)
        forget.isEnabled = false
        let handler = NetworkSelection()
        handler.choose = {
            let n = list.indexOfSelectedItem - 1
            forget.isEnabled = saved.indices.contains(n)
            let selected = saved.indices.contains(n) ? saved[n] : nil
            field.stringValue = selected?.url.absoluteString ?? ""
            remember.state = .on
            guest.state = selected?.guest == true ? .on : .off
        }
        handler.remove = {
            let n = list.indexOfSelectedItem - 1
            guard saved.indices.contains(n) else { return }
            saved[n].remember(false)
            NSApp.stopModal(withCode: .alertThirdButtonReturn)
        }
        list.target = handler
        list.action = #selector(NetworkSelection.selectionChanged)
        forget.target = handler
        forget.action = #selector(NetworkSelection.forget)
        [list, field, remember, guest, forget].forEach(content.addSubview)
        dialog.accessoryView = content
        dialog.addButton(withTitle: "Connect")
        dialog.addButton(withTitle: "Cancel")
        dialog.window.initialFirstResponder = field
        let response = withExtendedLifetime(handler) { dialog.runModal() }
        guard response == .alertFirstButtonReturn else { sidebar.select(visit.folder); return }
        if let server = ShareDiscovery.server(field.stringValue) {
            browseShares(server, guest: guest.state == .on, remember: remember.state == .on, inNewTab: inNewTab)
            return
        }
        guard let share = NetworkShare(field.stringValue, guest: guest.state == .on) else {
            alert("Check the network address", "Use a share such as smb://nas/Photos. Leave usernames, passwords and query parameters out of the address.")
            return
        }
        if remember.state == .on { share.remember(true) }
        connect(share, inNewTab: inNewTab)
    }

    func connect(_ share: NetworkShare, inNewTab: Bool) {
        guard connection == nil else { return }
        connection = NetworkConnection(share, owner: self, newTab: inNewTab)
        connection?.start()
    }

    func openPlace(_ url: URL, inNewTab: Bool) {
        if url == Locations.gallery { showGallery(); sidebar.select(visit.folder); return }
        if url == Locations.trash { showTrash(); sidebar.select(visit.folder) }
        else if url == Locations.network { showNetwork(inNewTab: inNewTab) }
        else if let saved = NetworkShare.saved().first(where: { $0.url == url }) {
            connect(saved, inNewTab: inNewTab)
        } else if inNewTab { newTab(url) } else { navigate(url) }
    }
}

@MainActor private final class NetworkSelection: NSObject {
    var choose: (() -> Void)?
    var remove: (() -> Void)?
    @objc func selectionChanged() { choose?() }
    @objc func forget() { remove?() }
}
