import Darwin
import Foundation

struct TransferRequest {
    let source: URL
    let folder: URL
    let move: Bool
    // Reviewed operations must reject stale paths before scanning and again
    // after waiting for earlier items in the batch.
    var revalidate: ((TransferControl) throws -> Void)? = nil
    fileprivate var queuedSource: TransferInfo?
    fileprivate var queuedParent: TransferInfo?
    fileprivate var preparationError: Error?
}

struct TransferConflict {
    enum Kind: Hashable { case files, folders, folderOverFile, fileOverFolder }
    let source: URL
    let destination: URL
    let kind: Kind
    let incoming: String
    let existing: String
}

struct TransferDecision {
    enum Choice { case replace, skip, keepBoth, merge, cancel }
    let choice: Choice
    var applyToAll = false
}

struct TransferProgress {
    let name: String
    let position: Int
    let count: Int
    let finished: Int
    let itemsPerSecond: Double
    let completed: Int64
    let total: Int64
    let bytesPerSecond: Double
    let scanning: Bool
}

struct TransferResult {
    var outputs: [URL] = []
    var changes: [RestorePoint] = []
    var retry: [URL] = []
    // Unlike the cut clipboard, Retry Failed excludes skipped and cancelled
    // items. Keep the original review checks for synchronisation requests.
    var failed: [TransferRequest] = []
    var errors: [String] = []
    var cancelled = false
}

/// Pausing sleeps the worker without holding up the main run loop. Cancellation
/// always wakes it, including when it is waiting inside a copyfile callback.
// All mutable state is guarded by the condition below.
final class TransferControl: @unchecked Sendable {
    private let condition = NSCondition()
    private var pauseStart: TimeInterval?
    private var stopped = false
    private var excluded: TimeInterval = 0

    var isPaused: Bool {
        condition.lock()
        defer { condition.unlock() }
        return pauseStart != nil
    }

    func setPaused(_ pause: Bool) {
        condition.lock()
        defer { condition.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        if pause {
            if pauseStart == nil { pauseStart = now }
        } else if let start = pauseStart {
            excluded += now - start
            pauseStart = nil
            condition.broadcast()
        }
    }

    func cancel() {
        condition.lock()
        stopped = true
        condition.broadcast()
        condition.unlock()
    }

    @discardableResult
    func checkpoint() throws -> TimeInterval {
        condition.lock()
        defer { condition.unlock() }
        while pauseStart != nil && !stopped { condition.wait() }
        if stopped { throw CancellationError() }
        return ProcessInfo.processInfo.systemUptime - excluded
    }
}

private struct TransferError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
    static var system: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    static let changed = TransferError("A file or folder changed during the transfer. Check both locations before retrying.")
    static let large = TransferError("These items are too large to transfer together.")
}

/// lstat keeps a link distinct from its target, even when the target is a folder.
fileprivate struct TransferInfo: Equatable {
    let identity: FileIdentity
    var device: dev_t { identity.device }
    let kind: mode_t
    let size: Int64
    let seconds: Int
    let nanos: Int
    var directory: Bool { kind == S_IFDIR }
    var description: String {
        let type = directory ? "Folder" : kind == S_IFLNK ? "Link" :
            ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        let date = Date(timeIntervalSince1970: TimeInterval(seconds))
        return type + "  ·  " + date.formatted(date: .abbreviated, time: .standard)
    }

    init(_ url: URL, follow: Bool = false) throws {
        var info = stat()
        guard (follow ? stat(url.path, &info) : lstat(url.path, &info)) == 0 else { throw TransferError.system }
        identity = FileIdentity(info)
        kind = info.st_mode & S_IFMT
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanos = info.st_mtimespec.tv_nsec
    }

    func sameItem(_ other: Self) -> Bool {
        identity == other.identity && kind == other.kind
    }

    static func existing(_ url: URL) throws -> Self? {
        do { return try Self(url) }
        catch let error as POSIXError where error.code == .ENOENT { return nil }
    }
}

extension TransferRequest {
    /// A queue can wait for a long time. Check that the source and target
    /// directory still refer to the objects selected when this job was added.
    /// Capture on a worker since a mounted volume may be unresponsive.
    func guardedForQueue() -> TransferRequest {
        var request = self
        // Only an explicit retry may repeat a failed inspection. Never let a
        // missing queued path silently pick up an item that appeared later.
        request.preparationError = nil
        if request.queuedSource == nil {
            do { request.queuedSource = try TransferInfo(source) }
            catch { request.preparationError = error }
        }
        if request.queuedParent == nil {
            do { request.queuedParent = try TransferInfo(folder, follow: true) }
            catch { request.preparationError = error }
        }
        return request
    }

    fileprivate func check(_ control: TransferControl) throws {
        if let preparationError { throw preparationError }
        if let queuedSource, try TransferInfo(source) != queuedSource { throw TransferError.changed }
        if let queuedParent, try !queuedParent.sameItem(TransferInfo(folder, follow: true)) { throw TransferError.changed }
        try revalidate?(control)
    }
}

private struct TransferEntry {
    let url: URL
    let info: TransferInfo
    let children: [TransferEntry]
    let bytes: Int64

    init(_ url: URL, control: TransferControl, scan: Bool, depth: Int = 0) throws {
        try control.checkpoint()
        guard depth < 512 else { throw TransferError("This folder is nested too deeply to copy.") }
        self.url = url
        info = try TransferInfo(url)
        if info.directory && scan {
            children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [])
                .map { try TransferEntry($0, control: control, scan: true, depth: depth + 1) }
            bytes = try children.reduce(0) {
                guard $1.bytes <= Int64.max - $0 else { throw TransferError.large }
                return $0 + $1.bytes
            }
        } else {
            children = []
            bytes = info.kind == S_IFREG && scan ? info.size : 0
        }
    }

    func verifyTree(_ control: TransferControl) throws {
        try control.checkpoint()
        guard try TransferInfo(url) == info else { throw TransferError.changed }
        for child in children { try child.verifyTree(control) }
    }
}

/// One worker owns the plan, decisions, progress counters and journal. The UI
/// exchanges immutable snapshots with it and only shares the pause/cancel gate.
final class TransferEngine {
    typealias Resolver = (TransferConflict) -> TransferDecision
    private let control: TransferControl
    private let resolve: Resolver
    private let progress: (TransferProgress) -> Void
    private let interval: TimeInterval
    private var choices: [TransferConflict.Kind: TransferDecision.Choice] = [:]
    private var result = TransferResult()
    private var position = 0, count = 0, finished = 0
    private var total: Int64 = 0, completed: Int64 = 0, skipped: Int64 = 0
    private var name = ""
    private var start: TimeInterval = 0, lastUpdate: TimeInterval = 0
    private var fileStart: Int64 = 0

    init(control: TransferControl = TransferControl(), interval: TimeInterval = 0.075, resolve: @escaping Resolver,
         progress: @escaping (TransferProgress) -> Void = { _ in }) {
        self.control = control
        self.interval = interval
        self.resolve = resolve
        self.progress = progress
    }

    func run(_ requests: [TransferRequest]) -> TransferResult {
        count = requests.count
        var plan: [(TransferRequest, TransferEntry, TransferInfo)] = []
        do {
            for request in requests {
                try control.checkpoint()
                let url = request.source
                name = url.lastPathComponent
                try report(scanning: true)
                do {
                    try Files.validateSource(url)
                    try Files.validateFolder(request.folder)
                    try request.check(control)
                    let parent = try TransferInfo(request.folder, follow: true)
                    guard parent.directory else { throw CocoaError(.fileWriteInvalidFileName) }
                    let source = try TransferInfo(url)
                    if source.directory { try Files.checkDestination(request.folder, outside: url) }
                    let directMove = request.move && source.device == parent.device
                    let entry = try TransferEntry(url, control: control, scan: !directMove)
                    guard entry.info == source else { throw TransferError.changed }
                    guard entry.bytes <= Int64.max - total else { throw TransferError.large }
                    total += entry.bytes
                    plan.append((request, entry, parent))
                } catch is CancellationError { throw CancellationError() }
                catch { addError(url, error); result.failed.append(request) }
            }
            count = plan.count
            start = try control.checkpoint()
            for (request, entry, parent) in plan {
                position += 1
                name = entry.url.lastPathComponent
                try report(force: position == 1)
                let before = completed, checkpoint = result.changes.count, failed = result.failed.count
                do {
                    try request.check(control)
                    if let output = try transfer(entry, into: request.folder, parent: parent, move: request.move) {
                        result.outputs.append(output)
                    }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    addError(entry.url, error)
                    // Retrying an already-published copy could duplicate a
                    // partially completed merge or a cross-volume move.
                    if result.changes.count == checkpoint && result.failed.count == failed {
                        result.failed.append(request)
                    }
                }
                // Unreadable or skipped entries contribute no bandwidth.
                let remainder = entry.bytes - (completed - before)
                if remainder > 0 { skipped += remainder; completed += remainder }
                finished += 1
            }
            try report(force: true)
        } catch {
            result.cancelled = true
        }
        // Cut items that were skipped, cancelled or only partly merged stay cut.
        result.retry = requests.filter {
            $0.move && (try? TransferInfo($0.source)) != nil &&
                (try? Files.sameItem($0.source.deletingLastPathComponent(), $0.folder)) != true
        }.map(\.source)
        return result
    }

    private func addError(_ url: URL, _ error: Error) {
        result.errors.append(url.lastPathComponent + " · " + error.localizedDescription)
    }

    private func report(scanning: Bool = false, force: Bool = false) throws {
        let now = try control.checkpoint()
        guard force || now - lastUpdate >= interval else { return }
        lastUpdate = now
        let elapsed = max(0.01, now - start)
        let rate = scanning ? 0 : Double(completed - skipped) / elapsed
        progress(TransferProgress(name: name, position: position, count: count,
                                  finished: finished, itemsPerSecond: Double(finished) / elapsed, completed: completed,
                                  total: total, bytesPerSecond: rate, scanning: scanning))
    }

    private func decision(_ entry: TransferEntry, _ target: URL, _ old: TransferInfo) throws -> TransferDecision.Choice {
        let kind: TransferConflict.Kind
        switch (entry.info.directory, old.directory) {
        case (true, true): kind = .folders
        case (false, false): kind = .files
        case (true, false): kind = .folderOverFile
        case (false, true): kind = .fileOverFolder
        }
        if let choice = choices[kind] { return choice }
        let conflict = TransferConflict(source: entry.url, destination: target, kind: kind,
                                        incoming: entry.info.description, existing: old.description)
        let before = try control.checkpoint()
        let answer = resolve(conflict)
        start += try control.checkpoint() - before
        if answer.applyToAll { choices[kind] = answer.choice }
        return answer.choice
    }

    private func transfer(_ entry: TransferEntry, into folder: URL, parent: TransferInfo, move: Bool) throws -> URL? {
        let source = entry.url
        try control.checkpoint()
        guard parent.sameItem(try TransferInfo(folder, follow: true)), try TransferInfo(source) == entry.info else {
            throw TransferError.changed
        }
        if move, try Files.sameItem(source.deletingLastPathComponent(), folder) { return nil }
        if entry.info.directory { try Files.checkDestination(folder, outside: source) }
        var output = folder.appendingPathComponent(source.lastPathComponent, isDirectory: entry.info.directory)
        var previous = try TransferInfo.existing(output)
        if let old = previous {
            // Never replace the source itself, even through aliases or hard links.
            let choice: TransferDecision.Choice = old.sameItem(entry.info) ? .keepBoth : try decision(entry, output, old)
            switch choice {
            case .cancel: throw CancellationError()
            case .skip:
                completed += entry.bytes
                skipped += entry.bytes
                return nil
            case .keepBoth:
                output = folder.appendingPathComponent(Files.uniqueName(source.lastPathComponent, in: folder),
                                                       isDirectory: entry.info.directory)
                previous = nil
            case .replace, .merge:
                if old.directory { try Files.checkDestination(source.deletingLastPathComponent(), outside: output) }
                if choice == .merge {
                    guard old.directory, entry.info.directory, try TransferInfo(output) == old else {
                        throw TransferError.changed
                    }
                    try merge(entry, into: output, parent: old, move: move)
                    return output
                }
            }
        }

        let rename = move && entry.info.device == parent.device
        var prepared = source
        var staging: (url: URL, identity: FileIdentity)?
        defer {
            if let staging, (try? TransferInfo(staging.url))?.identity == staging.identity {
                try? FileManager.default.removeItem(at: staging.url)
            }
        }
        if !rename {
            let scratch = folder.appendingPathComponent(".explorer-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            staging = (scratch, try TransferInfo(scratch).identity)
            prepared = scratch.appendingPathComponent("new", isDirectory: entry.info.directory)
            try copy(entry, to: prepared)
            try entry.verifyTree(control)
        }

        // A replacement is held until the entire new item is ready. Refuse
        // unexpected destination changes, including ones made during a prompt.
        try control.checkpoint()
        guard parent.sameItem(try TransferInfo(folder, follow: true)), try TransferInfo(source) == entry.info,
              try TransferInfo.existing(output) == previous else { throw TransferError.changed }
        var backup: RestorePoint?
        if previous != nil {
            let displaced = try Files.trash(output)
            backup = RestorePoint.trashed(output, displaced)
            if backup == nil {
                try Files.moveExclusive(displaced, to: output)
                throw TransferError.changed
            }
        }
        do { try Files.moveExclusive(prepared, to: output) }
        catch {
            if let backup {
                do { _ = try backup.restore() }
                catch {
                    result.changes.append(backup)
                    throw TransferError("Couldn’t complete the replacement. The previous item is recoverable from Trash.")
                }
            }
            throw error
        }
        let start = result.changes.count
        defer { RestorePoint.link(&result.changes, from: start) }
        if let backup { result.changes.append(backup) }
        if rename {
            if let point = RestorePoint(source, output) { result.changes.append(point) }
        } else {
            if let point = RestorePoint.created(output) { result.changes.append(point) }
            if move {
                // Cross-volume moves retain the original until the published
                // copy is complete and the source is still the scanned tree.
                try entry.verifyTree(control)
                do { try retire(source) }
                catch { throw TransferError("Copied the item but couldn’t move the original to Trash. Both copies were kept.") }
            }
        }
        return output
    }

    private func merge(_ entry: TransferEntry, into folder: URL, parent: TransferInfo, move: Bool) throws {
        // Same-volume moves normally cost one rename. Enumerate a level only
        // when the user asks to merge it into an existing directory.
        let direct = move && entry.info.device == parent.device
        let entries = direct
            ? try FileManager.default.contentsOfDirectory(at: entry.url, includingPropertiesForKeys: [])
                .map { try TransferEntry($0, control: control, scan: false) }
            : entry.children
        for child in entries {
            name = child.url.lastPathComponent
            try report()
            guard parent.sameItem(try TransferInfo(folder)), entry.info.sameItem(try TransferInfo(entry.url))
            else { throw TransferError.changed }
            if direct && child.info.device != entry.info.device {
                addError(child.url, TransferError("A mounted drive cannot be moved with its parent folder."))
                continue
            }
            let checkpoint = result.changes.count, failed = result.failed.count
            do { _ = try transfer(child, into: folder, parent: parent, move: move) }
            catch is CancellationError { throw CancellationError() }
            catch {
                addError(child.url, error)
                if result.changes.count == checkpoint && result.failed.count == failed {
                    result.failed.append(TransferRequest(source: child.url, folder: folder, move: move,
                                                         queuedSource: child.info, queuedParent: parent))
                }
            }
        }
        if move, entry.info.sameItem(try TransferInfo(entry.url)),
           try FileManager.default.contentsOfDirectory(atPath: entry.url.path).isEmpty {
            try retire(entry.url)
        }
    }

    private func retire(_ item: URL) throws {
        let removed = try Files.trash(item)
        if let point = RestorePoint.trashed(item, removed) { result.changes.append(point) }
    }

    private func copy(_ entry: TransferEntry, to output: URL) throws {
        try control.checkpoint()
        guard try TransferInfo(entry.url) == entry.info else { throw TransferError.changed }
        switch entry.info.kind {
        case S_IFDIR:
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            for child in entry.children {
                try copy(child, to: output.appendingPathComponent(child.url.lastPathComponent, isDirectory: child.info.directory))
            }
            guard copyfile(entry.url.path, output.path, nil, copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW)) == 0
            else { throw TransferError.system }
        case S_IFREG, S_IFLNK:
            name = entry.url.lastPathComponent
            fileStart = completed
            guard let state = copyfile_state_alloc() else { throw TransferError.system }
            defer { copyfile_state_free(state) }
            var size: Int32 = 512 * 1024
            let callback: copyfile_callback_t = { what, stage, state, _, _, context in
                guard let context, stage != COPYFILE_ERR else { return COPYFILE_QUIT }
                let job = Unmanaged<TransferEngine>.fromOpaque(context).takeUnretainedValue()
                do {
                    if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS {
                        var bytes: Int64 = 0
                        if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &bytes) == 0 {
                            job.completed = job.fileStart + bytes
                        }
                    }
                    try job.report()
                    return COPYFILE_CONTINUE
                } catch { return COPYFILE_QUIT }
            }
            let context = Unmanaged.passUnretained(self).toOpaque()
            guard copyfile_state_set(state, UInt32(COPYFILE_STATE_BSIZE), &size) == 0,
                  copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), context) == 0,
                  copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self)) == 0
            else { throw TransferError.system }
            let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_NOFOLLOW | COPYFILE_EXCL)
            if copyfile(entry.url.path, output.path, state, flags) != 0 {
                let error = TransferError.system
                try control.checkpoint()
                throw error
            }
            completed = fileStart + entry.bytes
            try report()
        default:
            throw TransferError("Only files, folders and symbolic links can be copied.")
        }
    }
}
