import AppKit
import XCTest
@testable import Explorer

final class InteractionTests: XCTestCase {
    private func file(_ name: String, kind: String = "Text", folder: Bool = false) -> FileItem {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: folder)
        return FileItem(url: url, name: name, isFolder: folder, isHidden: false,
                        size: 20, modified: nil, kind: kind, isLink: false)
    }

    @MainActor
    private func withBrowser(_ run: (FileBrowser, NSTableView) throws -> Void) throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 873, height: 510)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let browser = FileBrowser(frame: frame)
        window.contentView?.addSubview(browser)
        let table = try XCTUnwrap(browser.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first)
        let suite = "InteractionTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        browser.viewStore = FolderViewStore(defaults: defaults)
        let tab = ExplorerTab(FileManager.default.temporaryDirectory)
        browser.configure(for: tab.current, tab: tab)
        try withExtendedLifetime(tab) { try run(browser, table) }
    }

    func testOnlyDisplayNamesChangeWhenExtensionsAreHidden() {
        let note = file("Report.2026.txt")
        XCTAssertEqual(note.label(showExtensions: false), "Report.2026")
        XCTAssertEqual(note.label(showExtensions: true), note.name)
        XCTAssertEqual(note.url.lastPathComponent, "Report.2026.txt")
        XCTAssertEqual(file(".gitignore").label(showExtensions: false), ".gitignore")
        XCTAssertEqual(file("june.2026", folder: true).label(showExtensions: false), "june.2026")
    }

    func testUnresponsiveExternalDropProbeCannotReplaceANewerResult() {
        let resume = DispatchSemaphore(value: 0)
        let remote = DropProbe(external: true) {
            _ = resume.wait(timeout: .now() + 2)
            return .move
        }
        XCTAssertTrue(remote.result(wait: 5).isEmpty)
        let local = DropProbe(external: false) { .copy }
        XCTAssertEqual(local.result(), .copy)
        resume.signal()
        XCTAssertEqual(remote.result(wait: 1000), .move)
        XCTAssertEqual(local.result(), .copy)
    }

    @MainActor
    func testCheckBoxesFollowSelectionAndKeepFullRenameTargetsAcrossViews() throws {
        try withBrowser { browser, table in
            let files = [file("First.txt"), file("Second.txt"), file("Third.txt")]
            browser.display(files, search: false, selecting: [files[2].url])
            let menu = NSMenu(browser.viewOptions())
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Item check boxes"))
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "File name extensions"))
            XCTAssertTrue(browser.checkboxes)
            XCTAssertFalse(browser.showExtensions)
            for mode in FileViewMode.allCases {
                browser.viewMode = mode
                browser.layoutSubtreeIfNeeded()
                @MainActor func entry(_ i: Int) throws -> NSView {
                    if mode == .details {
                        return try XCTUnwrap(table.view(atColumn: 0, row: i, makeIfNecessary: true))
                    }
                    return try XCTUnwrap(browser.tiles.item(at: IndexPath(item: i, section: 0))?.view)
                }
                @MainActor func box(_ i: Int) throws -> SelectionCheck {
                    try XCTUnwrap(try entry(i).subviews.compactMap { $0 as? SelectionCheck }.first)
                }
                XCTAssertEqual(try entry(0).subviews.compactMap { $0 as? NSTextField }.first?.stringValue, "First")
                XCTAssertEqual(try box(2).state, .on, mode.rawValue)
                XCTAssertEqual(try box(0).state, .off, mode.rawValue)
                try box(0).performClick(nil)
                XCTAssertEqual(browser.selected, [files[0], files[2]], mode.rawValue)
                XCTAssertEqual(try box(0).state, .on)
                XCTAssertEqual(try box(2).state, .on)
                let anchor = try XCTUnwrap(browser.renameAnchor())
                let check = try box(0)
                XCTAssertFalse(anchor.intersects(check.convert(check.bounds, to: browser)), mode.rawValue)
                check.superview?.layoutSubtreeIfNeeded()
                let centre = check.convert(NSPoint(x: check.bounds.midX, y: check.bounds.midY), to: browser.superview)
                XCTAssertTrue(browser.hitTest(centre) === check, "\(mode) \(String(describing: browser.hitTest(centre)))")
                browser.select([2])
                XCTAssertEqual(try box(0).state, .off)
                XCTAssertEqual(try box(2).state, .on)
                XCTAssertEqual(browser.selected.first?.name, "Third.txt")
            }
        }
    }

    @MainActor
    func testCollapseFiltersSelectionAndKeepsAllHeadersReachable() throws {
        try withBrowser { browser, table in
            let files = [file("a", kind: "A"), file("b", kind: "B"), file("c", kind: "B")]
            browser.display(files, search: false, selecting: [])
            browser.group(by: .kind)
            for mode in FileViewMode.allCases {
                browser.viewMode = mode
                browser.selectAllFiles()
                browser.toggleGroup("A")
                browser.layoutSubtreeIfNeeded()
                XCTAssertEqual(browser.selected, [files[1], files[2]], mode.rawValue)
                XCTAssertEqual(browser.sections.rowCount, 4)
                XCTAssertEqual(browser.sections.item(atRow: 2), 1)
                XCTAssertNil(browser.sections.item(at: IndexPath(item: 0, section: 0)))
                XCTAssertNotNil(browser.renameAnchor())
                browser.toggleGroup("B")
                browser.selectAllFiles()
                browser.layoutSubtreeIfNeeded()
                XCTAssertTrue(browser.selected.isEmpty)
                XCTAssertEqual(browser.items.count, 3)
                let headers: [FileGroupHeader]
                if mode == .details {
                    headers = (0..<table.numberOfRows).compactMap { row in
                        table.rowView(atRow: row, makeIfNecessary: true)?.subviews.compactMap { $0 as? FileGroupHeader }.first
                    }
                } else {
                    headers = browser.tiles.visibleSupplementaryViews(ofKind: NSCollectionView.elementKindSectionHeader)
                        .compactMap { $0 as? FileGroupHeader }
                }
                XCTAssertEqual(headers.count, 2, mode.rawValue)
                headers.forEach { $0.layoutSubtreeIfNeeded() }
                let buttons = headers.flatMap { $0.subviews.compactMap { $0 as? NSButton } }
                XCTAssertEqual(buttons.count, 2)
                XCTAssertTrue(buttons.allSatisfy { $0.frame.width > 20 }, "\(mode) \(headers.map(\.frame)) \(buttons.map(\.frame))")
                for button in buttons {
                    let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: browser.superview)
                    XCTAssertTrue(browser.hitTest(point) === button, "\(mode) \(String(describing: browser.hitTest(point)))")
                }
                buttons.first?.performClick(nil)
                XCTAssertEqual(browser.sections.groups.filter(\.collapsed).count, 1)
                browser.setCollapsed([])
                browser.selectAllFiles()
                XCTAssertEqual(browser.selected, files)
            }
        }
    }

    @MainActor
    func testCtrlClicksToggleSingleItemsWithoutChangingRightClicks() throws {
        try withBrowser { browser, table in
            let files = [file("a"), file("b")]
            browser.display(files, search: false, selecting: [files[1].url])
            for mode in [FileViewMode.details, .icons] {
                browser.viewMode = mode
                browser.layoutSubtreeIfNeeded()
                let point: NSPoint
                if mode == .details {
                    let row = table.rect(ofRow: 0)
                    point = table.convert(NSPoint(x: 60, y: row.midY), to: nil)
                } else {
                    let tile = try XCTUnwrap(browser.tiles.item(at: IndexPath(item: 0, section: 0)))
                    point = tile.view.convert(NSPoint(x: 30, y: 20), to: nil)
                }
                func click(_ type: NSEvent.EventType) throws -> NSEvent {
                    try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: .control,
                        timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
                }
                XCTAssertFalse(browser.controlClick(try click(.rightMouseDown)))
                XCTAssertTrue(browser.controlClick(try click(.leftMouseDown)))
                XCTAssertEqual(browser.selected, files)
                XCTAssertTrue(browser.controlClick(try click(.leftMouseDown)))
                XCTAssertEqual(browser.selected, [files[1]])
                BrowserOption.windowsMouse.toggle(in: browser.viewStore.defaults)
                XCTAssertFalse(browser.controlClick(try click(.leftMouseDown)))
                BrowserOption.windowsMouse.toggle(in: browser.viewStore.defaults)
            }
        }
    }

    @MainActor
    func testZoomAcrossAllLayoutsRemembersIconPresetAndSelection() throws {
        try withBrowser { browser, _ in
            let files = [file("alpha"), file("beta")]
            browser.display(files, search: false, selecting: [files[1].url])
            browser.viewMode = .content
            for expected in [FileViewMode.tiles, .details, .list, .icons, .icons, .icons, .icons] {
                browser.zoom(larger: true)
                XCTAssertEqual(browser.viewMode, expected)
                XCTAssertEqual(browser.selected, [files[1]])
            }
            XCTAssertEqual(browser.iconSize, 128)
            let key = FolderViewSettings.key(for: Visit(folder: FileManager.default.temporaryDirectory))
            XCTAssertEqual(browser.viewStore.load(key)?.iconSize, 128)
            for _ in 0..<9 { browser.zoom(larger: false) }
            XCTAssertEqual(browser.viewMode, .content)
            XCTAssertEqual(browser.selected, [files[1]])
        }
    }

    @MainActor
    func testDragModifiersNeverEscalateTheSourcesAllowedActions() {
        XCTAssertEqual(DropPolicy.Intent(flags: .option, windows: false), .copy)
        XCTAssertEqual(DropPolicy.Intent(flags: .control, windows: true), .copy)
        XCTAssertEqual(DropPolicy.Intent(flags: .shift, windows: true), .move)
        XCTAssertEqual(DropPolicy.Intent(flags: [.option, .shift], windows: true), .copy)
        XCTAssertEqual(DropPolicy.Intent(flags: .shift, windows: false), .automatic)
        XCTAssertEqual(DropPolicy.preferredOperation(sameVolume: false, allowed: [.copy, .move], copy: false, move: true), .move)
        XCTAssertEqual(DropPolicy.preferredOperation(sameVolume: false, allowed: .copy, copy: false, move: true), [])
    }

    @MainActor
    func testSpringOpenOnlyFiresOnceForCurrentFolderWhileDragging() {
        let spring = DragSpring(delay: 0.01)
        let first = file("A", folder: true).url, second = file("B", folder: true).url
        var activations: [String] = []
        spring.update(sequence: 1, to: first) { activations.append("first") }
        spring.update(sequence: 1, to: second) { activations.append("second") }
        spring.update(sequence: 1, to: second) { activations.append("duplicate") }
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        spring.update(sequence: 1, to: second) { activations.append("repeat") }
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        spring.update(sequence: 2, to: second) { activations.append("cancelled") }
        spring.cancel()
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        XCTAssertEqual(activations, ["second"])
    }
}
