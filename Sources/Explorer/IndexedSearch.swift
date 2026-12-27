import Foundation
import UniformTypeIdentifiers

/// Run on the pane's worker queue. Publish Spotlight results before checking
/// the directory for changes, unindexed locations and hidden items.
enum IndexedSearch {
    enum Stage: String {
        case spotlight = "Searching Spotlight"
        case checking = "Checking files"
        case fallback = "Scanning files"
    }

    static func run(_ folder: URL, query: String, hidden: Bool, limit: Int,
                    status: ((Stage) -> Void)? = nil, progress: @escaping ([FileItem]) -> Void,
                    cancelled: @escaping () -> Bool) throws -> [FileItem] {
        guard let filter = SearchFilter(query), limit > 0, !cancelled() else { return [] }
        let physical = folder.resolvingSymlinksInPath()
        var scope = SearchScope(root: physical, route: folder, hidden: hidden)
        var indexed: [FileItem] = []
        var seen = Set<String>()
        var update = Date.distantPast
        status?(.spotlight)
        spotlight(in: physical, predicate: filter.predicate,
                  stop: { cancelled() || indexed.count >= limit }) { metadata in
            guard let path = metadata.value(forAttribute: NSMetadataItemPathKey) as? String,
                  !seen.contains(path), let item = scope.item(at: path),
                  filter.acceptsIndexHit(item, metadata: metadata) else { return }
            seen.insert(path)
            indexed.append(item)
            if Date().timeIntervalSince(update) > 0.3 {
                progress(indexed)
                update = Date()
            }
        }
        guard !cancelled(), indexed.count < limit else { return indexed }
        if indexed.count > 1 { progress(indexed) }
        status?(indexed.isEmpty ? .fallback : .checking)

        // Explicit content searches can check small local text files not in
        // Spotlight. A plain search never reads the contents of every file.
        let more = try Files.search(folder, hidden: hidden, limit: limit - indexed.count,
            matching: { url in
                // Most directory entries won't match. Avoid constructing a
                // full path until a name matches, and avoid reading a hit twice.
                if filter.field == .content {
                    return !seen.contains(url.path) && filter.containsText(url)
                }
                return filter.name.evaluate(with: url.lastPathComponent) && !seen.contains(url.path)
            }, accepting: filter.acceptsAttributes, progress: { progress(indexed + $0) }, cancelled: cancelled)
        return indexed + more
    }

    private static func spotlight(in folder: URL, predicate: NSPredicate,
                                  stop: () -> Bool, receive: (NSMetadataItem) -> Void) {
        let query = NSMetadataQuery()
        query.searchScopes = [folder]
        query.predicate = predicate
        // BlockOperation workers do not service a run loop. Give Spotlight a
        // separate serial queue so it can keep gathering while we read pages.
        let delivery = OperationQueue()
        delivery.maxConcurrentOperationCount = 1
        query.operationQueue = delivery
        query.notificationBatchingInterval = 0.1
        guard query.start() else { return }
        defer { query.stop() }
        let deadline = Date().addingTimeInterval(3)
        var cursor = 0
        while !stop() {
            let gathering = query.isGathering
            query.disableUpdates()
            let end = min(query.resultCount, cursor + 128)
            var batch: [NSMetadataItem] = []
            while cursor < end {
                if let item = query.result(at: cursor) as? NSMetadataItem { batch.append(item) }
                cursor += 1
            }
            let caughtUp = cursor >= query.resultCount
            query.enableUpdates()
            for item in batch {
                if stop() { return }
                receive(item)
            }
            if caughtUp {
                if !gathering || Date() >= deadline { break }
                Thread.sleep(forTimeInterval: 0.03)
            }
        }
    }
}

struct SearchFilter {
    enum Field: String { case name, content }
    private let attributes: SearchAttributes
    let field: Field?
    let term: String
    let name: NSPredicate
    let predicate: NSPredicate

    init?(_ query: String) {
        guard let attributes = SearchAttributes(query) else { return nil }
        self.attributes = attributes
        var text = attributes.text
        var key: Field?
        if let colon = text.firstIndex(of: ":"), let prefix = Field(rawValue: text[..<colon].lowercased()) {
            key = prefix
            text = text[text.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text.count >= 2 && text.hasPrefix("\"") && text.hasSuffix("\"") {
            text = String(text.dropFirst().dropLast())
        }
        guard !text.isEmpty else { return nil }
        let glob = text.contains("*") || text.contains("?")
        field = glob && key == nil ? .name : key
        term = text
        name = Files.namePredicate(text)
        let byName: NSPredicate
        if glob {
            // Spotlight doesn't treat ? as a single-character wildcard.
            // Ask for a superset and validate the exact shape with Foundation.
            let pattern = text.replacingOccurrences(of: "?", with: "*")
                .replacingOccurrences(of: "\\", with: "\\\\")
            // NSMetadataQuery optimises a lone "*" into an empty query.
            byName = NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, pattern == "*" ? "**" : pattern)
        } else {
            byName = NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, text)
        }
        let byContent = NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemTextContentKey, text)
        let match: NSPredicate
        switch field {
        case .content: match = byContent
        case .name: match = byName
        case nil: match = NSCompoundPredicate(orPredicateWithSubpredicates: [byName, byContent])
        }
        predicate = attributes.indexPredicate(matching: match, allNames: text == "*")
    }

    func acceptsAttributes(_ item: FileItem) -> Bool { attributes.matches(item) }

    func acceptsIndexHit(_ item: FileItem, metadata: NSMetadataItem) -> Bool {
        guard acceptsAttributes(item) else { return false }
        if field != .content, name.evaluate(with: item.name) { return true }
        guard field == nil || field == .content, !item.isFolder, !item.isLink else { return false }
        if let indexed = metadata.value(forAttribute: NSMetadataItemContentModificationDateKey) as? Date,
           let actual = item.modified, actual.timeIntervalSince(indexed) > 1 { return false }
        return true
    }

    func containsText(_ url: URL) -> Bool {
        // Never follow symlinks, open special files or hydrate cloud placeholders.
        guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .text) else { return false }
        var info = stat()
        let maxBytes = 1_048_576
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_flags & UInt32(SF_DATALESS) == 0, info.st_size <= maxBytes,
              let attributes = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .volumeIsLocalKey]),
              attributes.isUbiquitousItem != true, attributes.volumeIsLocal == true else { return false }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes),
              let text = String(data: data, encoding: .utf8) else { return false }
        return text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

/// Spotlight can lag removals and report descendants of packages. Validate
/// each hit, and present a symlinked search root using the path the user took.
private struct SearchScope {
    let root: URL
    let route: URL
    let hidden: Bool
    var ancestors: [String: Bool] = [:]

    mutating func item(at path: String) -> FileItem? {
        let url = URL(fileURLWithPath: path, isDirectory: false)
        let components = url.pathComponents
        let prefix = root.pathComponents
        guard components.count > prefix.count, components.starts(with: prefix) else { return nil }
        let relative = components.dropFirst(prefix.count)
        var folder = root
        for part in relative.dropLast() {
            guard part != ".", part != ".." else { return nil }
            folder.appendPathComponent(part, isDirectory: true)
            if ancestors[folder.path] == nil {
                let attrs = try? folder.resourceValues(forKeys: [.isHiddenKey, .isSymbolicLinkKey, .isPackageKey])
                ancestors[folder.path] = attrs != nil && attrs?.isPackage != true && attrs?.isSymbolicLink != true
                    && (hidden || attrs?.isHidden != true)
            }
            guard ancestors[folder.path] == true else { return nil }
        }
        let logical = route.appendingPathComponent(relative.joined(separator: "/"))
        guard let item = try? Files.item(logical), hidden || !item.isHidden else { return nil }
        return item
    }
}
