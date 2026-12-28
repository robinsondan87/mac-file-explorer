import Foundation

enum Locations {
    static let home = URL(string: "explorer://home")!
    static let gallery = URL(string: "explorer://gallery")!
    static let trash = URL(string: "explorer://trash")!
    static let network = URL(string: "explorer://network")!
    static let computer = URL(string: "explorer://computer")!
    static let user = FileManager.default.homeDirectoryForCurrentUser
    static let root = URL(fileURLWithPath: "/", isDirectory: true)
    static var volumes: [URL] {
        [root] + DriveList.snapshot().map(\.root)
    }
    static let cloud: URL? = {
        let drive = user.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        return FileManager.default.fileExists(atPath: drive.path) ? drive : nil
    }()

    static func title(_ url: URL) -> String {
        if url == home { return "Home" }
        if url == gallery { return "Gallery" }
        if url == computer { return "This Mac" }
        if url.path == "/" { return FileManager.default.displayName(atPath: "/") }
        if url.path == cloud?.path { return "iCloud Drive" }
        return url.lastPathComponent
    }

    static func displayPath(_ url: URL) -> String {
        url.isFileURL || url.scheme == "archive" ? url.path : title(url)
    }

    static func parent(_ url: URL) -> URL? {
        if let archive = url.archive { return archive.parent }
        if url == home { return nil }
        if url == computer { return home }
        if url.path == "/" || url.deletingLastPathComponent().path == "/Volumes" { return computer }
        return url.deletingLastPathComponent()
    }

    static func ancestors(of url: URL) -> [URL] {
        var result = [url]
        var current = url
        while current.isFileURL || current.scheme == "archive", let higher = parent(current), higher != current {
            result.append(higher)
            current = higher
        }
        return result.reversed()
    }

    static func resolve(_ text: String, relativeTo base: URL) -> URL? {
        var raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("\""), raw.hasSuffix("\""), raw.count > 1 {
            raw = String(raw.dropFirst().dropLast())
        }
        guard !raw.isEmpty else { return nil }
        if raw.lowercased() == "this mac" || raw.lowercased() == "this pc" { return computer }
        if raw.lowercased() == "home" { return home }
        if raw.hasPrefix("file://"), let url = URL(string: raw), url.isFileURL { return url.standardizedFileURL }
        let path = (raw as NSString).expandingTildeInPath
        let directory = base.isFileURL || base.scheme == "archive" ? base : user
        let absolute = path.hasPrefix("/") ? path : (directory.path as NSString).appendingPathComponent(path)
        let candidate = URL(fileURLWithPath: absolute, isDirectory: absolute.hasSuffix("/")).standardizedFileURL
        // URL(fileURLWithPath:) can stat the path to infer a directory.
        // Resolve remote file types on the controller's worker instead.
        if candidate.mayBlockOnAccess && Thread.isMainThread { return candidate }
        let result = URL(fileURLWithPath: absolute).standardizedFileURL
        if result.pathComponents.contains(where: { $0.contains(".") }),
           let virtual = ArchiveLocation.resolve(result.path) { return virtual }
        return result
    }
}

enum SearchArea: String, Codable, CaseIterable {
    case folder = "This Folder Only"
    case recursive = "Include Subfolders"
    case mac = "This Mac"
}

struct Visit: Equatable, Codable {
    let folder: URL
    var query = ""
    var selection: [URL] = []
    // Older workspace snapshots don't specify a scope.
    var area: SearchArea?
    var searchArea: SearchArea {
        if inArchive { return .recursive }
        return area ?? (folder == Locations.computer ? .mac : .recursive)
    }
    var inArchive: Bool { folder.scheme == "archive" }
    var scope: URL { folder.isFileURL || inArchive ? folder : Locations.user }
    var searching: Bool { !query.isEmpty }
    var overview: Bool { !searching && !folder.isFileURL && !inArchive }
    var title: String { searching ? "Search · " + query : Locations.title(folder) }
}

final class ExplorerTab {
    var current: Visit
    private(set) var back: [Visit] = []
    private(set) var forward: [Visit] = []
    var folderViews = [String: FolderViewSettings]()
    var viewMode: FileViewMode?
    var grid: Bool
    var iconSize: Int = {
        let size = UserDefaults.standard.integer(forKey: "iconSize")
        return [32, 48, 74, 128].contains(size) ? size : 74
    }()
    var sortKey = "name"
    var ascending = true
    init(_ folder: URL, grid: Bool = false) {
        current = Visit(folder: folder)
        self.grid = grid
    }

    func go(_ visit: Visit) {
        if current.folder != visit.folder || current.query != visit.query || current.searchArea != visit.searchArea {
            back.append(current)
            if back.count > 150 { back.removeFirst() }
            forward.removeAll()
        }
        current = visit
    }

    func previous() {
        guard let visit = back.popLast() else { return }
        forward.append(current)
        current = visit
    }

    func next() {
        guard let visit = forward.popLast() else { return }
        back.append(current)
        current = visit
    }
}

final class FolderObserver {
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    func watch(_ url: URL?, onChange: @escaping () -> Void) {
        stop()
        guard let url else { return }
        if url.mayBlockOnAccess {
            // A disconnected NAS can block open(2) for minutes. Keep the
            // browser responsive and ignore a late watch after navigation.
            let token = UUID()
            request = token
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
                guard fd >= 0 else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, request == token else { close(fd); return }
                    install(fd, onChange: onChange)
                }
            }
        } else { install(open(url.path, O_EVTONLY | O_CLOEXEC), onChange: onChange) }
    }
    private var request: UUID?
    private func install(_ fd: Int32, onChange: @escaping () -> Void) {
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .revoke, .attrib], queue: .main)
        self.source = source
        source.setEventHandler { [weak self] in
            guard let self else { return }
            pending?.cancel()
            let work = DispatchWorkItem(block: onChange)
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    func stop() {
        request = nil
        source?.cancel()
        source = nil
        pending?.cancel()
    }
    deinit { stop() }
}
