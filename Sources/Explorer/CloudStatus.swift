import AppKit
import UniformTypeIdentifiers

/// A downloaded File Provider file may be evicted again. Never infer a permanent
/// pin or that an entire folder is available offline from the directory flags.
struct CloudStatus: Hashable, Sendable {
    enum Provider: String, Sendable {
        case iCloud = "iCloud Drive", oneDrive = "OneDrive", other = "Cloud storage"

        static func at(_ url: URL, home: URL = Locations.user) -> Provider? {
            guard url.isFileURL else { return nil }
            let path = url.path, library = home.path + "/Library/"
            let drive = library + "Mobile Documents/com~apple~CloudDocs"
            if path == drive || path.hasPrefix(drive + "/") { return .iCloud }
            let prefix = library + "CloudStorage/"
            if path.hasPrefix(prefix), let folder = path.dropFirst(prefix.count).split(separator: "/").first {
                return folder.lowercased().hasPrefix("onedrive") ? .oneDrive : .other
            }
            return nil
        }
    }

    enum State: String, Sendable {
        case online = "Online only", downloading = "Downloading", uploading = "Uploading"
        case downloaded = "Downloaded", folder = "Cloud folder", failed = "Sync problem", unknown = "Unavailable"
    }

    let provider: Provider
    let state: State
    let placeholder: Bool
    var canEvict = false
    var label: String { provider.rawValue + " · " + state.rawValue }
    var canRead: Bool { !placeholder && state != .downloading && state != .unknown }

    static func status(provider: Provider, folder: Bool, dataless: Bool, notDownloaded: Bool = false,
                       downloading: Bool = false, uploading: Bool = false, failed: Bool = false,
                       fullyUploaded: Bool = false) -> CloudStatus {
        let placeholder = dataless || notDownloaded
        let state: State
        if failed { state = .failed }
        else if downloading { state = .downloading }
        else if uploading { state = .uploading }
        else if placeholder { state = .online }
        else { state = folder ? .folder : .downloaded }
        return CloudStatus(provider: provider, state: state, placeholder: placeholder,
                           canEvict: provider == .iCloud && state == .downloaded && fullyUploaded)
    }

    static func read(_ url: URL, folder: Bool) -> CloudStatus? {
        guard url.isFileURL, !url.onExternalVolume else { return nil }
        let drive = Provider.at(url)
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            return drive.map { CloudStatus(provider: $0, state: .unknown, placeholder: true) }
        }
        let offline = info.st_flags & UInt32(SF_DATALESS) != 0
        guard drive != nil || offline else { return nil }
        let provider = drive ?? .other
        let keys: Set<URLResourceKey> = [
            .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey,
            .ubiquitousItemIsUploadingKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemHasUnresolvedConflictsKey,
            .ubiquitousItemDownloadingErrorKey, .ubiquitousItemUploadingErrorKey
        ]
        // Third-party domains may expose only SF_DATALESS. Never infer their
        // upload state from the existence or apparent size of the file.
        let values = try? url.resourceValues(forKeys: keys)
        let status = values?.ubiquitousItemDownloadingStatus
        let conflict = values?.ubiquitousItemHasUnresolvedConflicts == true
        let failed = conflict || values?.ubiquitousItemDownloadingError != nil || values?.ubiquitousItemUploadingError != nil
        return self.status(provider: provider, folder: folder, dataless: offline,
                           notDownloaded: status == .notDownloaded,
                           downloading: values?.ubiquitousItemIsDownloading == true || CloudFiles.pending(url),
                           uploading: values?.ubiquitousItemIsUploading == true, failed: failed,
                           fullyUploaded: status == .current && values?.ubiquitousItemIsUploaded == true)
    }

    static func emptyMessage(for url: URL) -> String {
        guard let provider = Provider.at(url) else { return "This folder is empty." }
        return "No items are visible yet.\n\n" + provider.rawValue +
            " may still be listing files. Check its sync status, open this folder in Finder if needed, then press F5."
    }

    /// Check again immediately before a read. Providers can reclaim a file
    /// after the directory listing, leaving its logical size unchanged.
    static func canPreview(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
            && info.st_flags & UInt32(SF_DATALESS) == 0
    }

    @MainActor func badge(size: CGFloat) -> NSImage {
        let appearance: (String, NSColor)
        switch state {
        case .downloaded: appearance = ("checkmark.circle.fill", .systemGreen)
        case .failed, .unknown: appearance = ("exclamationmark.circle.fill", .systemOrange)
        case .downloading, .uploading: appearance = ("arrow.triangle.2.circlepath.circle.fill", .systemBlue)
        case .folder: appearance = ("icloud.fill", .systemBlue)
        case .online: appearance = ("icloud.and.arrow.down.fill", .systemBlue)
        }
        return Icons.symbol(appearance.0, color: appearance.1, size: size)
    }
}

extension FileItem {
    var needsBackgroundPreview: Bool { cloud != nil || url.mayBlockOnAccess }

    var canReadForPreview: Bool {
        guard url.isFileURL, !isFolder, !isLink, cloud?.canRead != false else { return false }
        guard !Thread.isMainThread || !needsBackgroundPreview else { return false }
        return CloudStatus.canPreview(url)
    }

    var displayTip: String {
        [Locations.displayPath(url), cloud?.label, tags.isEmpty ? nil : "Tags · " + tags.joined(separator: ", ")]
            .compactMap { $0 }.joined(separator: "\n")
    }

    @MainActor func displayIcon(size: CGFloat) -> NSImage {
        if needsBackgroundPreview {
            let icon = NSWorkspace.shared.icon(for: isFolder ? UTType.folder : UTType(filenameExtension: url.pathExtension) ?? .data)
            icon.size = NSSize(width: size, height: size)
            return icon
        }
        return Icons.image(url, size: size)
    }
}

/// Only the explicit Download command requests file contents. A coordinated
/// read lets the provider materialise a file without launching its default app.
enum CloudFiles {
    private static let lock = NSLock()
    private static var requests = Set<String>()

    static func pending(_ url: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return requests.contains(url.path)
    }

    static func begin(_ url: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return requests.insert(url.path).inserted
    }

    static func end(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        requests.remove(url.path)
    }

    static func perform(_ item: FileItem, evict: Bool) throws {
        let url = item.url
        var statBefore = stat()
        guard url.isFileURL, !item.isLink, !item.isFolder, lstat(url.path, &statBefore) == 0,
              statBefore.st_mode & S_IFMT == S_IFREG, let status = item.cloud else { throw CocoaError(.fileReadUnknown) }
        if evict {
            guard status.canEvict, let current = CloudStatus.read(url, folder: false), current.canEvict,
                  current.provider == .iCloud else { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.evictUbiquitousItem(at: url)
        } else if status.provider == .iCloud {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
        } else {
            var error: NSError?
            var readError: Error?
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { ready in
                do {
                    let descriptor = open(ready.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                    defer { try? handle.close() }
                    var actual = stat()
                    guard fstat(descriptor, &actual) == 0, actual.st_mode & S_IFMT == S_IFREG,
                          actual.st_ino == statBefore.st_ino, actual.st_dev == statBefore.st_dev else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    // Reading only the first byte may fetch a single extent.
                    while let block = try handle.read(upToCount: 1_048_576), !block.isEmpty {}
                } catch { readError = error }
            }
            if let error { throw error }
            if let readError { throw readError }
            guard CloudStatus.canPreview(url) else { throw CocoaError(.ubiquitousFileUnavailable) }
        }
    }
}

extension ExplorerController {
    func cloudMenuItems() -> [NSMenuItem] {
        guard selected.count == 1, let item = selected.first, let status = item.cloud else { return [] }
        var entries: [NSMenuItem] = []
        if !item.isFolder && !item.isLink {
            if status.placeholder {
                entries.append(ActionItem("Download for Offline Use", icon: "icloud.and.arrow.down",
                                          enabled: status.state != .downloading && !CloudFiles.pending(item.url)) { [weak self] in
                    self?.cloudAction(item, evict: false)
                })
            } else if status.canEvict {
                entries.append(ActionItem("Remove iCloud Download…", icon: "icloud") { [weak self] in
                    self?.cloudAction(item, evict: true)
                })
            }
        }
        entries.append(ActionItem("Manage Offline Availability in Finder", icon: "folder") {
            FinderBridge.show([item.url])
        })
        return entries
    }

    private func cloudAction(_ item: FileItem, evict: Bool) {
        if evict {
            let dialog = NSAlert()
            dialog.messageText = "Remove the local download of “" + item.name + "”?"
            dialog.informativeText = "The uploaded file stays in iCloud. You’ll need an internet connection to download it again."
            dialog.addButton(withTitle: "Remove Download")
            dialog.addButton(withTitle: "Cancel")
            guard dialog.runModal() == .alertFirstButtonReturn else { return }
        }
        guard evict || CloudFiles.begin(item.url) else { return }
        let origin = visit
        if !evict { refresh() }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try CloudFiles.perform(item, evict: evict) }
            if !evict { CloudFiles.end(item.url) }
            DispatchQueue.main.async {
                guard let self else { return }
                if case .failure(let error) = result {
                    self.alert(evict ? "Couldn’t remove the download" : "Couldn’t download “" + item.name + "”", error.localizedDescription)
                }
                self.refresh(allPanes: true)
                if item.cloud?.provider == .iCloud, !evict {
                    for delay in [3.0, 12, 35] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                            guard let self, visit.folder == origin.folder, !visit.searching, !busy,
                                  browser.items.contains(where: { $0.url == item.url && $0.cloud?.canRead == false }) else { return }
                            refresh()
                        }
                    }
                }
            }
        }
    }
}
