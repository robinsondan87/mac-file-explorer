import Foundation

/// Files can be replaced at the same path by other apps. Identify the entry
/// itself, including symbolic links, instead of following its target.
struct FileIdentity: Hashable {
    let device: dev_t
    let inode: ino_t
    let birthSeconds: Int
    let birthNanos: Int

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        birthSeconds = info.st_birthtimespec.tv_sec
        birthNanos = info.st_birthtimespec.tv_nsec
    }
}

/// Undoing a copy or a creation sends its output to Trash. Check for new
/// work inside it first. Use a bounded, order-independent summary of entry
/// metadata so copying a large tree does not retain a second tree in memory.
private struct OutputVersion: Equatable {
    private var count = 0
    private var summary: UInt = 0

    init?(_ url: URL, info: stat) {
        include(info, path: [])
        guard info.st_mode & S_IFMT == S_IFDIR else { return }
        var failed = false
        guard let walker = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [], options: [],
            errorHandler: { _, _ in failed = true; return false }
        ) else { return nil }
        for case let child as URL in walker {
            var childInfo = stat()
            guard lstat(child.path, &childInfo) == 0 else { return nil }
            include(childInfo, path: child.pathComponents.suffix(walker.level))
        }
        if failed { return nil }
    }

    private mutating func include(_ info: stat, path: ArraySlice<String>) {
        var hash = Hasher()
        hash.combine(path)
        hash.combine(FileIdentity(info))
        hash.combine(info.st_mode)
        // Undoing the addition of a child changes its parent's mtime even
        // after the original set of children has been restored.
        if info.st_mode & S_IFMT != S_IFDIR {
            hash.combine(info.st_size)
            hash.combine(info.st_mtimespec.tv_sec)
            hash.combine(info.st_mtimespec.tv_nsec)
        }
        count += 1
        summary &+= UInt(bitPattern: hash.finalize())
    }
}

struct RestorePoint {
    private enum Action {
        case move(URL)
        case putBack(URL)
        case trash(OutputVersion?)
    }

    let current: URL
    private let identity: FileIdentity
    private let parent: FileIdentity
    private let action: Action
    fileprivate var group: UUID?

    private static func parent(of url: URL) -> FileIdentity? {
        var folder = stat()
        guard stat(url.deletingLastPathComponent().path, &folder) == 0,
              folder.st_mode & S_IFMT == S_IFDIR else { return nil }
        return FileIdentity(folder)
    }

    private init?(_ url: URL, original: URL, action: (stat) -> Action) {
        var info = stat()
        guard url.isFileURL, url.path != "/", lstat(url.path, &info) == 0,
              let parent = Self.parent(of: original) else { return nil }
        current = url
        self.parent = parent
        identity = FileIdentity(info)
        self.action = action(info)
    }

    init?(_ from: URL, _ to: URL) {
        guard from.isFileURL, !from.path.utf8.elementsEqual(to.path.utf8) else { return nil }
        self.init(to, original: from) { _ in .move(from) }
    }

    static func created(_ url: URL) -> RestorePoint? {
        RestorePoint(url, original: url) { .trash(OutputVersion(url, info: $0)) }
    }

    static func trashed(_ from: URL, _ to: URL) -> RestorePoint? {
        guard from.isFileURL else { return nil }
        return RestorePoint(to, original: from) { _ in .putBack(from) }
    }

    /// The source and destination of the move that was just performed.
    /// Exclude Trash so pin and recent paths never get redirected into it.
    var relocation: (from: URL, to: URL)? {
        if case .move(let source) = action { return (source, current) }
        return nil
    }

    fileprivate func validate() throws {
        var info = stat()
        guard lstat(current.path, &info) == 0, FileIdentity(info) == identity else {
            throw HistoryError("The original item was moved or replaced. Nothing was changed.")
        }
        let original: URL
        switch action {
        case .move(let path), .putBack(let path): original = path
        case .trash(let version):
            original = current
            guard let version, OutputVersion(current, info: info) == version,
                  lstat(current.path, &info) == 0, FileIdentity(info) == identity else {
                throw HistoryError("The item changed or could not be verified. It was left in place.")
            }
        }
        guard Self.parent(of: original) == parent else {
            throw HistoryError("The original folder is missing or changed. Nothing was moved.")
        }
    }

    func restore() throws -> URL {
        try validate()
        switch action {
        case .move(let path), .putBack(let path):
            try Files.moveExclusive(current, to: path)
            return path
        case .trash: return try Files.trash(current)
        }
    }

    /// Build the opposite action after success, using the actual destination.
    /// macOS can rename items in Trash to avoid collisions.
    func inverse(at result: URL) -> RestorePoint? {
        var inverse: RestorePoint?
        switch action {
        case .move: inverse = RestorePoint(current, result)
        case .putBack: inverse = .created(result)
        case .trash: inverse = .trashed(current, result)
        }
        inverse?.group = group
        return inverse
    }

    // A replacement and a cross-volume move each have several dependent
    // steps. A failed step must never let us trash the only remaining copy.
    static func link(_ points: inout [RestorePoint], from start: Int) {
        guard points.count - start > 1 else { return }
        let id = UUID()
        for index in start..<points.count { points[index].group = id }
    }

    fileprivate struct HistoryError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}

/// One history per window. A batch represents a single user gesture, including
/// a multi-selection. Only successfully replayed items enter the opposite stack.
@MainActor
final class FileHistory {
    enum Direction { case undo, redo }

    struct Batch {
        let title: String
        let points: [RestorePoint]

        // Check dependent items before the first write, then recheck each at
        // use. A merge restores its empty parent before replaying child groups.
        func restore(at index: Int, blocked: inout UUID?) throws -> (URL, RestorePoint?) {
            let point = points[index]
            if let group = point.group, blocked == group {
                throw RestorePoint.HistoryError("Skipped because a related change failed.")
            }
            do {
                if let group = point.group, index == 0 || points[index - 1].group != group {
                    for next in points.dropFirst(index + 1).prefix(while: { $0.group == group }) {
                        try next.validate()
                    }
                }
                let result = try point.restore()
                return (result, point.inverse(at: result))
            } catch {
                blocked = point.group
                throw error
            }
        }
    }

    private let capacity: Int
    private var past: [Batch] = []
    private var future: [Batch] = []
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    var undoTitle: String { past.last.map { "Undo " + $0.title } ?? "Undo" }
    var redoTitle: String { future.last.map { "Redo " + $0.title } ?? "Redo" }

    init(capacity: Int = 50) {
        self.capacity = max(1, capacity)
    }

    nonisolated static func createdChanges(_ urls: [URL]) -> [RestorePoint] {
        Files.topLevel(urls.filter(\.isFileURL)).compactMap(RestorePoint.created)
    }

    func recordCreated(_ urls: [URL], title: String) {
        record(Self.createdChanges(urls), title: title)
    }

    func record(_ changes: [RestorePoint], title: String) {
        guard !changes.isEmpty else { return }
        future.removeAll()
        push(changes.reversed(), title: title, onto: .undo)
    }

    private func push(_ changes: [RestorePoint], title: String, onto stack: Direction) {
        guard !changes.isEmpty else { return }
        let batch = Batch(title: title, points: changes)
        switch stack {
        case .undo:
            past.append(batch)
            if past.count > capacity { past.removeFirst() }
        case .redo:
            future.append(batch)
            if future.count > capacity { future.removeFirst() }
        }
    }

    func next(_ direction: Direction) -> Batch? {
        direction == .undo ? past.last : future.last
    }

    func finish(_ direction: Direction, inverses: [RestorePoint], retry: [RestorePoint] = []) {
        guard let batch = direction == .undo ? past.popLast() : future.popLast() else { return }
        push(inverses.reversed(), title: batch.title, onto: direction == .undo ? .redo : .undo)
        push(retry, title: batch.title, onto: direction)
    }
}
