import AppKit
import XCTest
@testable import Explorer

final class ThemeTests: XCTestCase {
    private var root: URL!
    private var savedPreferences: [String: Any?] = [:]
    private var savedTheme: ExplorerTheme!

    @MainActor override func setUp() async throws {
        _ = NSApplication.shared
        savedTheme = ExplorerTheme.current
        let defaults = UserDefaults.standard
        for key in [ExplorerTheme.preferenceKey, "NSWindow Frame ExplorerWindow", "grid", "hideSidebar"] {
            savedPreferences.updateValue(defaults.object(forKey: key), forKey: key)
            defaults.removeObject(forKey: key)
        }
        ExplorerTheme.select(.windows)
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".noindex", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    @MainActor override func tearDown() async throws {
        ExplorerTheme.select(savedTheme)
        for (key, value) in savedPreferences { UserDefaults.standard.set(value, forKey: key) }
        try FileManager.default.removeItem(at: root)
    }

    @MainActor func testThemeMenuUpdatesOpenWindowsAndPersistsForNewOnes() throws {
        XCTAssertEqual(ExplorerTheme.current, .windows)
        let first = ExplorerController(folder: root)
        let second = ExplorerController(folder: root)
        defer { first.window?.close(); second.window?.close() }
        let menu = try XCTUnwrap(first.viewMenu().item(withTitle: "Theme")?.submenu)
        XCTAssertEqual(menu.item(withTitle: "Windows")?.state, .on)
        let glass = try XCTUnwrap(menu.item(withTitle: "Apple Liquid Glass"))
        XCTAssertEqual(glass.state, .off)
        menu.performActionForItem(at: menu.index(of: glass))

        XCTAssertEqual(ExplorerTheme.current, .liquidGlass)
        XCTAssertEqual(glass.state, .on)
        XCTAssertEqual(menu.item(withTitle: "Windows")?.state, .off)
        XCTAssertEqual(UserDefaults.standard.string(forKey: ExplorerTheme.preferenceKey), "liquidGlass")
        XCTAssertEqual(first.ui.theme, .liquidGlass)
        XCTAssertEqual(second.ui.theme, .liquidGlass)
        let third = ExplorerController(folder: root)
        defer { third.window?.close() }
        XCTAssertEqual(third.ui.theme, .liquidGlass)
        let updated = ExplorerTheme.menu()
        XCTAssertEqual(updated.item(withTitle: "Apple Liquid Glass")?.state, .on)
        let windows = try XCTUnwrap(updated.item(withTitle: "Windows"))
        XCTAssertEqual(windows.state, .off)
        updated.performActionForItem(at: updated.index(of: windows))
        XCTAssertEqual(glass.state, .off)
        XCTAssertEqual(UserDefaults.standard.string(forKey: ExplorerTheme.preferenceKey), "windows")
        for controller in [first, second, third] { XCTAssertEqual(controller.ui.theme, .windows) }
    }

    @MainActor func testGlassMaterialsFollowSystemSettingsAndLeaveWithTheTheme() throws {
        let controller = ExplorerController(folder: root)
        defer { controller.window?.close() }
        let ui = controller.ui
        ExplorerTheme.select(.liquidGlass)
        ui.layoutSubtreeIfNeeded()
        let backdrop = try XCTUnwrap(ui.nav.subviews.first { $0 is GlassBackdrop })
        XCTAssertTrue(backdrop.bounds.contains(ui.nav.address.frame))
        XCTAssertNil(backdrop.hitTest(NSPoint(x: 20, y: 20)))
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let container = backdrop.subviews.first as? NSGlassEffectContainerView
            if ExplorerTheme.usesSolidMaterials {
                XCTAssertNil(container)
            } else {
                let content = try XCTUnwrap(container?.contentView)
                let controls = content.subviews.compactMap { $0 as? NSGlassEffectView }
                XCTAssertEqual(controls.count, 3)
                XCTAssertTrue(controls.contains { $0.frame == ui.nav.address.frame })
            }
        }
        #endif
        ExplorerTheme.select(.windows)
        ui.layoutSubtreeIfNeeded()
        XCTAssertNil(backdrop.superview)
        XCTAssertNotNil(ui.nav.fill)
    }

    @MainActor func testSwitchPreservesBothPanesSearchSortSelectionAndUndo() async throws {
        let first = try Files.createFile(in: root, name: "First.txt")
        let second = try Files.createFile(in: root, name: "Second.txt")
        try Data("Longer".utf8).write(to: second)
        let controller = ExplorerController(folder: root)
        defer { controller.window?.close() }
        controller.toggleSplit()
        let left = controller.pane, right = controller.ui.other
        controller.activate(right)
        controller.newTab(root)
        controller.nav.search.stringValue = "ext:txt"
        controller.runSearch()
        for _ in 0..<500 {
            if !left.loading && !right.loading { break }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        guard left.browser.items.count == 2, right.browser.items.count == 2 else {
            return XCTFail("Expected both the folder and the search to show the two test files")
        }
        left.browser.select([0])
        right.browser.sort(by: "size", ascending: false)
        right.browser.select([0])
        let tab = controller.tab
        controller.history.recordCreated([second], title: "New Text Document")
        controller.updateUI()

        for theme in [ExplorerTheme.liquidGlass, .windows] {
            ExplorerTheme.select(theme)
            controller.ui.layoutSubtreeIfNeeded()
            XCTAssertEqual(controller.ui.theme, theme)
            XCTAssertTrue(controller.ui.split)
            XCTAssertTrue(controller.pane === right)
            XCTAssertTrue(controller.tab === tab)
            XCTAssertEqual(controller.tabs.count, 2)
            XCTAssertEqual(controller.index, 1)
            XCTAssertEqual(controller.visit.query, "ext:txt")
            XCTAssertEqual(controller.nav.search.stringValue, "ext:txt")
            XCTAssertEqual(tab.back.last?.folder, root)
            XCTAssertEqual(left.browser.selected.map(\.url), [first])
            XCTAssertEqual(right.browser.selected.map(\.url), [second])
            XCTAssertEqual(right.browser.sortKey, "size")
            XCTAssertFalse(right.browser.ascending)
            XCTAssertEqual(controller.history.undoTitle, "Undo New Text Document")
            XCTAssertTrue(controller.tools.undo.isEnabled)
        }
    }

    @MainActor func testBothThemesFitAtMinimumAndNormalWindowSizes() throws {
        let controller = ExplorerController(folder: root)
        defer { controller.window?.close() }
        let window = try XCTUnwrap(controller.window)
        let ui = controller.ui, tools = controller.tools
        controller.toggleSplit()
        controller.togglePreview()
        for theme in ExplorerTheme.allCases {
            ExplorerTheme.select(theme)
            for size in [window.minSize, NSSize(width: 1160, height: 740)] {
                window.setContentSize(size)
                for extracting in [false, true] {
                    tools.showsExtraction = extracting
                    ui.layoutSubtreeIfNeeded()
                    XCTAssertFalse(tools.view.isHidden || tools.split.isHidden || tools.preview.isHidden)
                    XCTAssertEqual(tools.extract.isHidden, !extracting)
                    checkFrames([ui.strip, ui.nav, tools, ui.sidebar, ui.leftPane, ui.rightPane,
                                 ui.inspector, ui.status], in: ui)
                    checkFrames([ui.nav.address, ui.nav.searchPanel], in: ui.nav)
                    checkFrames([tools.new, tools.cut, tools.copy, tools.paste, tools.rename, tools.share,
                                 tools.trash, tools.sort, tools.view, tools.more, tools.undo, tools.redo,
                                 tools.extract, tools.split, tools.preview].filter { !$0.isHidden }, in: tools)
                    // Decorative material must never intercept a click on a command.
                    for button in [tools.view, tools.split, tools.preview] {
                        let point = NSPoint(x: button.bounds.midX, y: button.bounds.midY)
                        XCTAssertTrue(tools.hitTest(button.convert(point, to: tools.superview)) === button)
                    }
                }
            }
        }
    }

    @MainActor func testThemeButtonRemainsReachableWhenTabsOverflow() throws {
        let controller = ExplorerController(folder: root)
        defer { controller.window?.close() }
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(window.minSize)
        for _ in 0..<8 { controller.newTab(root) }
        let strip = controller.ui.strip
        for theme in [ExplorerTheme.liquidGlass, .windows] {
            ExplorerTheme.select(theme)
            controller.ui.layoutSubtreeIfNeeded()
            let picker = try XCTUnwrap(strip.subviews.first { $0.toolTip == "Theme" })
            let overflow = try XCTUnwrap(strip.subviews.first { $0.toolTip == "All tabs" })
            checkFrames([picker, overflow], in: strip)
            let point = NSPoint(x: picker.bounds.midX, y: picker.bounds.midY)
            XCTAssertTrue(strip.hitTest(picker.convert(point, to: strip.superview)) === picker)
        }
    }

    @MainActor private func checkFrames(_ views: [NSView], in parent: NSView,
                                        file: StaticString = #filePath, line: UInt = #line) {
        var occupied: [NSRect] = []
        for view in views {
            let frame = view.convert(view.bounds, to: parent)
            let description = "\(view.toolTip ?? String(describing: type(of: view))) at \(frame) in \(parent.bounds)"
            XCTAssertFalse(frame.isEmpty, description, file: file, line: line)
            XCTAssertTrue(parent.bounds.contains(frame), description, file: file, line: line)
            XCTAssertFalse(occupied.contains { $0.intersects(frame) }, description, file: file, line: line)
            occupied.append(frame)
        }
    }
}
