import CArchive
import Darwin
import Foundation

struct ArchiveMember: Hashable, Sendable {
    let path: String
    let isFolder: Bool
    let size: Int64?
    let modified: Date?

    var name: String { (path as NSString).lastPathComponent }
    fileprivate var parent: String { (path as NSString).deletingLastPathComponent }
}

private struct ArchiveProblem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
    static let changed = ArchiveProblem("The archive changed. Refresh it before extracting items.")
    static let tooLarge = ArchiveProblem("The archive exceeds the size or entry limit for safe browsing.")
    static let invalidPath = ArchiveProblem("This archive contains an unsafe or unsupported path.")
    static let missing = ArchiveProblem("The selected item is not in this archive.")
}

/// A destination can change or run out of space between exclusive renames.
/// Preserve successful outputs so the user can undo them as one batch.
struct ArchivePartialExtraction: LocalizedError {
    let outputs: [URL]
    let total: Int
    let cause: Error

    var errorDescription: String? {
        "Extracted \(outputs.count) of \(total) items. " + cause.localizedDescription
    }
}

/// An immutable index. The reader reopens the file only for extraction. It never
/// instructs libarchive to write to disk or to restore permissions or links.
final class ArchiveReader: Sendable {
    let source: URL
    let members: [ArchiveMember]
    private let entries: [String: ArchiveMember]
    private let children: [String: [ArchiveMember]]
    private let snapshot: Snapshot

    static func supports(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return [".zip", ".7z", ".rar", ".tar", ".tar.gz", ".tgz", ".tar.xz", ".txz",
                ".tar.bz2", ".tbz", ".tbz2"].contains { name.hasSuffix($0) }
    }

    init(_ source: URL) throws {
        self.source = source
        var index = [String: ArchiveMember]()
        var pathBytes = 0
        func add(_ item: ArchiveMember) throws {
            if let previous = index[item.path] {
                guard item.isFolder && previous.isFolder else {
                    throw ArchiveProblem("The archive has conflicting entries for “\(item.path)”.")
                }
                if item.modified != nil { index[item.path] = item }
                return
            }
            pathBytes += item.path.utf8.count
            guard index.count < 100_000, pathBytes <= 32 * 1024 * 1024 else { throw ArchiveProblem.tooLarge }
            index[item.path] = item
            let parent = item.parent
            if !parent.isEmpty {
                try add(ArchiveMember(path: parent, isFolder: true, size: nil, modified: nil))
            }
        }
        snapshot = try Self.scan(source) { _, _, member in
            try add(member)
            return true
        }
        entries = index
        members = Array(index.values)
        children = Dictionary(grouping: members, by: \.parent)
    }

    func isCurrent() -> Bool {
        let fd = open(source.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return (try? Snapshot(fd)) == snapshot
    }

    func member(at path: String) -> ArchiveMember? { entries[path] }

    func list(_ path: String, hidden: Bool) throws -> [ArchiveMember] {
        guard path.isEmpty || entries[path]?.isFolder == true else { throw ArchiveProblem.missing }
        return (children[path] ?? []).filter { hidden || ($0.name.utf8.first != 46 && $0.name != "__MACOSX") }
    }

    /// Extract selected items by basename. An empty selection means the entire archive.
    /// A parent and a selected descendant produce only one copy of the descendant.
    func extract(_ paths: [String], to directory: URL) throws -> [URL] {
        guard directory.isFileURL else { throw ArchiveProblem.invalidPath }
        let selected = Set(paths)
        var roots = [ArchiveMember]()
        var seen = Set<String>()
        for path in paths where seen.insert(path).inserted {
            guard let item = entries[path] else { throw ArchiveProblem.missing }
            var parent = item.parent
            while !parent.isEmpty && !selected.contains(parent) { parent = entries[parent]?.parent ?? "" }
            if parent.isEmpty { roots.append(item) }
        }
        if paths.isEmpty { roots = children[""] ?? [] }
        if roots.isEmpty { return [] }

        let manager = FileManager.default
        let staging = directory.appendingPathComponent(".explorer-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        let base = open(staging.path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard base >= 0 else { throw systemError() }
        defer { close(base) }

        // Each selected root has its own numbered location until every entry
        // has been checked. This also handles selections with equal basenames.
        var files = [String: String]()
        var needed: Int64 = 0
        func plan(_ member: ArchiveMember, in parent: Int32, as name: String, at path: String) throws {
            if member.isFolder {
                guard mkdirat(parent, name, 0o700) == 0 else { throw systemError() }
                let folder = openat(parent, name, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard folder >= 0 else { throw systemError() }
                defer { close(folder) }
                try snapshot.mark(folder)
                for child in children[member.path] ?? [] {
                    try plan(child, in: folder, as: child.name, at: path + "/" + child.name)
                }
            } else {
                files[member.path] = path
                needed += member.size ?? 0
            }
        }
        for (i, member) in roots.enumerated() { try plan(member, in: base, as: String(i), at: String(i)) }
        if let free = try? manager.attributesOfFileSystem(forPath: staging.path)[.systemFreeSize] as? Int64,
           needed > free { throw ArchiveProblem("There isn’t enough free space for these items.") }

        _ = try Self.scan(source, expecting: snapshot) { reader, archiveFD, member in
            guard !member.isFolder, let path = files.removeValue(forKey: member.path) else { return !files.isEmpty }
            guard entries[member.path] == member else { throw ArchiveProblem.changed }
            let fd = openat(base, path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw systemError() }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try snapshot.mark(fd)
            try Self.write(reader, member, from: archiveFD, to: handle)
            try handle.close()
            // A preview near the beginning of a compressed tar should not
            // require decoding the rest of the archive a second time.
            return !files.isEmpty
        }
        guard files.isEmpty else { throw ArchiveProblem.changed }

        var published = [URL]()
        do {
            for (i, member) in roots.enumerated() {
                let output = directory.appendingPathComponent(Files.uniqueName(member.name, in: directory),
                                                               isDirectory: member.isFolder)
                try Files.moveExclusive(staging.appendingPathComponent(String(i)), to: output)
                published.append(output)
            }
        } catch {
            if published.isEmpty { throw error }
            throw ArchivePartialExtraction(outputs: published, total: roots.count, cause: error)
        }
        return published
    }

    private static func write(_ reader: OpaquePointer, _ member: ArchiveMember, from fd: Int32,
                              to handle: FileHandle) throws {
        let expected = try RARChecksum.expected(reader, fd: fd)
        var checksum: uLong = 0
        var remaining = member.size ?? 0
        var buffer = Data(count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { archive_read_data(reader, $0.baseAddress, $0.count) }
            guard count >= 0 else { throw readError(reader) }
            if count == 0 { break }
            guard count <= remaining else { throw ArchiveProblem.tooLarge }
            if expected != nil {
                checksum = buffer.withUnsafeBytes { bytes in
                    crc32(checksum, bytes.bindMemory(to: UInt8.self).baseAddress, UInt32(count))
                }
            }
            try handle.write(contentsOf: buffer.prefix(count))
            remaining -= Int64(count)
        }
        guard remaining == 0 else { throw ArchiveProblem("“\(member.name)” is incomplete.") }
        if let expected, expected != checksum {
            throw ArchiveProblem("“\(member.name)” failed its RAR checksum. The archive may be damaged.")
        }
        if let date = member.modified, let seconds = Int(exactly: date.timeIntervalSince1970) {
            let time = timeval(tv_sec: seconds, tv_usec: 0)
            _ = futimes(handle.fileDescriptor, [time, time])
        }
    }

    private static func scan(_ source: URL, expecting: Snapshot? = nil,
                             visit: (OpaquePointer, Int32, ArchiveMember) throws -> Bool) throws -> Snapshot {
        guard source.isFileURL else { throw ArchiveProblem.invalidPath }
        let fd = open(source.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw systemError() }
        defer { close(fd) }
        let snapshot = try Snapshot(fd)
        if let expecting, expecting != snapshot { throw ArchiveProblem.changed }
        guard let reader = archive_read_new() else { throw ArchiveProblem("Cannot start the archive reader.") }
        defer { archive_read_free(reader) }

        // Only enable built-in codecs. The catch-all support functions can
        // register other filters that spawn helper processes.
        guard archive_read_support_filter_gzip(reader) == 0,
              archive_read_support_filter_bzip2(reader) == 0,
              archive_read_support_filter_xz(reader) == 0,
              archive_read_support_format_zip(reader) == 0,
              archive_read_support_format_7zip(reader) == 0,
              archive_read_support_format_rar(reader) == 0,
              archive_read_support_format_rar5(reader) == 0,
              archive_read_support_format_tar(reader) == 0,
              archive_read_open_fd(reader, fd, 64 * 1024) == 0 else { throw readError(reader) }

        let gib: Int64 = 1 << 30
        var allowance = min(16 * gib, max(512 << 20, min(snapshot.size, gib) * 1000))
        var entry: OpaquePointer?
        var count = 0
        while true {
            let status = archive_read_next_header(reader, &entry)
            if status == 1 { break } // ARCHIVE_EOF
            guard status == 0, let entry else { throw readError(reader) }
            count += 1
            guard count <= 100_000 else { throw ArchiveProblem.tooLarge }
            let type = archive_entry_filetype(entry)
            guard type == S_IFREG || type == S_IFDIR,
                  archive_entry_hardlink(entry) == nil, archive_entry_symlink(entry) == nil else {
                throw ArchiveProblem("This archive contains a link or special file. Only regular files and folders are supported.")
            }
            guard archive_entry_is_encrypted(entry) == 0 else {
                throw ArchiveProblem("Password-protected archives are not supported.")
            }
            let isFolder = type == S_IFDIR
            let path = try normalizedPath(entry)
            if path.isEmpty && isFolder { continue } // tar's explicit ./ root
            guard !path.isEmpty else { throw ArchiveProblem.invalidPath }
            let size = archive_entry_size(entry)
            guard size >= 0, size <= allowance, isFolder || archive_entry_size_is_set(entry) != 0 else {
                throw ArchiveProblem.tooLarge
            }
            allowance -= size
            let seconds = archive_entry_mtime(entry)
            // Avoid dates outside the supported calendar range (years 1–9999).
            let modified = archive_entry_mtime_is_set(entry) != 0 && (-62_135_596_800...253_402_300_799).contains(seconds)
                ? Date(timeIntervalSince1970: TimeInterval(seconds)) : nil
            let item = ArchiveMember(path: path, isFolder: isFolder, size: isFolder ? nil : size, modified: modified)
            if try !visit(reader, fd, item) { break }
        }
        guard try Snapshot(fd) == snapshot else { throw ArchiveProblem.changed }
        return snapshot
    }

    private static func normalizedPath(_ entry: OpaquePointer) throws -> String {
        guard let pointer = archive_entry_pathname_utf8(entry) ?? archive_entry_pathname(entry),
              let raw = String(validatingUTF8: pointer), raw.utf8.count <= 1024,
              raw.utf8.first != 47, !raw.utf8.contains(92), !raw.utf8.contains(58) else {
            throw ArchiveProblem.invalidPath
        }
        // Split on the actual separator byte, including before combining marks.
        let components = raw.utf8.split(separator: 47).map { String(decoding: $0, as: UTF8.self) }.filter { $0 != "." }
        guard components.count <= 64, components.allSatisfy({ $0 != ".." && $0.utf8.count <= 255 }) else {
            throw ArchiveProblem.invalidPath
        }
        return components.joined(separator: "/")
    }

    private static func readError(_ reader: OpaquePointer) -> ArchiveProblem {
        let message = archive_error_string(reader).map { String(cString: $0) } ?? "Unsupported or damaged format."
        return ArchiveProblem("Couldn’t read the archive. " + message)
    }
}

private func systemError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

/// Bind expansion to the indexed file and carry its quarantine marker into
/// every output, including files extracted solely for preview.
private struct Snapshot: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let size: Int64
    let modified: Int
    let nanos: Int
    let quarantine: Data?
    private static let attribute = "com.apple.quarantine"

    init(_ fd: Int32) throws {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw systemError() }
        guard info.st_mode & S_IFMT == S_IFREG else { throw ArchiveProblem("Choose a regular archive file.") }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        modified = info.st_mtimespec.tv_sec
        nanos = info.st_mtimespec.tv_nsec
        var bytes = Data(count: 64 * 1024)
        let count = bytes.withUnsafeMutableBytes { fgetxattr(fd, Self.attribute, $0.baseAddress, $0.count, 0, 0) }
        if count < 0 {
            guard errno == ENOATTR || errno == ENOTSUP else { throw systemError() }
            quarantine = nil
        } else {
            quarantine = bytes.prefix(count)
        }
    }

    func mark(_ fd: Int32) throws {
        guard let quarantine else { return }
        let status = quarantine.withUnsafeBytes { fsetxattr(fd, Self.attribute, $0.baseAddress, $0.count, 0, 0) }
        guard status == 0 else {
            throw ArchiveProblem("Couldn’t preserve the archive’s quarantine marker on this drive.")
        }
    }
}
