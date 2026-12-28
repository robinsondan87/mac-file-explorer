import AppKit

enum FileViewMode: String, Codable, CaseIterable {
    case details, icons, list, tiles, content
}

struct FolderViewSettings: Codable, Equatable {
    var grid = false
    var iconSize = 74
    var compact = false
    var sortKey = "name"
    var ascending = true
    var grouping = FileGrouping.none
    var columns = ColumnPreferences()
    // Version 1.3 stored a details/icons flag only, including in saved tabs.
    var mode: FileViewMode?
    var resolvedMode: FileViewMode { mode ?? (grid ? .icons : .details) }

    static func key(for visit: Visit) -> String {
        let route = visit.folder.isFileURL ? visit.folder.standardizedFileURL.path : visit.folder.absoluteString
        return (visit.searching ? "search:" : "folder:") + route
    }
}

/// "Automatic" follows window width. An explicit choice stays visible even
/// in a narrow pane, where the user can scroll horizontally to see it.
struct ColumnPreferences: Codable, Equatable {
    var order = [String]()
    var widths = [String: CGFloat]()
    var shown = [String: Bool]()
}

enum FileGrouping: String, Codable, CaseIterable {
    case none = "None", modified = "Date modified", kind = "Type", size = "Size"
}

/// Save explicit changes only. Browsing a folder alone never adds the path to
/// preferences. Live tabs keep independent copies, even within the same pane.
struct FolderViewStore {
    private static let storageKey = "Explorer.folderViews"
    private struct Entry: Codable {
        let key: String
        let settings: FolderViewSettings
    }
    var defaults = UserDefaults.standard
    var capacity = 256

    private var entries: [Entry] {
        guard let data = defaults.data(forKey: Self.storageKey) else { return [] }
        return (try? PropertyListDecoder().decode([Entry].self, from: data)) ?? []
    }

    func load(_ key: String) -> FolderViewSettings? {
        entries.first { $0.key == key }?.settings
    }

    func save(_ settings: FolderViewSettings, for key: String) {
        var list = entries.filter { $0.key != key }
        list.insert(Entry(key: key, settings: settings), at: 0)
        if let data = try? PropertyListEncoder().encode(Array(list.prefix(capacity))) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

/// Keep all external indices relative to the flattened files. Header rows
/// belong solely to the table, while the grid uses one section per group.
struct FileSections {
    struct Group {
        let title: String
        let files: Range<Int>
        var firstRow = 0
        var collapsed = false
        var visibleCount: Int { collapsed ? 0 : files.count }
        var caption: String { "\(title) (\(files.count))" }
    }

    private struct Bucket: Hashable {
        let rank: Int
        let title: String
        init(_ rank: Int, _ title: String) { self.rank = rank; self.title = title }
    }

    private(set) var groups = [Group]()
    private var headers = [Int: Int]()
    private var rowToItem = [Int]()
    private var itemToGroup = [Int]()
    var hasHeaders: Bool { !headers.isEmpty }
    var rowCount: Int { rowToItem.count }

    init() {}

    init(_ files: inout [FileItem], by grouping: FileGrouping,
         now: Date = Date(), calendar: Calendar = .current) {
        guard grouping != .none, !files.isEmpty else {
            groups = [Group(title: "", files: files.indices)]
            rowToItem = Array(files.indices)
            return
        }
        let today = calendar.startOfDay(for: now)
        let week = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
        let lastWeek = calendar.date(byAdding: .day, value: -7, to: week) ?? week
        let month = calendar.dateInterval(of: .month, for: today)?.start ?? today
        let lastMonth = calendar.date(byAdding: .month, value: -1, to: month) ?? month

        func bucket(_ item: FileItem) -> Bucket {
            switch grouping {
            case .modified:
                guard let date = item.modified else { return Bucket(8, "Unknown date") }
                if date >= tomorrow { return Bucket(0, "Future") }
                if date >= today { return Bucket(1, "Today") }
                if date >= yesterday { return Bucket(2, "Yesterday") }
                if date >= week { return Bucket(3, "Earlier this week") }
                if date >= lastWeek { return Bucket(4, "Last week") }
                if date >= month { return Bucket(5, "Earlier this month") }
                if date >= lastMonth { return Bucket(6, "Last month") }
                return Bucket(7, "Older")
            case .size:
                if item.isFolder { return Bucket(0, "Folders") }
                guard let size = item.size else { return Bucket(8, "Unknown size") }
                switch size {
                case 0: return Bucket(1, "Empty")
                case ...16_384: return Bucket(2, "Tiny · up to 16 KB")
                case ...1_048_576: return Bucket(3, "Small · up to 1 MB")
                case ...134_217_728: return Bucket(4, "Medium · up to 128 MB")
                case ...1_073_741_824: return Bucket(5, "Large · up to 1 GB")
                case ...4_294_967_296: return Bucket(6, "Huge · up to 4 GB")
                default: return Bucket(7, "Gigantic · over 4 GB")
                }
            case .kind: return Bucket(item.isFolder ? 0 : 1, item.kind)
            case .none: return Bucket(0, "")
            }
        }

        let buckets = Dictionary(grouping: files, by: bucket)
        files.removeAll(keepingCapacity: true)
        for key in buckets.keys.sorted(by: {
            $0.rank == $1.rank ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : $0.rank < $1.rank
        }) {
            guard let values = buckets[key] else { continue }
            let range = files.count..<(files.count + values.count)
            itemToGroup.append(contentsOf: repeatElement(groups.count, count: values.count))
            groups.append(Group(title: key.title, files: range))
            files.append(contentsOf: values)
        }
        setCollapsed([])
    }

    /// Keep stable file indexes for sort, refresh and selection. A collapsed
    /// group leaves a header in both presentations, with zero selectable rows.
    mutating func setCollapsed(_ titles: Set<String>) {
        guard !itemToGroup.isEmpty else { return }
        headers.removeAll(keepingCapacity: true)
        rowToItem.removeAll(keepingCapacity: true)
        for i in groups.indices {
            headers[rowToItem.count] = i
            rowToItem.append(-1)
            groups[i].firstRow = rowToItem.count
            groups[i].collapsed = titles.contains(groups[i].title)
            if !groups[i].collapsed { rowToItem.append(contentsOf: groups[i].files) }
        }
    }

    func isVisible(_ index: Int) -> Bool {
        !hasHeaders || !groups[itemToGroup[index]].collapsed
    }

    func header(at row: Int) -> String? { headers[row].map { groups[$0].caption } }
    func group(atRow row: Int) -> Group? { headers[row].map { groups[$0] } }

    func item(atRow row: Int) -> Int? {
        guard rowToItem.indices.contains(row), rowToItem[row] >= 0 else { return nil }
        return rowToItem[row]
    }

    func row(forItem index: Int) -> Int {
        guard hasHeaders else { return index }
        let group = groups[itemToGroup[index]]
        return group.collapsed ? -1 : group.firstRow + index - group.files.lowerBound
    }

    func item(at path: IndexPath) -> Int? {
        guard path.count == 2, groups.indices.contains(path.section) else { return nil }
        let range = groups[path.section].files
        guard path.item >= 0, path.item < groups[path.section].visibleCount else { return nil }
        return range.lowerBound + path.item
    }

    func path(forItem index: Int) -> IndexPath {
        let group = hasHeaders ? itemToGroup[index] : 0
        return IndexPath(item: index - groups[group].files.lowerBound, section: group)
    }
}

final class FileGroupHeader: Panel, NSCollectionViewElement {
    static let id = NSUserInterfaceItemIdentifier("FileGroup")
    private let caption = NSButton()
    private let line = Panel(Palette.line)
    private weak var browser: FileBrowser?
    private var group = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = Palette.surface
        caption.isBordered = false
        caption.alignment = .left
        caption.imagePosition = .imageLeading
        caption.target = self
        caption.action = #selector(toggle)
        caption.font = .systemFont(ofSize: 13, weight: .semibold)
        caption.contentTintColor = Palette.accent
        caption.lineBreakMode = .byTruncatingMiddle
        addSubview(caption)
        addSubview(line)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func toggle() { browser?.toggleGroup(group) }

    func configure(_ section: FileSections.Group, browser: FileBrowser) {
        self.browser = browser
        group = section.title
        let icon = section.collapsed ? "chevron.right" : "chevron.down"
        caption.image = Icons.symbol(icon, color: Palette.accent, size: 11)
        caption.title = " " + section.caption
        let hint = (section.collapsed ? "Expand " : "Collapse ") + section.caption
        caption.toolTip = hint
        caption.setAccessibilityLabel(hint)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        // Leave room for the label's text insets so AppKit keeps the count visible.
        let width = max(0, min(bounds.width - 18, ceil(caption.intrinsicContentSize.width) + 12))
        caption.frame = NSRect(x: 10, y: floor(bounds.midY - 11), width: width, height: 22)
        let end = caption.frame.maxX + 10
        line.frame = NSRect(x: end, y: floor(bounds.midY), width: max(0, bounds.width - end - 14), height: 1)
    }
}
