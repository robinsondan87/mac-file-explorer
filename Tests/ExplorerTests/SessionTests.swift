import AppKit
import XCTest
@testable import Explorer

final class SessionTests: XCTestCase {
    private var store: UserDefaults!
    private var suiteID: String!

    override func setUpWithError() throws {
        suiteID = UUID().uuidString
        store = try XCTUnwrap(UserDefaults(suiteName: suiteID))
    }
    override func tearDownWithError() throws { store.removePersistentDomain(forName: suiteID) }

    @MainActor func testRestoreWorkspaceKeepsBothTabSetsSearchAndFocus() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".noindex", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let document = try Files.createFile(in: root, name: "Entry #2.txt")
        let folder = try Files.createFolder(in: root, name: "Subfolder")
        let archive = try Files.compress([document])
        let window = ExplorerController(folder: root)
        defer { window.window?.close() }
        window.newTab(ArchiveLocation(source: archive).url)
        window.chooseTab(0)
        window.toggleSplit()
        window.activate(window.ui.other)
        window.newTab(folder)
        window.newTab(root)
        window.nav.search.stringValue = "name:Entry #2.txt"
        window.runSearch()
        try await ready(window)
        window.browser.select([0])
        window.ui.fraction = 0.38
        window.ui.showSidebar = false
        window.ui.sidebarWidth = 260
        window.history.recordCreated([document], title: "Create")
        SessionStore.save([SavedWindow(window)], defaults: store)
        let restored = ExplorerController()
        defer { restored.window?.close() }
        try XCTUnwrap(SessionStore.read(store).first).restore(restored)
        try await ready(restored)
        XCTAssertTrue(restored.ui.rightActive)
        XCTAssertTrue(restored.ui.split)
        XCTAssertEqual(restored.ui.leftPane.tabs.count, 2)
        XCTAssertEqual(restored.ui.leftPane.tabs[1].current.folder.archive?.source.path, archive.path)
        XCTAssertEqual(restored.ui.rightPane.tabs.count, 3)
        XCTAssertEqual(restored.tabs[1].current.folder, folder)
        XCTAssertEqual(restored.index, 2)
        XCTAssertEqual(restored.selected.first?.url.path, document.path)
        XCTAssertEqual(restored.visit.query, "name:Entry #2.txt")
        XCTAssertEqual(restored.ui.fraction, 0.38, accuracy: 0.001)
        XCTAssertFalse(restored.ui.showSidebar)
        XCTAssertEqual(restored.ui.sidebarWidth, 260)
        XCTAssertFalse(restored.history.canUndo)
    }

    @MainActor private func ready(_ controller: ExplorerController) async throws {
        for _ in 0..<500 {
            if controller.visiblePanes.allSatisfy({ !$0.loading }) { return }
            try await Task.sleep(nanoseconds: 12_000_000)
        }
        XCTFail("Pane never loaded")
    }

    @MainActor func testQuitWithSplitHiddenKeepsItsTabsAndRespectOptOut() throws {
        _ = NSApplication.shared
        let controller = ExplorerController(folder: Locations.computer)
        let restored = ExplorerController()
        defer { controller.window?.close(); restored.window?.close() }
        controller.newTab(Locations.home)
        controller.toggleSplit()
        controller.activate(controller.ui.other)
        controller.newTab(Locations.computer)
        controller.toggleSplit()
        SessionStore.save([SavedWindow(controller), SavedWindow(restored)], defaults: store)
        let snapshots = SessionStore.read(store)
        XCTAssertEqual(snapshots.count, 2)
        try XCTUnwrap(snapshots.first).restore(restored)
        XCTAssertFalse(restored.ui.split)
        XCTAssertTrue(restored.ui.rightActive)
        XCTAssertEqual(restored.visit.folder, Locations.computer)
        restored.toggleSplit()
        XCTAssertEqual(restored.ui.other.tabs.count, 2)
        SessionStore.enable(false, defaults: store)
        XCTAssertNil(store.data(forKey: SessionStore.dataKey))
        SessionStore.save(snapshots, defaults: store)
        XCTAssertTrue(SessionStore.read(store).isEmpty)
        SessionStore.enable(true, defaults: store)
        SessionStore.save([], defaults: store)
        XCTAssertTrue(SessionStore.read(store).isEmpty)
    }

    func testCorruptSnapshotStartsWithNoWindows() {
        store.set(Data("corrupt".utf8), forKey: SessionStore.dataKey)
        XCTAssertTrue(SessionStore.read(store).isEmpty)
    }
}
