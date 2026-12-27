import Darwin
import Foundation

/// Finder can rename a file when moving it to Trash. Trust a recorded
/// original location only for the exact directory entry Explorer trashed.
struct TrashItem: Sendable {
    let url: URL
    let original: URL?
    let deleted: Date?
    let size: Int64?
    let folder: Bool
    fileprivate let identity: String
    fileprivate let parentIdentity: String?
    var name: String { (original ?? url).lastPathComponent }
}

struct TrashInventory {
    var items = [TrashItem]()
    var limited = false
}

struct TrashProblem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// File operations post from worker threads. Keep only the mapping in
/// preferences, never the contents of Trash or a list of Finder's files.
final class TrashStore: @unchecked Sendable {
    static let shared = TrashStore()
    private static let key = "Explorer.trashRecords.v1"
    private struct Record: Codable, Equatable {
        let source: URL
        let destination: URL
        let identity: String
        let parentIdentity: String?
        let date: Date
    }

    private let defaults: UserDefaults
    private let notifications: NotificationCenter
    private let queue = DispatchQueue(label: "Explorer.TrashStore")
    private var observer: NSObjectProtocol?
    private var records = [String: Record]()
    private var pending = false

    init(defaults: UserDefaults = .standard, notifications: NotificationCenter = .default) {
        self.defaults = defaults
        self.notifications = notifications
        if let data = defaults.data(forKey: Self.key),
           let saved = try? PropertyListDecoder().decode([Record].self, from: data) {
            for record in saved where record.destination.isFileURL && record.source.isFileURL {
                records[record.destination.path] = record
            }
        }
    }

    @MainActor static func start() { shared.observe() }

    func observe() {
        queue.sync {
            guard observer == nil else { return }
            observer = notifications.addObserver(forName: .init("Explorer.didTrash"),
                                                 object: nil, queue: nil) { [weak self] event in
                guard let source = event.userInfo?["from"] as? URL,
                      let destination = event.userInfo?["to"] as? URL else { return }
                self?.remember(source, destination)
            }
        }
    }

    deinit { if let observer { notifications.removeObserver(observer) } }

    private static func stamp(_ info: stat) -> String {
        let id = FileIdentity(info)
        return "\(id.device):\(id.inode):\(id.birthSeconds):\(id.birthNanos)"
    }

    private static func directoryID(_ folder: URL) -> String? {
        var info = stat()
        guard folder.isFileURL, stat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return stamp(info)
    }

    private func remember(_ source: URL, _ destination: URL) {
        var info = stat()
        guard source.isFileURL, destination.isFileURL, source.path != "/", source.path != destination.path,
              lstat(destination.path, &info) == 0 else { return }
        let record = Record(source: source, destination: destination, identity: Self.stamp(info),
                            parentIdentity: Self.directoryID(source.deletingLastPathComponent()), date: Date())
        queue.sync {
            records[destination.path] = record
            scheduleSave()
        }
    }

    // Coalesce writes when moving a large selection. Flush on quit as well.
    private func scheduleSave() {
        guard !pending else { return }
        pending = true
        queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.save() }
    }

    func flush() { queue.sync { save() } }

    private func save() {
        guard pending else { return }
        pending = false
        let latest = Array(records.values.sorted { $0.date > $1.date }.prefix(2048))
        if records.count > latest.count { records = Dictionary(uniqueKeysWithValues: latest.map { ($0.destination.path, $0) }) }
        if latest.isEmpty { defaults.removeObject(forKey: Self.key) }
        else if let data = try? PropertyListEncoder().encode(latest) { defaults.set(data, forKey: Self.key) }
    }

    private static func trashFolders() -> [URL] {
        let manager = FileManager.default
        let home = manager.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
        var roots = [home]
        let keys: Set<URLResourceKey> = [.volumeIsLocalKey, .volumeIsReadOnlyKey]
        let drives = DriveList.snapshot().filter(\.local).map(\.root)
        for drive in drives {
            guard let info = try? drive.resourceValues(forKeys: keys), info.volumeIsLocal == true,
                  info.volumeIsReadOnly == false,
                  let folder = try? manager.url(for: .trashDirectory, in: .userDomainMask,
                                                appropriateFor: drive, create: false) else { continue }
            if !roots.contains(where: { $0.path == folder.path }) { roots.append(folder) }
        }
        return roots
    }

    func inventory(in folders: [URL]? = nil, list: (URL) throws -> [URL] = {
        try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [])
    }) -> TrashInventory {
        let saved = queue.sync { records }
        var inventory = TrashInventory()
        var seen = Set<String>()
        var obsolete = [Record]()

        // Foundation can report /var on the move and /private/var while
        // enumerating the same directory. Match by parent identity and
        // name so aliases don't create duplicates or lose the original path.
        var parents = [String: String]()
        func parentKey(_ folder: URL) -> String {
            if let existing = parents[folder.path] { return existing }
            let key = Self.directoryID(folder) ?? folder.resolvingSymlinksInPath().path
            parents[folder.path] = key
            return key
        }
        func entryKey(_ url: URL) -> String {
            parentKey(url.deletingLastPathComponent()) + "/" + url.lastPathComponent
        }
        let requested = folders.map { Set($0.map(parentKey)) }
        var mapped = [String: Record]()
        for record in saved.values {
            if let requested, !requested.contains(parentKey(record.destination.deletingLastPathComponent())) { continue }
            let key = entryKey(record.destination)
            if let existing = mapped[key] {
                if existing.date > record.date { obsolete.append(record); continue }
                obsolete.append(existing)
            }
            mapped[key] = record
        }
        func inspect(_ url: URL, knownOnly: Bool) {
            let key = entryKey(url)
            guard !seen.contains(key) else { return }
            let record = mapped[key]
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                if errno == ENOENT {
                    // Keep the original location when a removable drive is
                    // offline. A missing item in a mounted Trash is stale.
                    if let record, Self.directoryID(url.deletingLastPathComponent()) != nil {
                        obsolete.append(record)
                    }
                } else { inventory.limited = true }
                return
            }
            seen.insert(key)
            let identity = Self.stamp(info)
            let verified = record?.identity == identity ? record : nil
            if verified == nil, let record { obsolete.append(record) }
            guard verified != nil || !knownOnly else { return }
            guard verified != nil || ![".DS_Store", ".localized"].contains(url.lastPathComponent) else { return }
            inventory.items.append(TrashItem(url: verified?.destination ?? url, original: verified?.source, deleted: verified?.date,
                size: info.st_mode & S_IFMT == S_IFREG ? info.st_size : nil,
                folder: info.st_mode & S_IFMT == S_IFDIR, identity: identity, parentIdentity: verified?.parentIdentity))
        }
        for folder in folders ?? Self.trashFolders() {
            var info = stat()
            guard lstat(folder.path, &info) == 0 else {
                if errno != ENOENT { inventory.limited = true }
                continue
            }
            guard info.st_mode & S_IFMT == S_IFDIR else { inventory.limited = true; continue }
            do {
                for url in try list(folder) {
                    inspect(url, knownOnly: false)
                }
            } catch { inventory.limited = true }
        }
        // macOS may deny directory enumeration but still allow access to
        // individual files this app itself moved to Trash.
        for record in mapped.values { inspect(record.destination, knownOnly: true) }
        if !obsolete.isEmpty {
            queue.sync {
                for record in obsolete where records[record.destination.path] == record {
                    records.removeValue(forKey: record.destination.path)
                }
                scheduleSave()
            }
        }
        inventory.items.sort {
            let lhs = $0.deleted ?? .distantPast, rhs = $1.deleted ?? .distantPast
            return lhs == rhs ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : lhs > rhs
        }
        return inventory
    }

    func restore(_ item: TrashItem, to alternate: URL? = nil) throws -> URL {
        let folder: URL
        if let alternate { folder = alternate }
        else {
            guard let original = item.original, let parent = item.parentIdentity else {
                throw TrashProblem("The original folder is unknown. Choose Restore To… instead.")
            }
            folder = original.deletingLastPathComponent()
            guard Self.directoryID(folder) == parent else {
                throw TrashProblem("The original folder is missing or changed. Choose Restore To… instead.")
            }
        }
        try Files.validateFolder(folder)
        try Files.validate(item.name)
        let trash = item.url.deletingLastPathComponent()
        let root = trash.resolvingSymlinksInPath().path
        let path = folder.resolvingSymlinksInPath().path
        guard path != root, !path.hasPrefix(root + "/"), (try? Files.sameItem(trash, folder)) != true else {
            throw TrashProblem("Choose a destination outside the Trash.")
        }
        if item.folder { try Files.checkDestination(folder, outside: item.url) }
        let output = folder.appendingPathComponent(item.name, isDirectory: item.folder)
        var info = stat()
        guard lstat(item.url.path, &info) == 0, Self.stamp(info) == item.identity else {
            throw TrashProblem("This item moved or changed. Refresh the Trash and try again.")
        }
        do { try Files.moveExclusive(item.url, to: output) }
        catch CocoaError.fileWriteFileExists {
            throw TrashProblem("An item with that name already exists in \(folder.path). Choose another folder with Restore To…")
        }
        queue.sync {
            if records[item.url.path]?.identity == item.identity {
                records.removeValue(forKey: item.url.path)
                scheduleSave()
            }
        }
        return output
    }
}
