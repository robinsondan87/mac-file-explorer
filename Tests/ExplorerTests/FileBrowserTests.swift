import AppKit
import XCTest
@testable import Explorer

final class FileBrowserTests: XCTestCase {
    @MainActor
    func testIconSizeChangesKeepSelectionAndUpdateVisibleImages() throws {
        _ = NSApplication.shared
        let bounds = NSRect(x: 0, y: 0, width: 680, height: 300)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        let browser = FileBrowser(frame: bounds)
        window.contentView?.addSubview(browser)
        let folder = try Files.item(FileManager.default.temporaryDirectory)
        browser.display([folder], search: false, selecting: [folder.url])
        XCTAssertEqual(browser.iconSize, 74)
        browser.iconSize = 32
        XCTAssertFalse(browser.grid)
        browser.grid = true
        for size in [32, 48, 74, 128, 32] {
            browser.iconSize = size
            browser.layoutSubtreeIfNeeded()
            XCTAssertEqual(browser.selected, [folder])
            let tile = try XCTUnwrap(browser.tiles.item(at: IndexPath(item: 0, section: 0)))
            XCTAssertEqual(tile.imageView?.frame.height, CGFloat(size))
        }
    }

    @MainActor
    func testResizeAfterSwitchingViewsAndOpeningAnEmptyFolder() throws {
        _ = NSApplication.shared
        let bounds = NSRect(x: 0, y: 0, width: 240, height: 180)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        let browser = FileBrowser(frame: bounds)
        window.contentView?.addSubview(browser)
        let items = (0..<100).map { number in
            let name = "Folder \(number)"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
            return FileItem(url: url, name: name, isFolder: true, isHidden: false,
                            size: nil, modified: nil, kind: "File folder", isLink: false)
        }
        browser.grid = true
        browser.display(items, search: false, selecting: [items[70].url])
        browser.layoutSubtreeIfNeeded()
        browser.grid = false
        XCTAssertEqual(browser.selected, [items[70]])
        browser.display([], search: false, selecting: [])

        // A hidden collection can request new tiles during layout after a resize.
        let documents = browser.subviews.compactMap { ($0 as? NSScrollView)?.documentView }
        let grid = try XCTUnwrap(documents.compactMap { $0 as? NSCollectionView }.first)
        guard grid.numberOfItems(inSection: 0) == 0 else {
            return XCTFail("Hidden grid retained stale rows that would crash on resize.")
        }
        browser.setFrameSize(NSSize(width: 800, height: 420))
        browser.layoutSubtreeIfNeeded()
        browser.grid = true
        XCTAssertTrue(browser.selected.isEmpty)
        XCTAssertEqual(grid.numberOfItems(inSection: 0), 0)
    }
}
