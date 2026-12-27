import Darwin
import Foundation

enum CompareDirection: String, CaseIterable {
    case missing = "Missing items both ways"
    case right = "Left → Right"
    case left = "Right → Left"
    case newer = "Newer and missing both ways"
}

private struct CompareProblem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
    static let changed = CompareProblem("The folders changed. Compare them again before synchronising.")
}

private struct ComparedFolders {
    let left: CompareStamp
    let right: CompareStamp

    func checkIdentity() throws {
        for original in [left, right] {
            let current = try CompareStamp(original.url)
            guard current.directory, current.identity == original.identity else { throw CompareProblem.changed }
        }
    }
}

/// Keep a snapshot of the reviewed objects, including ctime so editing a file
/// and setting its displayed modification time back invalidates a pending sync.
private struct CompareStamp: Equatable {
    let url: URL
    let identity: FileIdentity
    let mode: mode_t
    let size: Int64
    let modified: Date
    let modifiedNanos: Int
    let changed: Int
    let changedNanos: Int
    let flags: UInt32
    var directory: Bool { mode == S_IFDIR }

    init(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw CompareProblem("Unavailable") }
        self.init(url, info)
    }

    init(_ url: URL, _ info: stat) {
        self.url = url
        identity = FileIdentity(info)
        mode = info.st_mode & S_IFMT
        size = info.st_size
        modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
        modifiedNanos = info.st_mtimespec.tv_nsec
        changed = info.st_ctimespec.tv_sec
        changedNanos = info.st_ctimespec.tv_nsec
        flags = info.st_flags
    }

    func validateChild(of parent: CompareStamp) throws {
        if mode == S_IFLNK { throw CompareProblem("Symbolic link") }
        guard directory || mode == S_IFREG else { throw CompareProblem("Special file") }
        guard identity.device == parent.identity.device else { throw CompareProblem("Mounted volume") }
        guard flags & UInt32(SF_DATALESS) == 0 else { throw CompareProblem("Cloud placeholder") }
        if directory, try url.resourceValues(forKeys: [.isPackageKey]).isPackage == true {
            throw CompareProblem("App or package")
        }
    }

    func check() throws {
        guard (try? CompareStamp(url)) == self else { throw CompareProblem.changed }
    }

    func reader() throws -> FileHandle {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw CompareProblem("Unreadable") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, CompareStamp(url, info) == self else {
            try? file.close()
            throw CompareProblem.changed
        }
        return file
    }
}

struct FolderDifference {
    enum Status: String {
        case leftOnly = "Left only", rightOnly = "Right only", changed = "Different"
        case leftNewer = "Left newer", rightNewer = "Right newer", excluded = "Excluded"
    }
    enum Action { case copyRight, copyLeft }
    let path: String
    let status: Status
    let reason: String?
    fileprivate let left: CompareStamp?
    fileprivate let right: CompareStamp?
    fileprivate let parents: [ComparedFolders]
    fileprivate let contents: [CompareStamp]

    var existing: Bool { left != nil && right != nil }
    var leftSummary: String { summary(left) }
    var rightSummary: String { summary(right) }
    private func summary(_ item: CompareStamp?) -> String {
        guard let item else { return "—" }
        if item.directory && !existing && reason == nil {
            return contents.count == 1 ? "Folder · 1 item" : "Folder · \(contents.count) items"
        }
        let size = item.directory ? "Folder" : ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
        return size + "\n" + item.modified.formatted(date: .numeric, time: .shortened)
    }

    func action(_ direction: CompareDirection) -> Action? {
        guard status != .excluded else { return nil }
        switch direction {
        case .right: return left == nil ? nil : .copyRight
        case .left: return right == nil ? nil : .copyLeft
        case .missing, .newer:
            if status == .leftOnly || (direction == .newer && status == .leftNewer) { return .copyRight }
            if status == .rightOnly || (direction == .newer && status == .rightNewer) { return .copyLeft }
            return nil
        }
    }

    func request(_ direction: CompareDirection) -> TransferRequest? {
        guard let action = action(direction) else { return nil }
        let toRight = action == .copyRight
        guard let source = toRight ? left : right, let parent = parents.last else { return nil }
        let destination = toRight ? right : left
        let folder = toRight ? parent.right.url : parent.left.url
        return TransferRequest(source: source.url, folder: folder, move: false) { control in
            // Other selected transfers can change the contents of a shared
            // parent. Check parent identity and type, not modification time.
            for parent in parents { try parent.checkIdentity() }
            try source.check()
            for child in contents {
                try control.checkpoint()
                try child.check()
            }
            if let destination {
                try destination.check()
            } else {
                let output = folder.appendingPathComponent(source.url.lastPathComponent, isDirectory: source.directory)
                var info = stat()
                guard lstat(output.path, &info) == -1, errno == ENOENT else { throw CompareProblem.changed }
            }
        }
    }
}

struct FolderComparison {
    fileprivate(set) var differences: [FolderDifference] = []
    fileprivate(set) var matching = 0

    static func scan(_ left: URL, _ right: URL, cancelled: @escaping () -> Bool = { false }) throws -> Self {
        try Files.validateFolder(left)
        try Files.validateFolder(right)
        let a = try CompareStamp(left), b = try CompareStamp(right)
        guard a.directory, b.directory else { throw CompareProblem("Choose two folders, without symbolic links.") }
        guard a.identity != b.identity else { throw CompareProblem("Choose two different folders.") }
        try Files.checkDestination(left, outside: right)
        try Files.checkDestination(right, outside: left)
        let scanner = CompareScanner(cancelled)
        try scanner.compare(a, b, prefix: "", parents: [])
        return scanner.result
    }
}

private final class CompareScanner {
    private let cancelled: () -> Bool
    var result = FolderComparison()
    init(_ cancelled: @escaping () -> Bool) { self.cancelled = cancelled }
    private func checkpoint() throws {
        if cancelled() { throw CancellationError() }
    }

    // Never plan two writes which could collide on a case-insensitive volume.
    private func listing(_ folder: CompareStamp) throws -> [String: [URL]] {
        try checkpoint()
        try folder.check()
        let children = try FileManager.default.contentsOfDirectory(at: folder.url, includingPropertiesForKeys: [])
        // Keep the user's spelling of the root, even when Foundation returns
        // a different physical path for /var or /tmp.
        let names = children.map { folder.url.appendingPathComponent($0.lastPathComponent, isDirectory: $0.hasDirectoryPath) }
        let locale = Locale(identifier: "en_US_POSIX")
        return Dictionary(grouping: names) {
            $0.lastPathComponent.folding(options: .caseInsensitive, locale: locale)
        }
    }

    func compare(_ a: CompareStamp, _ b: CompareStamp, prefix: String, parents: [ComparedFolders]) throws {
        guard parents.count < 256 else { throw CompareProblem("Folders nested too deeply") }
        let chain = parents + [ComparedFolders(left: a, right: b)]
        let lhs = try listing(a), rhs = try listing(b)
        let keys = Set(lhs.keys).union(rhs.keys).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for key in keys {
            try checkpoint()
            let l = lhs[key] ?? [], r = rhs[key] ?? []
            let name = l.first?.lastPathComponent ?? r[0].lastPathComponent
            let path = prefix + name
            var left: CompareStamp?, right: CompareStamp?
            func add(_ status: FolderDifference.Status, _ reason: String? = nil, contents: [CompareStamp] = []) {
                result.differences.append(FolderDifference(path: path, status: status, reason: reason,
                                                          left: left, right: right, parents: chain, contents: contents))
            }
            do {
                guard l.count <= 1, r.count <= 1, r.first.map({ $0.lastPathComponent.utf8.elementsEqual(name.utf8) }) ?? true
                else { throw CompareProblem("Name or case conflict") }
                left = try l.first.map { try CompareStamp($0) }
                right = try r.first.map { try CompareStamp($0) }
                try left?.validateChild(of: a)
                try right?.validateChild(of: b)
                if let left, let right {
                    guard left.directory == right.directory else { throw CompareProblem("File vs folder") }
                    if left.directory {
                        try compare(left, right, prefix: path + "/", parents: chain)
                    } else if try sameData(left, right) {
                        result.matching += 1
                    } else {
                        let first = (left.modified, left.modifiedNanos), second = (right.modified, right.modifiedNanos)
                        add(first == second ? .changed : first > second ? .leftNewer : .rightNewer)
                    }
                } else if let only = left ?? right {
                    // A missing folder is one selectable, reversible copy. Validate
                    // every descendant before offering the whole tree to sync.
                    var contents: [CompareStamp] = []
                    if only.directory { try collect(only, into: &contents, depth: chain.count) }
                    add(left == nil ? .rightOnly : .leftOnly, contents: contents)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { add(.excluded, error.localizedDescription) }
        }
        try a.check()
        try b.check()
    }

    private func collect(_ folder: CompareStamp, into contents: inout [CompareStamp], depth: Int) throws {
        guard depth < 256 else { throw CompareProblem("Folders nested too deeply") }
        for group in try listing(folder).values {
            try checkpoint()
            guard group.count == 1 else { throw CompareProblem("Name or case conflict") }
            let child = try CompareStamp(group[0])
            try child.validateChild(of: folder)
            contents.append(child)
            if child.directory { try collect(child, into: &contents, depth: depth + 1) }
        }
        try folder.check()
    }

    private func sameData(_ a: CompareStamp, _ b: CompareStamp) throws -> Bool {
        if a.identity == b.identity { return true }
        guard a.size == b.size else { return false }
        let left = try a.reader()
        defer { try? left.close() }
        let right = try b.reader()
        defer { try? right.close() }
        var remaining = a.size
        var equal = true
        while remaining > 0 {
            try checkpoint()
            let count = Int(min(remaining, 1_048_576))
            guard let first = try left.read(upToCount: count), let second = try right.read(upToCount: count),
                  first.count == count, second.count == count else { throw CompareProblem.changed }
            if first != second { equal = false; break }
            remaining -= Int64(count)
        }
        try a.check()
        try b.check()
        return equal
    }
}
