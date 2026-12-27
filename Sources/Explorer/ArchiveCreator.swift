import Darwin
import Foundation

enum ArchiveFormat: String, CaseIterable, Sendable {
    case zip = "ZIP", sevenZip = "7z", tar = "TAR"
    case tarGzip = "TAR.GZ", tarBzip2 = "TAR.BZ2", tarXZ = "TAR.XZ"

    fileprivate var flags: [String] {
        switch self {
        case .zip: return ["--format", "zip"]
        case .sevenZip: return ["--format", "7zip"]
        case .tar: return []
        case .tarGzip: return ["-z"]
        case .tarBzip2: return ["-j"]
        case .tarXZ: return ["-J"]
        }
    }
}

enum ArchiveCreator {
    private struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func create(_ urls: [URL], format: ArchiveFormat) throws -> URL {
        if format == .zip { return try Files.compress(urls) }
        guard let first = urls.first else { throw Problem("Select at least one item.") }
        let folder = first.deletingLastPathComponent()
        for url in urls {
            try Files.validateSource(url)
            guard url.deletingLastPathComponent().path == folder.path else {
                throw Problem("Choose items from the same folder.")
            }
        }

        // bsdtar can silently omit sockets and some special files. Check the
        // selection before starting, then verify the finished index before
        // making the archive visible to the user.
        var count = 0
        for url in urls { try inspect(url, depth: 1, count: &count) }
        let manager = FileManager.default
        let staging = folder.appendingPathComponent(".explorer-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        let suffix = "." + format.rawValue.lowercased()
        let file = staging.appendingPathComponent("output" + suffix, isDirectory: false)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.currentDirectoryURL = folder
        process.environment = ["COPYFILE_DISABLE": "1", "LC_ALL": "en_US.UTF-8", "PATH": "/usr/bin:/bin"]
        // Prefix each input as bsdtar treats @foo as another archive to read.
        process.arguments = ["-cf", file.path] + format.flags
            + ["--no-mac-metadata", "--no-xattrs", "--no-acls", "--no-fflags", "--"]
            + urls.map { "./" + $0.lastPathComponent }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw Problem("Couldn’t finish the \(format.rawValue) file. Check available space and permissions.")
        }
        guard try ArchiveReader(file).members.count == count else {
            throw Problem("The selection changed while compressing. Please try again.")
        }
        let base = urls.count == 1 ? first.deletingPathExtension().lastPathComponent : "Archive"
        let output = try destination(in: folder, base: base, suffix: suffix)
        try Files.moveExclusive(file, to: output)
        return output
    }

    private static func inspect(_ url: URL, depth: Int, count: inout Int) throws {
        guard count < 100_000, depth <= 64 else { throw Problem("This selection exceeds the archive entry limit.") }
        count += 1
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return
        case S_IFDIR:
            for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                try inspect(child, depth: depth + 1, count: &count)
            }
        default: throw Problem("“\(url.lastPathComponent)” is a link or special file. Choose regular files and folders.")
        }
    }

    // Keep multipart extensions intact so a second copy opens as e.g. Report (2).tar.gz.
    private static func destination(in folder: URL, base: String, suffix: String) throws -> URL {
        var number = 1
        var info = stat()
        while true {
            let name = base + (number == 1 ? "" : " (\(number))") + suffix
            let url = folder.appendingPathComponent(name, isDirectory: false)
            if lstat(url.path, &info) != 0 {
                if errno == ENOENT { return url }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            number += 1
        }
    }
}
