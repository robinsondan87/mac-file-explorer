import AppKit

/// Only edit Finder metadata on a locally materialised item. Validate the
/// identity and the original attributes again after the user reviews them.
struct FinderMetadata: Equatable {
    private struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
    private static let commentKey = "com.apple.metadata:kMDItemFinderComment"

    let url: URL
    private let identity: FileIdentity
    let tags: [String]
    let comment: String
    private let rawComment: Data?

    static func supported(_ item: FileItem) -> Bool {
        item.url.isFileURL && !item.isLink && item.cloud?.canRead != false
    }

    init(_ url: URL) throws {
        var info = stat()
        guard url.isFileURL, lstat(url.path, &info) == 0, info.st_flags & UInt32(SF_DATALESS) == 0,
              [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT) else {
            throw Problem("Download the original file or choose a local file or folder. Links can’t be edited.")
        }
        self.url = URL(fileURLWithPath: url.path, isDirectory: info.st_mode & S_IFMT == S_IFDIR)
        identity = FileIdentity(info)
        tags = try self.url.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
        rawComment = try Self.readComment(self.url)
        if let rawComment {
            guard let text = try PropertyListSerialization.propertyList(from: rawComment, format: nil) as? String else {
                throw Problem("This comment uses an unsupported format. No metadata was changed.")
            }
            comment = text
        } else { comment = "" }
    }

    private static func readComment(_ url: URL) throws -> Data? {
        let count = getxattr(url.path, commentKey, nil, 0, 0, XATTR_NOFOLLOW)
        if count < 0 && errno == ENOATTR { return nil }
        guard count >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard count <= 65_536 else { throw Problem("This comment is too long to edit here.") }
        var data = Data(count: count)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, commentKey, $0.baseAddress, count, 0, XATTR_NOFOLLOW) }
        guard read == count else { throw Problem("The comment changed during reading. Try again.") }
        return data
    }

    private func setComment(_ data: Data?) throws {
        let result: Int32
        if let data {
            result = data.withUnsafeBytes { setxattr(url.path, Self.commentKey, $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) }
        } else {
            result = removexattr(url.path, Self.commentKey, XATTR_NOFOLLOW)
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    static func parseTags(_ value: String) throws -> [String] {
        var result = [String]()
        for line in value.components(separatedBy: .newlines) {
            let tag = line.trimmingCharacters(in: .whitespaces)
            guard !tag.isEmpty else { continue }
            guard tag.utf8.count <= 255, tag.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw Problem("Use shorter tag names without control characters.")
            }
            if !result.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { result.append(tag) }
        }
        return result
    }

    func save(tagLines: String, comment newComment: String) throws {
        let names = try Self.parseTags(tagLines)
        guard newComment.utf8.count <= 32_768 else { throw Problem("The comment is too long. Use up to 32 KiB.") }
        guard try FinderMetadata(url) == self else {
            throw Problem("The item or its metadata changed. Reopen the editor to review the current values.")
        }
        let changed = newComment != comment
        let data = newComment.isEmpty ? nil : try PropertyListSerialization.data(fromPropertyList: newComment, format: .binary, options: 0)
        if changed { try setComment(data) }
        guard names != tags else { return }
        do {
            guard try FinderMetadata(url).identity == identity else { throw Problem("The item was replaced.") }
            try (url as NSURL).setResourceValue(names, forKey: .tagNamesKey)
            guard try Set(FinderMetadata(url).tags) == Set(names) else {
                throw Problem("This volume did not preserve all Finder tags. Review the tags before retrying.")
            }
        } catch {
            // Restore only our own write, never an intervening edit.
            if changed, let current = try? FinderMetadata(url), current.identity == identity, current.rawComment == data {
                try setComment(rawComment)
            }
            throw error
        }
    }
}

extension ExplorerController {
    func metadataMenuItem() -> NSMenuItem {
        let supported = selected.count == 1 && selected.first.map(FinderMetadata.supported) == true
        return ActionItem("Edit Finder Tags and Comments…", icon: "tag", enabled: supported && !busy) { [weak self] in
            self?.editMetadata()
        }
    }

    func editMetadata() {
        guard !busy, selected.count == 1, let file = selected.first, FinderMetadata.supported(file) else {
            alert("Choose one downloaded item", "Select one local file or folder to edit its Finder tags and comment.")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try FinderMetadata(file.url) }
            DispatchQueue.main.async { [weak self] in
                guard let self, selected.count == 1, selected.first?.url == file.url, !busy else { return }
                do { showMetadataEditor(try result.get()) }
                catch { alert("Couldn’t read metadata", error.localizedDescription) }
            }
        }
    }

    private func showMetadataEditor(_ original: FinderMetadata) {
        let dialog = NSAlert()
        dialog.messageText = "Edit Finder Tags and Comments"
        dialog.informativeText = original.url.lastPathComponent
        dialog.addButton(withTitle: "Save")
        dialog.addButton(withTitle: "Cancel")
        let panel = Panel(frame: NSRect(x: 0, y: 0, width: 380, height: 236))
        func editor(_ title: String, text: String, y: CGFloat) -> NSTextView {
            let heading = label(title, 12, .secondaryLabelColor, .medium)
            heading.frame = NSRect(x: 0, y: y, width: 380, height: 18)
            panel.addSubview(heading)
            let scroll = NSScrollView(frame: NSRect(x: 0, y: y+23, width: 380, height: 85))
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .bezelBorder
            let view = NSTextView(frame: scroll.contentView.bounds)
            view.isRichText = false
            view.isAutomaticQuoteSubstitutionEnabled = false
            view.isAutomaticDashSubstitutionEnabled = false
            view.isAutomaticSpellingCorrectionEnabled = false
            view.textContainerInset = NSSize(width: 4, height: 5)
            view.font = .systemFont(ofSize: 13)
            view.string = text
            view.setAccessibilityLabel(title)
            scroll.documentView = view
            panel.addSubview(scroll)
            return view
        }
        let tags = editor("Finder tags · one per line", text: original.tags.joined(separator: "\n"), y: 0)
        let comment = editor("Comment", text: original.comment, y: 119)
        dialog.accessoryView = panel
        dialog.window.initialFirstResponder = tags
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        let names = tags.string, text = comment.string
        guard names != original.tags.joined(separator: "\n") || text != original.comment else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try original.save(tagLines: names, comment: text) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if case .failure(let error) = result { alert("Couldn’t save metadata", error.localizedDescription) }
                ui.inspector.invalidateMetadata()
                refresh(allPanes: true)
            }
        }
    }
}
