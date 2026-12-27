import XCTest
import AppKit
@testable import Explorer

@MainActor final class TabDragTests: XCTestCase {
    func testMoveToOtherWindowAndReorderPreservesTabState() {
        _ = NSApplication.shared
        let a = ExplorerController(), b = ExplorerController()
        defer { a.window?.close(); b.window?.close() }
        let home = a.tab
        a.newTab(Locations.computer)
        let moving = a.tab
        moving.go(Visit(folder: Locations.home))
        let destination = b.tab
        XCTAssertTrue(b.moveTab(moving, from: a, to: b.pane, before: 0))
        XCTAssertTrue(b.tab === moving)
        XCTAssertEqual(b.tab.back.last?.folder, Locations.computer)
        XCTAssertTrue(a.tab === home)
        XCTAssertEqual(a.tabs.count, 1)
        XCTAssertTrue(b.moveTab(moving, from: b, to: b.pane, before: 2))
        XCTAssertEqual(b.index, 1)
        XCTAssertTrue(b.tabs[0] === destination)
        XCTAssertFalse(b.moveTab(moving, from: a, to: b.pane, before: 0))
        XCTAssertTrue(b.moveTab(home, from: a, to: b.pane, before: 1))
        XCTAssertEqual(a.visit.folder, Locations.home)
        XCTAssertFalse(a.tab === home)
        XCTAssertTrue(b.tab === home)
    }

    func testDropToOtherPaneWithOneTabAndBusyGuard() {
        _ = NSApplication.shared
        let a = ExplorerController(folder: Locations.computer)
        defer { a.window?.close() }
        a.toggleSplit()
        let left = a.tab, right = a.ui.other.tab
        a.busy = true
        XCTAssertFalse(a.moveTab(left, from: a, to: a.ui.other, before: 1))
        a.busy = false
        a.transferTabToOtherPane(left)
        XCTAssertTrue(a.ui.rightActive)
        XCTAssertTrue(a.tabs[0] === right)
        XCTAssertTrue(a.tab === left)
        XCTAssertEqual(a.ui.other.visit.folder, Locations.home)
        XCTAssertEqual(a.ui.other.tabs.count, 1)
        XCTAssertTrue(a.ui.strip.registeredDraggedTypes.contains(.explorerTab))
        XCTAssertTrue(a.ui.leftPane.registeredDraggedTypes.contains(.explorerTab))
    }
}
