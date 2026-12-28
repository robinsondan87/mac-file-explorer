import Darwin
import Foundation

struct FileItem: Hashable, Sendable {
    let url: URL
    let name: String
    let isFolder: Bool
    let isHidden: Bool
    let size: Int64?
    let modified: Date?
    let kind: String
    let isLink: Bool
    var cloud: CloudStatus? = nil
    var tags: [String] = []
}

enum Files {
    private static let manager = FileManager.default
    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey,
        .fileSizeKey, .contentModificationDateKey, .localizedTypeDescriptionKey
    ]

    static func item(_ url: URL) throws -> FileItem {
        try describe(url, as: url)
    }

    private static func describe(_ url: URL, as path: URL) throws -> FileItem {
        let values = try url.resourceValues(forKeys: keys)
        let link = values.isSymbolicLink == true
        let target = link ? try? url.resolvingSymlinksInPath().resourceValues(
            forKeys: [.isDirectoryKey, .isPackageKey]
        ) : values
        let folder = target?.isDirectory == true && target?.isPackage != true
        let cloud = link ? nil : CloudStatus.read(url, folder: folder)
        let tags: [String]
        if link || url.onExternalVolume || cloud?.canRead == false { tags = [] }
        else { tags = (try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? [] }
        return FileItem(
            url: path, name: path.lastPathComponent,
            isFolder: folder, isHidden: values.isHidden == true,
            size: values.isDirectory == true || folder ? nil : values.fileSize.map(Int64.init),
            modified: values.contentModificationDate,
            kind: link ? "Symbolic link" : folder ? "File folder" : values.localizedTypeDescription ?? "File",
            isLink: link, cloud: cloud, tags: tags
        )
    }

    static func list(_ folder: URL, hidden: Bool) throws -> [FileItem] {
        // Foundation won't enumerate a symlink as a directory. Read its target,
        // but keep the user's route for breadcrumbs, navigation and selection.
        let root = folder.resolvingSymlinksInPath()
        var fields = keys
        if !root.onExternalVolume, CloudStatus.Provider.at(root) == nil { fields.insert(.tagNamesKey) }
        let children = try manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: Array(fields),
            options: hidden ? [] : [.skipsHiddenFiles]
        )
        return children.compactMap { child in
            let path = folder.appendingPathComponent(child.lastPathComponent, isDirectory: child.hasDirectoryPath)
            // One file disappearing mid-read shouldn't hide the other entries.
            return try? describe(child, as: path)
        }
    }

    static func search(_ folder: URL, query: String, hidden: Bool, limit: Int,
                       progress: (([FileItem]) -> Void)? = nil, cancelled: () -> Bool) throws -> [FileItem] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, limit > 0, !cancelled() else { return [] }
        let predicate = namePredicate(text)
        return try search(folder, hidden: hidden, limit: limit, matching: {
            predicate.evaluate(with: $0.lastPathComponent)
        }, progress: progress, cancelled: cancelled)
    }

    static func namePredicate(_ text: String) -> NSPredicate {
        if text.contains("*") || text.contains("?") {
            // LIKE treats a trailing backslash as an invalid escape.
            return NSPredicate(format: "SELF LIKE[cd] %@", text.replacingOccurrences(of: "\\", with: "\\\\"))
        }
        return NSPredicate(format: "SELF CONTAINS[cd] %@", text)
    }

    static func search(_ folder: URL, hidden: Bool, limit: Int, recursive: Bool = true,
                       excluding: Set<String> = [], matching: (URL) -> Bool,
                       accepting: (FileItem) -> Bool = { _ in true },
                       progress: (([FileItem]) -> Void)?, cancelled: () -> Bool) throws -> [FileItem] {
        // NSDirectoryEnumerator doesn't descend into symlinks. Only resolve
        // the explicitly opened root, and skip unreadable subdirectories.
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !recursive { options.insert(.skipsSubdirectoryDescendants) }
        if !hidden { options.insert(.skipsHiddenFiles) }
        var rootError: Error?
        var started = false
        guard let iterator = manager.enumerator(
            at: folder.resolvingSymlinksInPath(), includingPropertiesForKeys: [], options: options,
            errorHandler: { _, error in
                if !started { rootError = error }
                return started
            }
        ) else { throw CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: folder]) }

        var results: [FileItem] = []
        var lastUpdate = Date.distantPast
        while results.count < limit, !cancelled(), let child = iterator.nextObject() as? URL {
            started = true
            if !excluding.isEmpty, child.hasDirectoryPath, excluding.contains(child.path) {
                iterator.skipDescendants()
                continue
            }
            guard matching(child) else { continue }
            let relative = child.pathComponents.suffix(iterator.level).joined(separator: "/")
            let path = folder.appendingPathComponent(relative, isDirectory: child.hasDirectoryPath)
            if let entry = try? describe(child, as: path), accepting(entry) {
                results.append(entry)
                if let progress, Date().timeIntervalSince(lastUpdate) > 0.6 {
                    progress(results)
                    lastUpdate = Date()
                }
            }
        }
        if let rootError { throw rootError }
        return results
    }

    static func validate(_ name: String) throws {
        // A combining mark after "/" can hide the separator from a Swift
        // Character comparison. The filesystem still treats its byte as "/".
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name != ".", name != "..", !name.utf8.contains(0x2F), !name.utf8.contains(0) else {
            throw FileProblem("Enter a file or folder name without a slash. “.” and “..” are reserved.")
        }
    }

    static func validateSource(_ url: URL) throws {
        guard url.isFileURL, url.path.utf8.first == 0x2F, url.path != "/", !url.path.utf8.contains(0),
              !["", ".", ".."].contains(url.lastPathComponent) else {
            throw FileProblem("Choose a file or folder inside a drive.")
        }
    }

    static func validateFolder(_ url: URL) throws {
        guard url.isFileURL, url.path.utf8.first == 0x2F, !url.path.utf8.contains(0) else {
            throw FileProblem("Choose a folder on a drive.")
        }
    }

    static func createFolder(in folder: URL, name: String) throws -> URL {
        try validateFolder(folder)
        try validate(name)
        let url = folder.appendingPathComponent(name, isDirectory: true)
        try manager.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    static func createFile(in folder: URL, name: String) throws -> URL {
        try validateFolder(folder)
        try validate(name)
        let url = folder.appendingPathComponent(name, isDirectory: false)
        try Data().write(to: url, options: .withoutOverwriting)
        return url
    }

    static func rename(_ source: URL, to name: String) throws -> URL {
        try validateSource(source)
        try validate(name)
        let destination = source.deletingLastPathComponent().appendingPathComponent(
            name, isDirectory: source.hasDirectoryPath
        )
        try moveExclusive(source, to: destination)
        return destination
    }

    // lstat also sees dangling links, which fileExists(atPath:) misses.
    private static func occupied(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    static func uniqueName(_ name: String, in folder: URL) -> String {
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        var candidate = name
        var number = 2
        while occupied(folder.appendingPathComponent(candidate, isDirectory: false)) {
            candidate = "\(base) (\(number))" + (ext.isEmpty ? "" : ".\(ext)")
            number += 1
        }
        return candidate
    }

    static func moveExclusive(_ source: URL, to destination: URL) throws {
        // Check and move in a single operation, including case-only renames.
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) != 0 else { return }
        let code = errno
        if code == EEXIST || code == ENOTEMPTY {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: destination])
        }
        if code == EXDEV || code == ENOTSUP {
            // FileManager handles cross-volume transfers and non-APFS volumes.
            guard !occupied(destination) else {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: destination])
            }
            try manager.moveItem(at: source, to: destination)
            return
        }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    static func transfer(_ source: URL, to folder: URL, move: Bool, keepBoth: Bool) throws -> URL {
        try validateSource(source)
        try validateFolder(folder)
        var original = stat()
        guard lstat(source.path, &original) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if move, try sameItem(source.deletingLastPathComponent(), folder) { return source }
        if original.st_mode & S_IFMT == S_IFDIR {
            try checkDestination(folder, outside: source)
        }
        let name = keepBoth ? uniqueName(source.lastPathComponent, in: folder) : source.lastPathComponent
        let destination = folder.appendingPathComponent(name, isDirectory: source.hasDirectoryPath)
        if move {
            try moveExclusive(source, to: destination)
        } else {
            try manager.copyItem(at: source, to: destination)
        }
        return destination
    }

    static func checkDestination(_ folder: URL, outside source: URL) throws {
        // Foundation can shorten /private/var to /var. Walk the full physical
        // path so that /private is still checked. Compare identity to also
        // catch symlinks and case differences on case-insensitive volumes.
        guard let path = realpath(folder.path, nil) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { free(path) }
        var ancestor = URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)
        while true {
            if try sameItem(source, ancestor) {
                throw FileProblem("Choose a destination outside “\(source.lastPathComponent)”. A folder cannot contain itself.")
            }
            if ancestor.path == "/" { break }
            ancestor.deleteLastPathComponent()
        }
    }

    static func sameItem(_ a: URL, _ b: URL) throws -> Bool {
        var left = stat()
        var right = stat()
        guard stat(a.path, &left) == 0, stat(b.path, &right) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return left.st_dev == right.st_dev && left.st_ino == right.st_ino
    }

    static func trash(_ source: URL) throws -> URL {
        try validateSource(source)
        var destination: NSURL?
        try manager.trashItem(at: source, resultingItemURL: &destination)
        guard let url = destination as URL? else {
            throw FileProblem("macOS did not report a location in the Trash. Check the Trash before trying again.")
        }
        NotificationCenter.default.post(name: Notification.Name("Explorer.didTrash"), object: nil,
                                        userInfo: ["from": source, "to": url])
        return url
    }

    private struct FileProblem: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}

extension Files {
    // Search results may include both a folder and items inside it. Moving the
    // latter separately could split up the tree and defeat a subsequent undo.
    static func topLevel(_ urls: [URL]) -> [URL] {
        guard urls.count > 1 else { return urls }
        var paths = Set<String>()
        let distinct = urls.filter { paths.insert($0.path).inserted }
        return distinct.filter { url in
            var parent = url.deletingLastPathComponent()
            while parent.path != "/" && !parent.path.isEmpty {
                if paths.contains(parent.path) {
                    var info = stat()
                    if lstat(parent.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR { return false }
                }
                let next = parent.deletingLastPathComponent()
                if next == parent { break }
                parent = next
            }
            return true
        }
    }
}

extension Files {
    /// Stage once on the destination volume, then publish the finished ZIP
    /// through the same exclusive rename used by other file operations.
    static func compress(_ urls: [URL]) throws -> URL {
        guard let first = urls.first else { throw FileProblem("Select at least one item.") }
        let folder = first.deletingLastPathComponent()
        for url in urls {
            try validateSource(url)
            guard url.deletingLastPathComponent().path == folder.path else {
                throw FileProblem("Choose items from the same folder.")
            }
        }
        let base = urls.count == 1 ? first.deletingPathExtension().lastPathComponent : "Archive"
        let name = uniqueName(base + ".zip", in: folder)
        let output = folder.appendingPathComponent(name, isDirectory: false)
        let staging = folder.appendingPathComponent(".explorer-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        let archive = staging.appendingPathComponent("output.zip", isDirectory: false)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = folder
        // Store symlinks as links. Prefix every input so that even names beginning
        // with "-" are always paths. Do not inherit command-line option variables.
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        process.arguments = ["-qry", "-nw", archive.path] + urls.map { "./" + $0.lastPathComponent }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw FileProblem("The ZIP could not be completed. Check available disk space and permissions.")
        }
        try moveExclusive(archive, to: output)
        return output
    }
}
