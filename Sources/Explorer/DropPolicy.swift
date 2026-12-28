import AppKit

/// External drive metadata can block for minutes during disconnection. Keep
/// probes off the UI thread. Poll the active probe on periodic drag updates
/// and fail closed if a fresh drop-time validation cannot finish quickly.
final class DropProbe: @unchecked Sendable {
    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 3
        return queue
    }()
    private let done = DispatchGroup()
    // Only the worker writes, and value is read only after the group completes.
    private var value: NSDragOperation = []

    init(external: Bool, probe: @escaping @Sendable () -> NSDragOperation) {
        if external {
            done.enter()
            Self.workers.addOperation { [weak self, done] in
                defer { done.leave() }
                guard let self else { return }
                value = probe()
            }
        } else { value = probe() }
    }

    func result(wait milliseconds: Int = 0) -> NSDragOperation {
        done.wait(timeout: .now() + .milliseconds(milliseconds)) == .success ? value : []
    }
}

/// Shared by the navigation tree, Details and Large icons. Recheck on release
/// since the destination, pasteboard or app state may have changed mid-drag.
@MainActor
final class DropPolicy {
    enum Intent: Equatable {
        case automatic, copy, move

        init(flags: NSEvent.ModifierFlags, windows: Bool) {
            if flags.contains(.option) || (windows && flags.contains(.control)) {
                self = .copy
            } else if windows && flags.contains(.shift) {
                self = .move
            } else {
                self = .automatic
            }
        }
    }

    private var intent: Intent {
        Intent(flags: NSEvent.modifierFlags, windows: BrowserOption.windowsMouse.enabled())
    }

    private struct Hover: Equatable {
        let sequence: Int
        let change: Int
        let folder: URL
        let allowed: NSDragOperation
        let intent: Intent
    }

    private var last: (Hover, DropProbe)?

    private func check(_ urls: [URL], to folder: URL, allowed: NSDragOperation, intent: Intent) -> DropProbe {
        DropProbe(external: folder.onExternalVolume || urls.contains(where: \.onExternalVolume)) {
            Self.operation(urls, to: folder, allowed: allowed, copy: intent == .copy, move: intent == .move)
        }
    }

    private func sources(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    func validate(_ info: NSDraggingInfo, to folder: URL) -> NSDragOperation {
        let hover = Hover(sequence: info.draggingSequenceNumber, change: info.draggingPasteboard.changeCount,
                          folder: folder, allowed: info.draggingSourceOperationMask,
                          intent: intent)
        // AppKit can ask once per pixel. Avoid repeated filesystem reads.
        if let last, last.0 == hover { return last.1.result() }
        let probe = check(sources(info), to: folder, allowed: hover.allowed, intent: hover.intent)
        last = (hover, probe)
        return probe.result(wait: 8)
    }

    func accept(_ info: NSDraggingInfo, to folder: URL, perform: ([URL], Bool) -> Void) -> Bool {
        defer { last = nil }
        let urls = sources(info)
        let fresh = check(urls, to: folder, allowed: info.draggingSourceOperationMask, intent: intent)
        let op = fresh.result(wait: 250)
        guard !op.isEmpty else { return false }
        if let (hover, proposed) = last, hover.sequence == info.draggingSequenceNumber {
            guard hover.folder == folder, hover.change == info.draggingPasteboard.changeCount,
                  op == proposed.result() else { return false }
        }
        perform(urls, op == .move)
        return true
    }

    nonisolated static func preferredOperation(sameVolume: Bool, allowed: NSDragOperation, copy: Bool,
                                   move: Bool = false) -> NSDragOperation {
        if move && !copy { return allowed.contains(.move) ? .move : [] }
        if sameVolume && !copy && allowed.contains(.move) { return .move }
        return allowed.contains(.copy) ? .copy : []
    }

    nonisolated static func operation(_ urls: [URL], to folder: URL, allowed: NSDragOperation, copy: Bool,
                          move: Bool = false) -> NSDragOperation {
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
        let op = preferredOperation(sameVolume: sameVolume, allowed: allowed, copy: copy, move: move)
        return alreadyHere && op == .move ? [] : op
    }
}
