import AppKit

/// Shared by the navigation tree, Details and Large icons. Recheck on release
/// since the destination, pasteboard or app state may have changed mid-drag.
@MainActor
final class DropPolicy {
    private struct Hover: Equatable {
        let sequence: Int
        let change: Int
        let folder: URL
        let allowed: NSDragOperation
        let copy: Bool
    }

    private var last: (Hover, NSDragOperation)?

    private func sources(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    func validate(_ info: NSDraggingInfo, to folder: URL) -> NSDragOperation {
        let hover = Hover(sequence: info.draggingSequenceNumber, change: info.draggingPasteboard.changeCount,
                          folder: folder, allowed: info.draggingSourceOperationMask,
                          copy: NSEvent.modifierFlags.contains(.option))
        // AppKit can ask once per pixel. Avoid repeated filesystem reads.
        if let last, last.0 == hover { return last.1 }
        let op = Self.operation(sources(info), to: folder, allowed: hover.allowed, copy: hover.copy)
        last = (hover, op)
        return op
    }

    func accept(_ info: NSDraggingInfo, to folder: URL, perform: ([URL], Bool) -> Void) -> Bool {
        defer { last = nil }
        let urls = sources(info)
        let op = Self.operation(urls, to: folder, allowed: info.draggingSourceOperationMask,
                                copy: NSEvent.modifierFlags.contains(.option))
        guard !op.isEmpty else { return false }
        if let (hover, proposed) = last, hover.sequence == info.draggingSequenceNumber {
            guard hover.folder == folder, hover.change == info.draggingPasteboard.changeCount,
                  op == proposed else { return false }
        }
        perform(urls, op == .move)
        return true
    }

    static func preferredOperation(sameVolume: Bool, allowed: NSDragOperation, copy: Bool) -> NSDragOperation {
        if sameVolume && !copy && allowed.contains(.move) { return .move }
        return allowed.contains(.copy) ? .copy : []
    }

    static func operation(_ urls: [URL], to folder: URL, allowed: NSDragOperation, copy: Bool) -> NSDragOperation {
        var target = stat()
        guard !urls.isEmpty, folder.isFileURL, stat(folder.path, &target) == 0,
              target.st_mode & S_IFMT == S_IFDIR, access(folder.path, W_OK | X_OK) == 0 else { return [] }
        var sameVolume = true
        var alreadyHere = true
        var directories = Set<ino_t>()
        for url in urls {
            var source = stat()
            // The source is the link itself. The destination follows links.
            guard url.isFileURL, url.path != "/", lstat(url.path, &source) == 0,
                  url.path != folder.path, !folder.path.hasPrefix(url.path + "/") else { return [] }
            if url.deletingLastPathComponent().path != folder.path { alreadyHere = false }
            if source.st_dev != target.st_dev { sameVolume = false }
            else if source.st_mode & S_IFMT == S_IFDIR { directories.insert(source.st_ino) }
        }
        if !directories.isEmpty {
            // Also catch a folder dropped onto itself through a symlink or
            // case variant. Reject the entire selection before any files move.
            var ancestor = folder.resolvingSymlinksInPath()
            while true {
                var info = stat()
                guard stat(ancestor.path, &info) == 0 else { return [] }
                if info.st_dev == target.st_dev && directories.contains(info.st_ino) { return [] }
                if ancestor.path == "/" { break }
                ancestor.deleteLastPathComponent()
            }
        }
        let op = preferredOperation(sameVolume: sameVolume, allowed: allowed, copy: copy)
        return alreadyHere && op == .move ? [] : op
    }
}
