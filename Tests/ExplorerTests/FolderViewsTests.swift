import AppKit
import XCTest
@testable import Explorer

final class FolderViewsTests: XCTestCase {
    private func file(_ name: String, kind: String = "Text", size: Int64? = nil, modified: Date? = nil) -> FileItem {
        let folder = kind == "File folder"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: folder)
        return FileItem(url: url, name: name, isFolder: folder, isHidden: false, size: size,
                        modified: modified, kind: kind, isLink: false)
    }

    func testGroupsUseCalendarBoundariesAndKeepTheSortWithinEachGroup() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 29, hour: 22)))
        let offsets = [-3, 0, -1, 1, -6, -7, -19, -39, -90]
        var files = offsets.map { file(String($0), modified: calendar.date(byAdding: .day, value: $0, to: now)) }
        files.append(file("unknown"))
        let sections = FileSections(&files, by: .modified, now: now, calendar: calendar)
        XCTAssertEqual(sections.groups.map(\.title), ["Future", "Today", "Yesterday", "Earlier this week",
            "Last week", "Earlier this month", "Last month", "Older", "Unknown date"])
        XCTAssertEqual(files.map(\.name), ["1", "0", "-1", "-3", "-6", "-7", "-19", "-39", "-90", "unknown"])
        XCTAssertEqual(sections.header(at: 6), "Earlier this week (2)")
        XCTAssertEqual(sections.rowCount, files.count + sections.groups.count)
        for i in files.indices {
            XCTAssertEqual(sections.item(at: sections.path(forItem: i)), i)
            XCTAssertEqual(sections.item(atRow: sections.row(forItem: i)), i)
        }
        XCTAssertNil(sections.item(atRow: 6))
        XCTAssertNil(sections.item(atRow: -1))
        XCTAssertNil(sections.item(at: IndexPath(item: 2, section: 3)))
        XCTAssertNil(sections.item(at: IndexPath(item: 0, section: 99)))
    }

    func testSizeGroupsSeparateFoldersUnknownAndEmptyFiles() {
        var files = [file("unknown"), file("small", size: 16_385), file("empty", size: 0),
                     file("tiny", size: 16_384), file("folder", kind: "File folder")]
        let sections = FileSections(&files, by: .size)
        XCTAssertEqual(files.map(\.name), ["folder", "empty", "tiny", "small", "unknown"])
        XCTAssertEqual(sections.groups.count, 5)
        XCTAssertEqual(sections.groups.last?.title, "Unknown size")
    }

    func testStoreRetainsMostRecentlyChangedFolders() throws {
        let suite = "FileExplorerTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FolderViewStore(defaults: defaults, capacity: 2)
        store.save(FolderViewSettings(), for: "first")
        store.save(FolderViewSettings(), for: "second")
        store.save(FolderViewSettings(grouping: .size), for: "first")
        store.save(FolderViewSettings(), for: "third")
        XCTAssertNil(store.load("second"))
        XCTAssertEqual(store.load("first")?.grouping, .size)
    }

    @MainActor
    private func withBrowser(_ run: (FileBrowser, NSTableView) throws -> Void) throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 900, height: 520)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let browser = FileBrowser(frame: frame)
        window.contentView?.addSubview(browser)
        let table = try XCTUnwrap(browser.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first)
        let suite = "FileExplorerTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        browser.viewStore = FolderViewStore(defaults: defaults)
        try run(browser, table)
    }

    @MainActor
    func testGroupHeadersDoNotBecomeFilesWhenSelectingDraggingOrSwitchingViews() throws {
        try withBrowser { browser, table in
            let files = [file("A.txt"), file("Z.txt"), file("Folder", kind: "File folder")]
            browser.display(files, search: false, selecting: [files[1].url])
            browser.group(by: .kind)
            browser.layoutSubtreeIfNeeded()
            XCTAssertEqual(table.numberOfRows, 5)
            let header = try XCTUnwrap(table.rowView(atRow: 0, makeIfNecessary: true))
            XCTAssertTrue(header.subviews.contains { $0 is FileGroupHeader })
            XCTAssertEqual(table.selectedRow, 4)
            XCTAssertEqual(browser.selected, [files[1]])
            XCTAssertNotNil(browser.renameAnchor())
            XCTAssertFalse(browser.tableView(table, shouldSelectRow: 2))
            XCTAssertNil(browser.tableView(table, pasteboardWriterForRow: 2))
            XCTAssertEqual(browser.tableView(table, pasteboardWriterForRow: 4) as? NSURL, files[1].url as NSURL)
            browser.grid = true
            browser.layoutSubtreeIfNeeded()
            XCTAssertEqual(browser.tiles.numberOfSections, 2)
            let path = IndexPath(item: 1, section: 1)
            XCTAssertEqual(browser.tiles.selectionIndexPaths, [path])
            XCTAssertEqual(browser.tiles.item(at: path)?.textField?.stringValue, "Z.txt")
            XCTAssertFalse(browser.tiles.visibleSupplementaryViews(ofKind: NSCollectionView.elementKindSectionHeader).isEmpty)
            XCTAssertNotNil(browser.renameAnchor())
            XCTAssertEqual(browser.collectionView(browser.tiles, pasteboardWriterForItemAt: path) as? NSURL,
                           files[1].url as NSURL)
            browser.selectAllFiles()
            browser.iconSize = 32
            browser.group(by: .modified)
            browser.grid = false
            XCTAssertEqual(Set(browser.selected), Set(files))
            XCTAssertEqual(table.selectedRowIndexes, IndexSet(1...3))
            browser.group(by: .none)
            XCTAssertEqual(table.selectedRowIndexes, IndexSet(0...2))
            browser.display([], search: false, selecting: [])
            browser.grid = true
            browser.layoutSubtreeIfNeeded()
            XCTAssertTrue(browser.selected.isEmpty)
            XCTAssertEqual(browser.tiles.numberOfItems(inSection: 0), 0)
        }
    }

    @MainActor
    func testPerFolderViewsColumnsAndSortingSurviveNewTabsAndSearch() throws {
        try withBrowser { browser, table in
            let folder = file("Folder", kind: "File folder").url
            let tab = ExplorerTab(folder)
            let visit = tab.current
            let key = FolderViewSettings.key(for: visit)
            browser.configure(for: visit, tab: tab)
            XCTAssertNil(browser.viewStore.load(key))
            browser.sort(by: "size", ascending: false)
            browser.group(by: .modified)
            browser.iconSize = 48
            browser.compact = true
            table.moveColumn(3, toColumn: 1)
            let menu = try XCTUnwrap(browser.columnsMenuItem(enabled: true).submenu)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "File extension"))
            XCTAssertFalse(table.tableColumns[5].isHidden)
            table.tableColumns[1].width = 129
            browser.grid = true
            let saved = try XCTUnwrap(browser.viewStore.load(key))
            XCTAssertEqual(saved.sortKey, "size")
            XCTAssertFalse(saved.ascending)
            XCTAssertEqual(saved.columns.order.dropFirst().first, "size")
            XCTAssertEqual(saved.columns.widths["size"], 129)
            let search = Visit(folder: folder, query: "doc")
            browser.configure(for: search, tab: tab)
            XCTAssertEqual(browser.grouping, .none)
            XCTAssertTrue(table.tableColumns[5].isHidden)
            browser.group(by: .kind)
            browser.grid = false
            let newTab = ExplorerTab(folder)
            browser.configure(for: visit, tab: newTab)
            XCTAssertEqual(browser.grouping, .modified)
            XCTAssertTrue(browser.grid)
            XCTAssertEqual(browser.iconSize, 48)
            XCTAssertTrue(browser.compact)
            XCTAssertEqual(table.tableColumns[1].width, 129)
            XCTAssertFalse(table.tableColumns[5].isHidden)
            browser.group(by: .size)
            XCTAssertEqual(newTab.folderViews[key]?.grouping, .size)
            XCTAssertEqual(browser.viewStore.load(key)?.grouping, .size)
            browser.configure(for: visit, tab: tab)
            XCTAssertEqual(browser.grouping, .modified)
            browser.grid = false
            let fit = try XCTUnwrap(browser.columnsMenuItem(enabled: true).submenu)
            fit.performActionForItem(at: fit.indexOfItem(withTitle: "Size All Columns to Fit"))
            XCTAssertLessThan(table.tableColumns[1].width, 129)
            fit.performActionForItem(at: fit.indexOfItem(withTitle: "Reset Columns"))
            XCTAssertEqual(table.tableColumns[1].identifier.rawValue, "modified")
            XCTAssertTrue(table.tableColumns[5].isHidden)
        }
    }

    @MainActor
    func testRenameScrollsToOffscreenGroups() throws {
        try withBrowser { browser, _ in
            let files = (0..<240).map { file("\($0)", kind: "Type \($0)") }
            browser.display(files, search: false, selecting: [])
            browser.group(by: .kind)
            for grid in [false, true, false, true] {
                browser.select([0])
                browser.grid = grid
                browser.layoutSubtreeIfNeeded()
                browser.select([238])
                let anchor = try XCTUnwrap(browser.renameAnchor())
                XCTAssertTrue(browser.bounds.intersects(anchor))
            }
        }
    }

    func testVersion13SettingsStillDecodeAsIconsOrDetails() throws {
        for grid in [false, true] {
            let legacy = FolderViewSettings(grid: grid, iconSize: 48, grouping: .size)
            let data = try PropertyListEncoder().encode(legacy)
            let decoded = try PropertyListDecoder().decode(FolderViewSettings.self, from: data)
            XCTAssertEqual(decoded.resolvedMode, grid ? .icons : .details)
            XCTAssertEqual(decoded.iconSize, 48)
            XCTAssertEqual(decoded.grouping, .size)
        }
    }

    @MainActor
    func testListFillsColumnsVerticallyAndScrollsToSelection() throws {
        try withBrowser { browser, _ in
            let files = (0..<170).map { file("File \($0)") }
            browser.viewMode = .list
            browser.display(files, search: false, selecting: [])
            browser.layoutSubtreeIfNeeded()
            let grid = browser.tiles
            let layout = try XCTUnwrap(grid.collectionViewLayout)
            let a = try XCTUnwrap(layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
            let b = try XCTUnwrap(layout.layoutAttributesForItem(at: IndexPath(item: 1, section: 0)))
            let offset = try XCTUnwrap(layout.layoutAttributesForItem(at: IndexPath(item: 23, section: 0)))
            XCTAssertEqual(a.frame.minX, b.frame.minX)
            XCTAssertGreaterThan(b.frame.minY, a.frame.minY)
            XCTAssertGreaterThan(offset.frame.minX, a.frame.minX)
            XCTAssertGreaterThan(grid.frame.width, browser.bounds.width)
            let point = NSPoint(x: offset.frame.midX, y: offset.frame.midY)
            XCTAssertEqual(grid.indexPathForItem(at: point), IndexPath(item: 23, section: 0))
            XCTAssertEqual(grid.item(at: IndexPath(item: 0, section: 0))?.imageView?.frame.height, 16)
            browser.select([162])
            let anchor = try XCTUnwrap(browser.renameAnchor())
            XCTAssertTrue(browser.bounds.intersects(anchor))
            XCTAssertEqual(browser.selected, [files[162]])
            browser.setFrameSize(NSSize(width: 375, height: 240))
            browser.layoutSubtreeIfNeeded()
            let moved = try XCTUnwrap(layout.layoutAttributesForItem(at: IndexPath(item: 23, section: 0)))
            XCTAssertGreaterThan(moved.frame.minX, offset.frame.minX)
            XCTAssertTrue(browser.bounds.intersects(try XCTUnwrap(browser.renameAnchor())))
        }
    }

    @MainActor
    func testLayoutsPreserveGroupedSelectionDragAndRenameTargets() throws {
        try withBrowser { browser, _ in
            let files = (0..<120).map { file("File \($0)", kind: $0 < 60 ? "Archive" : "Text", size: Int64($0)) }
            browser.display(files, search: false, selecting: [files[18].url, files[112].url])
            browser.group(by: .kind)
            for mode in [FileViewMode.content, .list, .tiles, .icons, .details, .list, .content] {
                browser.viewMode = mode
                browser.layoutSubtreeIfNeeded()
                XCTAssertEqual(browser.selected, [files[18], files[112]], mode.rawValue)
                if mode != .details {
                    XCTAssertEqual(browser.tiles.numberOfSections, 2)
                    let path = IndexPath(item: 52, section: 1)
                    XCTAssertEqual(browser.collectionView(browser.tiles, pasteboardWriterForItemAt: path) as? NSURL,
                                   files[112].url as NSURL)
                    browser.select([112])
                    let anchor = try XCTUnwrap(browser.renameAnchor(), mode.rawValue)
                    XCTAssertTrue(browser.bounds.intersects(anchor), "\(mode) \(anchor)")
                    let tile = try XCTUnwrap(browser.tiles.item(at: path))
                    XCTAssertEqual(tile.textField?.stringValue, "File 112")
                    let point = NSPoint(x: tile.view.frame.midX, y: tile.view.frame.midY)
                    XCTAssertEqual(browser.tiles.indexPathForItem(at: point), path)
                    if mode == .list {
                        let headers = browser.tiles.visibleSupplementaryViews(ofKind: NSCollectionView.elementKindSectionHeader)
                        XCTAssertFalse(headers.isEmpty)
                    }
                    browser.select([18, 112])
                }
            }
        }
    }

    @MainActor
    func testTilesAndContentReflowWithoutOverlappingText() throws {
        try withBrowser { browser, _ in
            let files = (0..<15).map { file("Report \($0)", size: 2_000, modified: Date()) }
            browser.display(files, search: false, selecting: [files[0].url])
            for mode in [FileViewMode.content, .tiles] {
                browser.viewMode = mode
                for width in [900, 380, 245, 730] {
                    browser.setFrameSize(NSSize(width: width, height: 480))
                    browser.layoutSubtreeIfNeeded()
                    let item = try XCTUnwrap(browser.tiles.item(at: IndexPath(item: 0, section: 0)))
                    let other = try XCTUnwrap(browser.tiles.item(at: IndexPath(item: 1, section: 0)))
                    let frame = item.view.frame
                    XCTAssertEqual(item.imageView?.frame.height, 48)
                    XCTAssertLessThanOrEqual(frame.maxX, browser.bounds.width)
                    if mode == .content {
                        let scroll = try XCTUnwrap(browser.tiles.enclosingScrollView)
                        XCTAssertEqual(frame.width, scroll.contentSize.width - 8, accuracy: 1)
                        XCTAssertLessThan(frame.minY, other.view.frame.minY)
                    } else if width >= 700 {
                        XCTAssertEqual(frame.minY, other.view.frame.minY)
                        XCTAssertLessThan(frame.maxX, other.view.frame.minX)
                    }
                    let fields = item.view.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
                    XCTAssertGreaterThanOrEqual(fields.count, 3)
                    XCTAssertTrue(fields.contains { $0.stringValue == "Text" })
                    for field in fields {
                        XCTAssertTrue(item.view.bounds.contains(field.frame))
                        XCTAssertFalse(fields.contains { $0 !== field && field.frame.intersects($0.frame) })
                    }
                }
            }
        }
    }

    @MainActor
    func testNewModesPersistPerFolderAndPropagateToUncustomizedFolders() throws {
        try withBrowser { browser, _ in
            let first = file("First", kind: "File folder").url
            let second = file("Second", kind: "File folder").url
            let tab = ExplorerTab(first)
            browser.configure(for: tab.current, tab: tab)
            browser.viewMode = .tiles
            tab.go(Visit(folder: second))
            browser.configure(for: tab.current, tab: tab)
            XCTAssertEqual(browser.viewMode, .tiles)
            browser.viewMode = .content
            tab.previous()
            browser.configure(for: tab.current, tab: tab)
            XCTAssertEqual(browser.viewMode, .tiles)
            let other = ExplorerTab(second)
            browser.configure(for: other.current, tab: other)
            XCTAssertEqual(browser.viewMode, .content)
        }
    }

    @MainActor
    func testListArrowsMoveBetweenRowsAndColumns() throws {
        try withBrowser { browser, _ in
            let files = (0..<150).map { file("Item " + String($0)) }
            browser.viewMode = .list
            browser.display(files, search: false, selecting: [files[0].url])
            browser.layoutSubtreeIfNeeded()
            let grid = browser.tiles
            grid.moveDown(nil)
            XCTAssertEqual(browser.selected, [files[1]])
            grid.moveRight(nil)
            XCTAssertNotEqual(browser.selected, [files[1]])
            grid.moveLeft(nil)
            XCTAssertEqual(browser.selected, [files[1]])
        }
    }

    @MainActor
    func testRapidModeChangesWithEmptyFoldersAndNarrowPanes() throws {
        try withBrowser { browser, _ in
            let files = (0..<100).map { file("Test " + String($0), kind: "Type " + String($0 % 7)) }
            browser.group(by: .kind)
            browser.iconSize = 128
            for width in [560, 183, 330] {
                browser.setFrameSize(NSSize(width: width, height: 290))
                for mode in FileViewMode.allCases {
                    browser.display(files, search: false, selecting: [files[71].url])
                    browser.viewMode = mode
                    browser.applyTheme()
                    browser.layoutSubtreeIfNeeded()
                    XCTAssertEqual(browser.selected, [files[71]])
                    let frame = try XCTUnwrap(browser.renameAnchor(), mode.rawValue)
                    XCTAssertTrue(browser.bounds.intersects(frame), "\(mode), \(frame)")
                    browser.display([], search: true, selecting: [])
                    browser.layoutSubtreeIfNeeded()
                    XCTAssertNil(browser.renameAnchor())
                }
            }
        }
    }
}
