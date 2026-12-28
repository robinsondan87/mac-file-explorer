import AppKit
import XCTest
@testable import Explorer

final class WorkspaceShelfTests: XCTestCase {
    private var root: URL!
    private var suite: String!
    private var store: UserDefaults!
    override func setUpWithError() throws {
        suite = UUID().uuidString
        store = try XCTUnwrap(UserDefaults(suiteName: suite))
        root = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws {
        store.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: root)
    }

    @MainActor func testNamedWorkspaceRestoresWindowsAndDetailsIndependentlyOfAutomaticSession() async throws {
        _ = NSApplication.shared
        let first = ExplorerController(folder: root)
        let second = ExplorerController(folder: Locations.computer)
        let opened = ExplorerController()
        defer { for controller in [first, second, opened] { controller.window?.close() } }
        first.newTab(root)
        first.toggleSplit()
        first.toggleDetails()
        try NamedWorkspace.write("  Photos  ", windows: [SavedWindow(first), SavedWindow(second)], in: store)
        SessionStore.enable(false, defaults: store)
        let workspace = try XCTUnwrap(NamedWorkspace.find("PHOTOS", in: store))
        XCTAssertEqual(workspace.name, "Photos")
        XCTAssertEqual(workspace.windows.count, 2)
        workspace.windows[0].restore(opened)
        XCTAssertTrue(opened.ui.split)
        XCTAssertTrue(opened.ui.inspector.details)
        XCTAssertTrue(opened.ui.inspecting)
        XCTAssertEqual(opened.ui.leftPane.tabs.count, 2)
        XCTAssertFalse(opened.busy)
        XCTAssertFalse(opened.history.canUndo)
        try NamedWorkspace.write("photos", windows: [SavedWindow(second)], in: store)
        XCTAssertEqual(NamedWorkspace.all(in: store).count, 1)
        XCTAssertEqual(NamedWorkspace.all(in: store).first?.windows.count, 1)
        XCTAssertThrowsError(try NamedWorkspace.write("   ", windows: [SavedWindow(first)], in: store))
        XCTAssertNil(NamedWorkspace.clean("bad\nname"))
        try NamedWorkspace.write("PHOTOS", windows: [], in: store)
        XCTAssertTrue(NamedWorkspace.all(in: store).isEmpty)
    }

    @MainActor func testOldSnapshotDefaultsToPreview() async throws {
        _ = NSApplication.shared
        let controller = ExplorerController(folder: root)
        defer { controller.window?.close() }
        controller.togglePreview()
        let encoded = try JSONEncoder().encode(SavedWindow(controller))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json.removeValue(forKey: "details")
        let previous = try JSONDecoder().decode(SavedWindow.self, from: JSONSerialization.data(withJSONObject: json))
        controller.toggleDetails()
        previous.restore(controller)
        XCTAssertTrue(controller.ui.inspecting)
        XCTAssertFalse(controller.ui.inspector.details)
    }

    func testShelfDropsChildrenAndDuplicatesAndCopiesFromTwoFolders() throws {
        let left = try Files.createFolder(in: root, name: "left")
        let right = try Files.createFolder(in: root, name: "right")
        let dest = try Files.createFolder(in: root, name: "out")
        let a = try Files.createFile(in: left, name: "alpha")
        let b = try Files.createFile(in: right, name: "beta")
        try Data("A".utf8).write(to: a)
        try Data("B".utf8).write(to: b)
        let entries = ShelfEntry.combine([a,b,a,left].compactMap(ShelfEntry.init))
        XCTAssertEqual(entries.map(\.url.path), [b.path,left.path])
        let engine = TransferEngine(resolve: { _ in .init(choice: .cancel) })
        let result = engine.run(entries.map { $0.request(to: dest, move: false).guardedForQueue() })
        XCTAssertTrue(result.errors.isEmpty)
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("left/alpha")), Data("A".utf8))
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("beta")), Data("B".utf8))
        XCTAssertEqual(try Data(contentsOf: b), Data("B".utf8))
    }

    func testShelfRefusesAReplacementBeforeQueuePreparation() throws {
        let source = try Files.createFile(in: root, name: "original")
        let dest = try Files.createFolder(in: root, name: "target")
        let entry = try XCTUnwrap(ShelfEntry(source))
        try FileManager.default.moveItem(at: source, to: root.appendingPathComponent("kept"))
        try Data("replacement".utf8).write(to: source)
        let result = TransferEngine(resolve: { _ in .init(choice: .cancel) })
            .run([entry.request(to: dest, move: true).guardedForQueue()])
        XCTAssertFalse(result.errors.isEmpty)
        XCTAssertEqual(try Data(contentsOf: source), Data("replacement".utf8))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dest.path).isEmpty)
        let renewed = ShelfEntry.combine([entry, try XCTUnwrap(ShelfEntry(source))])
        XCTAssertEqual(renewed.count, 1)
        XCTAssertNotEqual(renewed.first, entry)
    }

    @MainActor func testShelfMovesThroughTransferManagerAndKeepsUndo() async throws {
        _ = NSApplication.shared
        let source = try Files.createFile(in: root, name: "staged")
        let target = try Files.createFolder(in: root, name: "destination")
        let window = ExplorerController(folder: target)
        let shelf = FileShelf.shared
        shelf.clearShelf()
        defer { shelf.clearShelf(); window.window?.close() }
        shelf.add([source, source])
        for _ in 0..<200 where shelf.entries.isEmpty || window.pane.loading { try await Task.sleep(nanoseconds: 10_000_000) }
        let entry = try XCTUnwrap(shelf.entries.first)
        window.transfer([entry.request(to: target, move: true)], title: "Move from Shelf")
        for _ in 0..<200 where window.busy { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(window.busy)
        XCTAssertTrue(shelf.entries.isEmpty)
        XCTAssertTrue(window.history.canUndo)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("staged").path))
        window.undo()
        for _ in 0..<200 where window.busy { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testRevealGroupsKeepOrderAndDistinguishDirectoryOpen() throws {
        let dir = root.appendingPathComponent("Folder.app", isDirectory: true)
        let a = root.appendingPathComponent("a.txt")
        let b = dir.appendingPathComponent("b.txt")
        let urls = [a, b, dir, a, Locations.home]
        let groups = RevealGroup.groups(for: urls, revealFolders: true)
        XCTAssertEqual(groups.map(\.folder.path), [root.path,dir.path])
        XCTAssertEqual(groups.map(\.files), [[a,dir],[b]])
        XCTAssertEqual(RevealGroup.groups(for: [dir], revealFolders: false).first?.folder.path, dir.path)
    }

    func testViewerRestoresPreviousPreferenceAndProtectsNewChoice() {
        var systemValue: String? = "com.example.Other"
        let option = ViewerPreference(identifier: "com.example.Explorer", read: { systemValue },
            write: { systemValue = $0; return true }, defaults: store)
        XCTAssertFalse(option.active)
        XCTAssertTrue(option.set(true))
        XCTAssertTrue(option.active)
        XCTAssertTrue(option.set(false))
        XCTAssertEqual(systemValue, "com.example.Other")
        systemValue = nil
        XCTAssertTrue(option.set(true))
        XCTAssertTrue(option.set(false))
        XCTAssertNil(systemValue)
        XCTAssertTrue(option.set(true))
        systemValue = "com.example.New"
        XCTAssertFalse(option.set(false))
        XCTAssertEqual(systemValue, "com.example.New")
    }

    @MainActor func testServicesWritesOnlyFileURLsFromSelection() async throws {
        _ = NSApplication.shared
        let a = try Files.createFile(in: root, name: "A file")
        let b = try Files.createFolder(in: root, name: "folder")
        let controller = ExplorerController(folder: root)
        defer { controller.window?.close() }
        let window = try XCTUnwrap(controller.window as? ExplorerWindow)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for _ in 0..<200 where controller.pane.loading { try await Task.sleep(nanoseconds: 10_000_000) }
        controller.browser.select([0,1])
        XCTAssertFalse(window.writeSelection(to: board, types: [.string]))
        XCTAssertTrue(window.writeSelection(to: board, types: [.fileURL]))
        let urls = try XCTUnwrap(board.readObjects(forClasses: [NSURL.self]) as? [URL])
        XCTAssertEqual(Set(urls.map(\.path)), Set([a.path,b.path]))
        XCTAssertEqual(controller.terminalFolder?.path, root.path)
        controller.browser.select([try XCTUnwrap(controller.browser.items.firstIndex { $0.url.path == b.path })])
        XCTAssertEqual(controller.terminalFolder?.path, b.path)
    }
}
