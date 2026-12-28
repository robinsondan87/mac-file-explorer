import Darwin
import Foundation

/// macOS can pause the caller while resolving a remote drive's icon, space
/// statistics or permissions. The sidebar needs only the cached mount table.
enum DriveList {
    struct Entry {
        let root: URL
        let local: Bool
        let source: URL?
    }

    static func snapshot() -> [Entry] {
        var buffer: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&buffer, MNT_NOWAIT)
        guard let buffer else { return [] }
        defer { free(buffer) }
        func path<T>(_ value: inout T) -> String {
            withUnsafeBytes(of: &value) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
        }
        return (0..<Int(count)).compactMap { idx in
            var stat = buffer[idx]
            guard stat.f_flags & UInt32(MNT_DONTBROWSE) == 0 else { return nil }
            let point = path(&stat.f_mntonname)
            guard point.hasPrefix("/Volumes/") else { return nil }
            let local = stat.f_flags & UInt32(MNT_LOCAL) != 0
            let source = local ? nil : server(path(&stat.f_mntfromname))
            return Entry(root: URL(fileURLWithPath: point, isDirectory: true), local: local, source: source)
        }
    }

    static func server(_ path: String) -> URL? {
        guard var parts = URLComponents(string: path.hasPrefix("//") ? "smb:" + path : path),
              ["smb", "https", "http"].contains(parts.scheme ?? "") else { return nil }
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }
}

extension URL {
    var onExternalVolume: Bool { isFileURL && path.hasPrefix("/Volumes/") }
    // File Provider roots live in the user's home, but a stopped sync
    // extension can block open(2) just like an unreachable network share.
    var mayBlockOnAccess: Bool { onExternalVolume || CloudStatus.Provider.at(self) != nil }
}
