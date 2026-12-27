import Foundation

enum Locations {
    static let home = URL(string: "explorer://home")!
    static let computer = URL(string: "explorer://computer")!
    static let user = FileManager.default.homeDirectoryForCurrentUser
    static let root = URL(fileURLWithPath: "/", isDirectory: true)
    static var volumes: [URL] {
        let disks = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil,
                                                          options: [.skipHiddenVolumes]) ?? []
        return [root] + disks.filter { $0.path.hasPrefix("/Volumes/") }
    }
    static let cloud: URL? = {
        let drive = user.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        return FileManager.default.fileExists(atPath: drive.path) ? drive : nil
    }()

    static func title(_ url: URL) -> String {
        if url == home { return "Home" }
        if url == computer { return "This Mac" }
        if url.path == "/" { return FileManager.default.displayName(atPath: "/") }
        if url.path == cloud?.path { return "iCloud Drive" }
        return url.lastPathComponent
    }

    static func parent(_ url: URL) -> URL? {
        if url == home { return nil }
        if url == computer { return home }
        if url.path == "/" || url.deletingLastPathComponent().path == "/Volumes" { return computer }
        return url.deletingLastPathComponent()
    }

    static func ancestors(of url: URL) -> [URL] {
        var result = [url]
        var current = url
        while current.isFileURL, let higher = parent(current), higher != current {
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
        let absolute = path.hasPrefix("/") ? path : (base.isFileURL ? base : user).appendingPathComponent(path).path
        return URL(fileURLWithPath: absolute).standardizedFileURL
    }
}

struct Visit: Equatable {
    let folder: URL
    var query = ""
    var selection: [URL] = []
    var scope: URL { folder.isFileURL ? folder : Locations.user }
    var searching: Bool { !query.isEmpty }
    var overview: Bool { !searching && !folder.isFileURL }
    var title: String { searching ? "Search · " + query : Locations.title(folder) }
}

final class ExplorerTab {
    var current: Visit
    private(set) var back: [Visit] = []
    private(set) var forward: [Visit] = []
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
        if current.folder != visit.folder || current.query != visit.query {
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
        let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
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
        source?.cancel()
        source = nil
        pending?.cancel()
    }
    deinit { stop() }
}
