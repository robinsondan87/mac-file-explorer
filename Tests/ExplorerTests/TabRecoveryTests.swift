import AppKit
import XCTest
@testable import Explorer

@MainActor final class TabRecoveryTests: XCTestCase {
    func testDuplicateSearchAndReopenPreserveViewAndHistory() throws {
        _ = NSApplication.shared
        let owner = ExplorerController()
        defer { owner.window?.close() }
        let root = try Files.createFolder(in: FileManager.default.temporaryDirectory, name: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = owner.tab
        original.go(Visit(folder: Locations.computer))
        original.go(Visit(folder: root, query: "ext:txt"))
        original.go(Visit(folder: Locations.computer))
        original.previous()
        original.viewMode = .tiles
        original.folderViews[FolderViewSettings.key(for: original.current)] = FolderViewSettings(mode: .tiles)
        owner.duplicateTab(0)
        let duplicate = owner.tab
        XCTAssertFalse(duplicate === original)
        XCTAssertEqual(duplicate.current, original.current)
        XCTAssertEqual(duplicate.back, original.back)
        XCTAssertEqual(duplicate.forward, original.forward)
        XCTAssertEqual(duplicate.viewMode, .tiles)
        owner.closeTab(1)
        XCTAssertTrue(owner.tab === original)
        owner.reopenClosedTab()
        XCTAssertTrue(owner.tab === duplicate)
        XCTAssertTrue(owner.closedTabs.isEmpty)
        owner.back()
        XCTAssertFalse(owner.visit.searching)
        XCTAssertTrue(original.current.searching)
    }

    func testTearOffReplacesOnlyNewWindowsBlankTab() {
        _ = NSApplication.shared
        let source = ExplorerController(), target = ExplorerController()
        defer { source.window?.close(); target.window?.close() }
        source.newTab(Locations.computer)
        let moving = source.tab
        moving.go(Visit(folder: Locations.home))
        moving.previous()
        XCTAssertTrue(target.receiveDetachedTab(moving, from: source))
        XCTAssertEqual(source.tabs.count, 1)
        XCTAssertEqual(target.tabs.count, 1)
        XCTAssertTrue(target.tab === moving)
        XCTAssertEqual(target.visit.folder, Locations.computer)
        XCTAssertEqual(target.tab.forward.last?.folder, Locations.home)
        XCTAssertFalse(target.receiveDetachedTab(source.tab, from: source))
        XCTAssertTrue(target.tab === moving)
    }

    func testRecoverLastSplitTabAndLimitClosedHistory() {
        _ = NSApplication.shared
        let owner = ExplorerController()
        defer { owner.window?.close() }
        owner.toggleSplit()
        let tab = owner.tab
        owner.closeTab(0)
        XCTAssertFalse(owner.ui.split)
        owner.reopenClosedTab()
        XCTAssertTrue(owner.tab === tab)
        for _ in 0..<30 { owner.rememberClosedTab(ExplorerTab(Locations.home)) }
        XCTAssertEqual(owner.closedTabs.count, 25)
        XCTAssertTrue(owner.ui.strip.registeredDraggedTypes.contains(.fileURL))
    }
}

private final class TestFileDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingDestinationWindow: NSWindow?
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber = 1
    var draggingLocation = NSPoint.zero
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?,
                               classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                               using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

extension TabRecoveryTests {
    func testFileDropActivatesInactiveTabAndCopiesToBreadcrumb() async throws {
        _ = NSApplication.shared
        let root = try Files.createFolder(in: FileManager.default.temporaryDirectory, name: UUID().uuidString)
        let destination = try Files.createFolder(in: root, name: "Target")
        let source = try Files.createFolder(in: root, name: "Source")
        let input = try Files.createFile(in: source, name: "example.txt")
        try Data("Fixture".utf8).write(to: input)
        let owner = ExplorerController(folder: source)
        let drag = TestFileDrag()
        defer {
            drag.draggingPasteboard.releaseGlobally()
            owner.window?.close()
            try? FileManager.default.removeItem(at: root)
        }
        owner.newTab(destination)
        owner.chooseTab(0)
        owner.ui.layoutSubtreeIfNeeded()
        let strip = owner.ui.strip
        let button = try XCTUnwrap(strip.subviews.compactMap { $0 as? NSButton }.first(where: { $0.title == "Target" }))
        drag.draggingDestinationWindow = owner.window
        drag.draggingPasteboard.writeObjects([input as NSURL])
        drag.draggingLocation = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        XCTAssertEqual(strip.draggingEntered(drag), .copy)
        for _ in 0..<180 where owner.index != 1 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(owner.index, 1)
        XCTAssertTrue(strip.performDragOperation(drag))
        for _ in 0..<300 where owner.busy { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("example.txt")), "Fixture")
        let crumbs = owner.nav.address.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }
        let crumb = try XCTUnwrap(crumbs.first { $0.title == root.lastPathComponent })
        drag.draggingSequenceNumber += 1
        drag.draggingLocation = crumb.convert(NSPoint(x: crumb.bounds.midX, y: crumb.bounds.midY), to: nil)
        XCTAssertEqual(crumb.draggingEntered(drag), .copy)
        XCTAssertTrue(crumb.performDragOperation(drag))
        for _ in 0..<300 where owner.busy { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("example.txt")), "Fixture")
        XCTAssertEqual(try String(contentsOf: input), "Fixture")
    }
}
