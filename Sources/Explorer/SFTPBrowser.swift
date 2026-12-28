import AppKit

private final class SFTPWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let browser = windowController as? SFTPBrowser, attachedSheet == nil else {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags.intersection([.option, .shift, .command, .control])
        if flags == .command || flags == .control {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w": performClose(nil)
            case "l": browser.focusAddress()
            case "r": browser.refresh()
            case "c", "x", "v", "a":
                guard let editor = firstResponder as? NSTextView else { return true }
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "c": editor.copy(nil)
                case "v": editor.paste(nil)
                case "x": editor.cut(nil)
                default: editor.selectAll(nil)
                }
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        if flags == .option && event.keyCode == 126 { browser.up(); return true }
        if flags.isEmpty {
            if event.keyCode == 53 { browser.escape(); return true }
            if event.keyCode == 96 { browser.refresh(); return true }
            if !(firstResponder is NSTextView) {
                if event.keyCode == 36 || event.keyCode == 76 { browser.openItem(); return true }
                if event.keyCode == 51 { browser.back(); return true }
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class SFTPBrowser: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private static var shared: SFTPBrowser?
    static var isBusy: Bool { shared?.active != nil }

    static func open(_ initial: String = "") {
        let browser = shared ?? SFTPBrowser()
        shared = browser
        browser.showWindow(nil)
        browser.window?.makeKeyAndOrderFront(nil)
        guard !isBusy, browser.window?.attachedSheet == nil else { return }
        if initial.isEmpty { browser.focusAddress() }
        else {
            browser.address.stringValue = initial
            browser.connect()
        }
    }

    static func showBusy() {
        shared?.window?.makeKeyAndOrderFront(nil)
        shared?.warn("SFTP operation in progress", "Wait for completion, or click Cancel in SFTP Browser before quitting.")
    }

    private let profiles = NSPopUpButton()
    private let save = NSButton(title: "Save Profile…", target: nil, action: nil)
    private let forget = NSButton(title: "Forget", target: nil, action: nil)
    private let address = NameField(string: "")
    private let backButton = NSButton()
    private let upButton = NSButton()
    private let reloadButton = NSButton()
    private let connectButton = NSButton(title: "Connect", target: nil, action: nil)
    private let list = NSTableView()
    private let status = label("", 12, .secondaryLabelColor)
    private let empty = label("", 14, .secondaryLabelColor)
    private let download = NSButton(title: "Download…", target: nil, action: nil)
    private let upload = NSButton(title: "Upload…", target: nil, action: nil)
    private let stop = NSButton(title: "Cancel", target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private var active: SFTPClient?
    private var saved = [SFTPProfile]()
    private var history = [SFTPAddress]()
    private var listing: SFTPListing?
    private var selected: SFTPEntry? {
        guard let listing, listing.entries.indices.contains(list.selectedRow) else { return nil }
        return listing.entries[list.selectedRow]
    }
    private var connected: Bool {
        guard let listing else { return false }
        return address.stringValue == listing.location.string
    }

    init() {
        let window = SFTPWindow(contentRect: NSRect(x: 0, y: 0, width: 808, height: 512),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                backing: .buffered, defer: false)
        super.init(window: window)
        window.delegate = self
        window.title = "SFTP Browser"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 715, height: 385)
        window.center()

        let root = window.contentView!
        let top = NSVisualEffectView()
        top.material = .headerView
        top.blendingMode = .withinWindow
        let badge = NSImageView(image: Icons.symbol("lock.shield", color: .secondaryLabelColor, size: 16))
        let hint = label("Verified SSH hosts  ·  Key authentication", 12, .secondaryLabelColor)
        profiles.setAccessibilityLabel("SFTP profiles")
        profiles.target = self
        profiles.action = #selector(selectProfile)
        let buttons: [(NSButton, Selector)] = [
            (save, #selector(saveProfile)), (forget, #selector(forgetProfile)), (connectButton, #selector(connect)),
            (download, #selector(downloadItem)), (upload, #selector(uploadItem)), (stop, #selector(cancel))
        ]
        for (button, action) in buttons { button.target = self; button.action = action }
        let navigation: [(NSButton, String, String, Selector)] = [
            (backButton, "arrow.left", "Back", #selector(back)),
            (upButton, "arrow.up", "Parent folder", #selector(up)),
            (reloadButton, "arrow.clockwise", "Refresh", #selector(refresh))
        ]
        for (button, symbol, name, action) in navigation {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)
            button.title = ""
            button.bezelStyle = .texturedRounded
            button.setAccessibilityLabel(name)
            button.toolTip = name
            button.target = self
            button.action = action
        }
        address.placeholderString = "sftp://user@server:22/folder or SSH alias"
        address.setAccessibilityLabel("SFTP address")
        address.usesSingleLineMode = true
        address.cell?.isScrollable = true
        address.controlSize = .large
        // A field's end-editing action can also fire during focus changes,
        // including selectText after opening a profile. Only Return submits.
        address.delegate = self
        let spacer = NSView()
        let first = NSStackView(views: [profiles, save, forget, spacer, badge, hint])
        let second = NSStackView(views: [backButton, upButton, reloadButton, address, connectButton])
        for row in [first, second] {
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 7
        }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        for (name, width) in [("Name", 398), ("Type", 95), ("Size", 98), ("Modified", 145)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(name))
            column.title = name
            column.width = CGFloat(width)
            column.minWidth = name == "Name" ? 160 : 70
            column.resizingMask = name == "Name" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            list.addTableColumn(column)
        }
        list.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        list.allowsColumnReordering = false
        list.usesAlternatingRowBackgroundColors = true
        list.rowHeight = 28
        list.delegate = self
        list.dataSource = self
        list.target = self
        list.doubleAction = #selector(openItem)
        list.setAccessibilityLabel("Remote files")
        scroll.documentView = list
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        status.lineBreakMode = .byTruncatingMiddle
        empty.alignment = .center
        empty.maximumNumberOfLines = 3
        empty.cell?.wraps = true
        for item in [top, first, second, scroll, empty, spinner, status, stop, upload, download] {
            root.addSubview(item)
            item.translatesAutoresizingMaskIntoConstraints = false
        }
        profiles.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            top.topAnchor.constraint(equalTo: root.topAnchor),
            top.heightAnchor.constraint(equalToConstant: 94),
            profiles.widthAnchor.constraint(equalToConstant: 210),
            first.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            first.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -15),
            first.centerYAnchor.constraint(equalTo: top.topAnchor, constant: 22),
            second.leadingAnchor.constraint(equalTo: first.leadingAnchor),
            second.trailingAnchor.constraint(equalTo: first.trailingAnchor),
            second.centerYAnchor.constraint(equalTo: top.topAnchor, constant: 63),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -56),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            empty.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -100),
            spinner.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 15),
            spinner.centerYAnchor.constraint(equalTo: download.centerYAnchor),
            status.leadingAnchor.constraint(equalTo: spinner.trailingAnchor, constant: 8),
            status.trailingAnchor.constraint(equalTo: stop.leadingAnchor, constant: -8),
            status.centerYAnchor.constraint(equalTo: download.centerYAnchor),
            stop.trailingAnchor.constraint(equalTo: upload.leadingAnchor, constant: -10),
            stop.centerYAnchor.constraint(equalTo: download.centerYAnchor),
            upload.trailingAnchor.constraint(equalTo: download.leadingAnchor, constant: -8),
            upload.centerYAnchor.constraint(equalTo: download.centerYAnchor),
            download.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: -28),
            download.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14)
        ])
        reloadProfiles()
        message("Choose a saved profile or enter an address.")
        update()
    }
    required init?(coder: NSCoder) { fatalError() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if active != nil { Self.showBusy(); return false }
        return true
    }
    func windowWillClose(_ notification: Notification) {
        if Self.shared === self { Self.shared = nil }
    }
    fileprivate func focusAddress() {
        guard active == nil else { return }
        window?.makeFirstResponder(address)
        address.selectText(nil)
    }
    fileprivate func escape() {
        if active != nil { cancel() }
        else if let listing {
            address.stringValue = listing.location.string
            update()
            window?.makeFirstResponder(list)
        }
    }
    func controlTextDidChange(_ obj: Notification) { update() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard control === address, command == #selector(NSResponder.insertNewline(_:)) else { return false }
        connect()
        return true
    }

    private func message(_ text: String, error: Bool = false) {
        status.stringValue = text
        status.toolTip = text
        status.textColor = error ? .systemRed : .secondaryLabelColor
    }

    private func warn(_ title: String, _ detail: String) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }

    private func update() {
        let idle = active == nil
        profiles.isEnabled = idle
        save.isEnabled = idle && connected
        forget.isEnabled = idle && profiles.indexOfSelectedItem > 0
        backButton.isEnabled = idle && !history.isEmpty
        upButton.isEnabled = idle && connected && listing?.location.parent != nil
        reloadButton.isEnabled = idle && connected
        address.isEnabled = idle
        connectButton.isEnabled = idle && !address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        upload.isEnabled = idle && connected
        download.isEnabled = idle && connected && selected?.kind == .file && selected?.supported == true
        list.isEnabled = idle && connected
        stop.isHidden = idle
        stop.isEnabled = !idle
        if idle { spinner.stopAnimation(nil) } else { spinner.startAnimation(nil) }
        // Never present one server’s files under another server’s address.
        list.enclosingScrollView?.isHidden = listing != nil && !connected
        empty.isHidden = !idle || (connected && listing?.entries.isEmpty == false)
        if listing == nil {
            empty.stringValue = "Use an SSH host you have already verified in Terminal.\nFile Explorer uses your SSH keys and agent. No passwords are stored."
        } else {
            empty.stringValue = connected ? "This remote folder is empty." : "Connect to open this address, or press Escape to restore the previous folder."
        }
    }

    private func reloadProfiles(selecting name: String? = nil) {
        saved = SFTPProfile.saved()
        profiles.removeAllItems()
        // NSPopUpButton removes earlier entries with duplicate titles.
        // Give the placeholder its label only after inserting the profiles.
        profiles.addItem(withTitle: "")
        profiles.addItems(withTitles: saved.map(\.name))
        profiles.item(at: 0)?.title = "Saved profiles"
        profiles.selectItem(at: 0)
        if let i = saved.firstIndex(where: { $0.name == name }) { profiles.selectItem(at: i + 1) }
    }

    @objc private func selectProfile() {
        guard active == nil else { return }
        let i = profiles.indexOfSelectedItem - 1
        address.stringValue = saved.indices.contains(i) ? saved[i].address.string : ""
        focusAddress()
        update()
    }

    @objc private func saveProfile() {
        guard connected, let location = listing?.location else { return }
        let prompt = NSAlert()
        prompt.messageText = "Save SFTP profile"
        prompt.informativeText = location.string + "\nThe name and address are stored on this Mac."
        let field = NameField(string: location.host)
        field.frame = NSRect(x: 0, y: 0, width: 340, height: 24)
        field.setAccessibilityLabel("Profile name")
        prompt.accessoryView = field
        prompt.addButton(withTitle: "Save")
        prompt.addButton(withTitle: "Cancel")
        prompt.window.initialFirstResponder = field
        guard prompt.runModal() == .alertFirstButtonReturn else { return }
        guard let profile = try? SFTPProfile(name: field.stringValue, address: location) else {
            warn("Choose a profile name", "Enter a short name, up to 100 characters.")
            return
        }
        if saved.contains(where: { $0.name.caseInsensitiveCompare(profile.name) == .orderedSame }) {
            let confirm = NSAlert()
            confirm.messageText = "Replace “\(profile.name)”?"
            confirm.informativeText = "The saved address will be updated to this folder."
            confirm.addButton(withTitle: "Replace")
            confirm.addButton(withTitle: "Cancel")
            guard confirm.runModal() == .alertFirstButtonReturn else { return }
        }
        profile.store(true)
        reloadProfiles(selecting: profile.name)
        update()
    }

    @objc private func forgetProfile() {
        let i = profiles.indexOfSelectedItem - 1
        guard saved.indices.contains(i) else { return }
        saved[i].store(false)
        reloadProfiles()
        update()
    }

    @objc private func connect() {
        guard active == nil, !address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do { navigate(try SFTPAddress(address.stringValue)) }
        catch {
            address.stringValue = ""
            focusAddress()
            update()
            warn("Check the SFTP address", error.localizedDescription)
        }
    }
    @objc fileprivate func refresh() {
        if connected, let listing { navigate(listing.location) }
    }
    @objc fileprivate func up() {
        if connected, let parent = listing?.location.parent { navigate(parent) }
    }
    @objc fileprivate func back() {
        if let target = history.last { navigate(target, returning: true) }
    }
    @objc fileprivate func openItem() {
        guard active == nil, connected, let item = selected, let location = listing?.location else { return }
        guard item.supported else {
            warn("Unsupported remote item", "Use a regular file or directory with a simple name. Symbolic links are excluded.")
            return
        }
        if item.kind == .file { downloadItem() }
        else if let child = try? location.child(item.name) { navigate(child) }
    }

    private func navigate(_ target: SFTPAddress, returning: Bool = false, afterUpload: String? = nil) {
        guard active == nil else { return }
        address.stringValue = target.string
        let text = afterUpload.map { "Uploaded “\($0)”. Refreshing…" } ?? "Opening \(target.destination)…"
        execute(text, work: { try $0.list(target) }) { browser, result in
            if returning { _ = browser.history.popLast() }
            else if let old = browser.listing?.location, old != result.location {
                browser.history.append(old)
                if browser.history.count > 60 { browser.history.removeFirst() }
            }
            browser.address.stringValue = result.location.string
            browser.listing = result
            browser.update()
            browser.list.deselectAll(nil)
            browser.list.reloadData()
            if !result.entries.isEmpty { browser.list.scrollRowToVisible(0) }
            browser.window?.makeFirstResponder(browser.list)
            let count = result.entries.count
            let summary = count == 1 ? "1 item" : "\(count) items"
            browser.message(afterUpload.map { "Uploaded “\($0)”  ·  " + summary } ?? summary)
        }
    }

    @objc private func downloadItem() {
        guard active == nil, connected, let location = listing?.location,
              let item = selected, item.kind == .file, item.supported else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Download"
        panel.message = "Choose a folder for “\(item.name)”. If the name exists, both copies will be kept."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        execute("Downloading “\(item.name)”…", work: { try $0.download(item, at: location, into: folder) }) { browser, output in
            browser.message("Saved “\(output.lastPathComponent)” in \(folder.path)")
        }
    }

    @objc private func uploadItem() {
        guard active == nil, connected, let listing else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.resolvesAliases = false
        panel.prompt = "Choose File"
        panel.message = "Choose one local file to upload to " + listing.location.string
        guard panel.runModal() == .OK, let file = panel.url else { return }
        let alert = NSAlert()
        alert.messageText = "Upload “\(file.lastPathComponent)”?"
        alert.informativeText = "Remote folder\n" + listing.location.string +
            "\n\nUse a new file name. Existing files are protected."
        let nameField = NameField(string: file.lastPathComponent)
        nameField.setAccessibilityLabel("Remote file name")
        nameField.frame = NSRect(x: 0, y: 0, width: 370, height: 24)
        alert.accessoryView = nameField
        alert.window.initialFirstResponder = nameField
        alert.addButton(withTitle: "Upload")
        alert.addButton(withTitle: "Cancel")
        while alert.runModal() == .alertFirstButtonReturn {
            let name = nameField.stringValue
            guard SFTPAddress.validName(name) else {
                alert.informativeText = SFTPProblem.name.localizedDescription
                continue
            }
            guard !listing.entries.contains(where: { $0.name == name }) else {
                alert.informativeText = SFTPProblem.collision.localizedDescription
                continue
            }
            let target = listing.location
            execute("Uploading “\(name)”…", work: { try $0.upload(file, named: name, to: target) }) { browser, _ in
                browser.navigate(target, afterUpload: name)
            }
            break
        }
    }

    @objc private func cancel() {
        guard let active else { return }
        active.cancel()
        stop.isEnabled = false
        message("Cancelling…")
    }

    private func execute<T: Sendable>(_ title: String, work: @escaping @Sendable (SFTPClient) throws -> T,
                                      done: @escaping @MainActor (SFTPBrowser, T) -> Void) {
        guard active == nil else { return }
        let client = SFTPClient()
        active = client
        message(title)
        update()
        let job = Task.detached(priority: .userInitiated) { Result { try work(client) } }
        Task { [weak self] in
            let result = await job.value
            guard let self, active === client else { return }
            active = nil
            switch result {
            case .success(let value): done(self, value)
            case .failure(let error):
                let issue = error as? SFTPProblem ?? .local
                message(issue.localizedDescription, error: issue != .cancelled)
                if issue != .cancelled { warn("SFTP operation stopped", issue.localizedDescription) }
            }
            update()
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) { update() }
    func numberOfRows(in tableView: NSTableView) -> Int { listing?.entries.count ?? 0 }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let listing, listing.entries.indices.contains(row) else { return nil }
        let item = listing.entries[row]
        let text: String
        switch column?.identifier.rawValue {
        case "Name": text = item.name
        case "Size": text = item.kind == .file ? ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file) : "—"
        case "Modified": text = item.modified
        default: text = item.kind.rawValue
        }
        let cell = NSTableCellView()
        let field = label(text, 13, item.supported ? .labelColor : .secondaryLabelColor)
        field.lineBreakMode = .byTruncatingMiddle
        field.toolTip = text
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.textField = field
        cell.addSubview(field)
        var inset: CGFloat = 0
        if column?.identifier.rawValue == "Name" {
            let image = NSImageView(image: item.kind == .folder ? Icons.folder(19)
                : Icons.symbol(item.kind == .link ? "link" : "doc", color: .secondaryLabelColor, size: 15))
            image.frame = NSRect(x: 0, y: 4, width: 20, height: 20)
            cell.addSubview(image)
            cell.imageView = image
            inset = 26
        }
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: inset),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
}
