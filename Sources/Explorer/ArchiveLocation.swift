import Foundation
import UniformTypeIdentifiers

/// Archive URLs look like the Mac path in the address bar, but are never file
/// URLs. The query marks the boundary even when a folder's name ends in .zip.
struct ArchiveLocation: Equatable, Sendable {
    let source: URL
    let path: String
    let folder: Bool

    init(source: URL, path: String = "", folder: Bool = true) {
        self.source = source
        self.path = path
        self.folder = folder
    }
    var url: URL {
        var address = URLComponents()
        address.scheme = "archive"
        address.host = "local"
        address.path = source.path + (path.isEmpty ? "" : "/" + path) + (folder ? "/" : "")
        address.queryItems = [URLQueryItem(name: "root", value: source.path)]
        return address.url!
    }
    var parent: URL {
        if path.isEmpty { return source.deletingLastPathComponent() }
        return ArchiveLocation(source: source, path: (path as NSString).deletingLastPathComponent).url
    }

    private static let cache: NSCache<NSURL, ArchiveReader> = {
        let cache = NSCache<NSURL, ArchiveReader>()
        cache.countLimit = 3
        cache.totalCostLimit = 120_000
        return cache
    }()
    func reader() throws -> ArchiveReader {
        if let index = Self.cache.object(forKey: source as NSURL), index.isCurrent() { return index }
        let index = try ArchiveReader(source)
        Self.cache.setObject(index, forKey: source as NSURL, cost: index.members.count)
        return index
    }
    func item(_ entry: ArchiveMember) -> FileItem {
        let location = ArchiveLocation(source: source, path: entry.path, folder: entry.isFolder)
        let kind = entry.isFolder ? "File folder" : UTType(filenameExtension: location.url.pathExtension)?.localizedDescription ?? "File"
        return FileItem(url: location.url, name: entry.name, isFolder: entry.isFolder,
                        isHidden: entry.name.hasPrefix("."), size: entry.size, modified: entry.modified,
                        kind: kind, isLink: false)
    }
    func items(hidden: Bool, query: String = "", limit: Int = .max) throws -> [FileItem] {
        let index = try reader()
        if query.isEmpty { return try index.list(path, hidden: hidden).map(item) }
        let prefix = path.isEmpty ? "" : path + "/"
        guard let filter = SearchFilter(query), filter.field != .content else { return [] }
        let match = filter.name
        let matches = index.members.lazy.filter { entry in
            guard entry.path.hasPrefix(prefix), match.evaluate(with: entry.name) else { return false }
            return hidden || !entry.path.dropFirst(prefix.count).split(separator: "/").contains {
                $0.hasPrefix(".") || $0 == "__MACOSX"
            }
        }.map(item).filter(filter.acceptsAttributes)
        return Array(matches.prefix(limit))
    }

    static func resolve(_ path: String) -> URL? {
        var cursor = URL(fileURLWithPath: path, isDirectory: true)
        while cursor.path != "/" && !cursor.path.isEmpty {
            if ArchiveReader.supports(cursor) {
                var directory: ObjCBool = false
                if FileManager.default.fileExists(atPath: cursor.path, isDirectory: &directory), !directory.boolValue {
                    let inner = String(path.dropFirst(cursor.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    return ArchiveLocation(source: URL(fileURLWithPath: cursor.path, isDirectory: false), path: inner).url
                }
            }
            cursor.deleteLastPathComponent()
        }
        return nil
    }
}

extension URL {
    var archive: ArchiveLocation? {
        guard scheme == "archive", let components = URLComponents(url: self, resolvingAgainstBaseURL: false),
              let root = components.queryItems?.first(where: { $0.name == "root" })?.value,
              root.hasPrefix("/"), path == root || path.hasPrefix(root + "/") else { return nil }
        let member = String(path.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return ArchiveLocation(source: URL(fileURLWithPath: root, isDirectory: false),
                              path: member, folder: hasDirectoryPath)
    }
}

/// Quick Look only needs one private file. Its lifetime is tied to the preview,
/// independent of the directory the user eventually extracts to.
final class ArchivePreview {
    let file: URL
    private let directory: URL
    init(_ location: ArchiveLocation) throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let reader = try location.reader()
        guard !location.path.isEmpty, let entry = reader.member(at: location.path),
              !entry.isFolder, let bytes = entry.size, bytes <= 64 * 1024 * 1024 else {
            throw CocoaError(.fileReadTooLarge)
        }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            guard let output = try reader.extract([location.path], to: tmp).first else { throw CocoaError(.fileNoSuchFile) }
            file = output
            directory = tmp
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }
    deinit { try? FileManager.default.removeItem(at: directory) }
}
