import AppKit
import XCTest
@testable import Explorer

final class WorkspaceTests: XCTestCase {
    private var root: URL!
    private var recent: Any?

    override func setUpWithError() throws {
        recent = UserDefaults.standard.object(forKey: "recentItems")
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".noindex", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        UserDefaults.standard.set(recent, forKey: "recentItems")
        try FileManager.default.removeItem(at: root)
    }

    private func sample() throws -> URL {
        let folder = try Files.createFolder(in: root, name: "Reports")
        let note = try Files.createFile(in: folder, name: "Plan 2.txt")
        try Data("Test document".utf8).write(to: note)
        return try Files.rename(Files.compress([folder]), to: "Café #1 & 2.zip")
    }

    func testArchiveAddressSearchAndTemporaryPreview() throws {
        let zip = try sample()
        let archive = ArchiveLocation(source: zip)
        let folder = ArchiveLocation(source: zip, path: "Reports")
        XCTAssertEqual(folder.url.archive, folder)
        XCTAssertFalse(folder.url.isFileURL)
        XCTAssertEqual(Locations.parent(archive.url)?.path, root.path)
        XCTAssertEqual(Locations.parent(folder.url), archive.url)
        XCTAssertEqual(Locations.resolve(folder.url.path, relativeTo: Locations.home), folder.url)
        XCTAssertEqual(Locations.resolve("Reports", relativeTo: archive.url), folder.url)
        XCTAssertEqual(Locations.ancestors(of: folder.url).suffix(2), [archive.url, folder.url])
        let items = try archive.items(hidden: false, query: "name:\"Plan ?.txt\"")
        XCTAssertEqual(items.map(\.name), ["Plan 2.txt"])
        XCTAssertEqual(try archive.items(hidden: false, query: "ext:txt"), items)
        let file = try XCTUnwrap(items.first?.url.archive)
        XCTAssertFalse(file.folder)
        XCTAssertEqual(file.parent, folder.url)
        var preview: ArchivePreview? = try ArchivePreview(file)
        let path = try XCTUnwrap(preview?.file)
        XCTAssertEqual(try String(contentsOf: path), "Test document")
        preview = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
    }

    @MainActor func testTypingArchiveFilePathOpensItsContainingFolderAndPreview() async throws {
        _ = NSApplication.shared
        let zip = try sample()
        let controller = ExplorerController(folder: root)
        defer { controller.window?.close() }
        let url = try XCTUnwrap(Locations.resolve(zip.path + "/Reports/Plan 2.txt", relativeTo: root))
        controller.openURL(url)
        try await ready(controller)
        XCTAssertEqual(controller.visit.folder.archive?.path, "Reports")
        XCTAssertEqual(controller.selected.first?.name, "Plan 2.txt")
        XCTAssertTrue(controller.ui.inspecting)
        XCTAssertFalse(controller.writableLocation)
        controller.up()
        try await ready(controller)
        XCTAssertEqual(controller.selected.first?.name, "Reports")
        controller.up()
        try await ready(controller)
        XCTAssertEqual(controller.selected.first?.url.path, zip.path)
    }

    @MainActor func testSearchAndTabsStayWithTheirPane() async throws {
        _ = NSApplication.shared
        let subfolder = try Files.createFolder(in: root, name: "Source")
        let note = try Files.createFile(in: subfolder, name: "Find me.txt")
        let controller = ExplorerController(folder: root)
        defer { controller.window?.close() }
        try await ready(controller)
        controller.toggleSplit()
        let left = controller.pane, right = controller.ui.other
        controller.nav.search.stringValue = "ext:txt"
        controller.runSearch()
        controller.activate(right)
        controller.newTab(subfolder)
        try await ready(controller)
        XCTAssertEqual(left.browser.items.map(\.url), [note])
        XCTAssertTrue(left.visit.searching)
        XCTAssertTrue(controller.nav.search.stringValue.isEmpty)
        XCTAssertEqual(right.tabs.count, 2)
        XCTAssertEqual(left.tabs.count, 1)
        controller.chooseTab(0)
        try await ready(controller)
        controller.activate(left)
        XCTAssertEqual(controller.nav.search.stringValue, "ext:txt")
        controller.browser.select([0])
        XCTAssertTrue(left.header.moveAcross.isEnabled)
        let generation = right.generation
        controller.refresh()
        try await ready(controller)
        XCTAssertEqual(generation, right.generation)
        controller.activate(right)
        controller.toggleSplit()
        XCTAssertTrue(controller.pane === right)
        controller.toggleSplit()
        try await ready(controller)
        XCTAssertEqual(left.browser.selected.first?.url, note)
        controller.activate(left)
        controller.back()
        try await ready(controller)
        XCTAssertFalse(controller.visit.searching)
        XCTAssertEqual(right.tabs.count, 2)
    }

    @MainActor func testExtractAndCopyToOtherPaneUndoAndRedoAsSeparateSteps() async throws {
        _ = NSApplication.shared
        let zip = try sample()
        let target = try Files.createFolder(in: root, name: "Destination")
        let controller = ExplorerController(folder: target)
        defer { controller.window?.close() }
        let receiving = controller.pane
        controller.openOpposite(ArchiveLocation(source: zip).url)
        controller.nav.search.stringValue = "*.txt"
        controller.runSearch()
        try await ready(controller)
        controller.browser.select([0])
        XCTAssertTrue(controller.pane.header.copyAcross.isEnabled)
        XCTAssertFalse(controller.pane.header.moveAcross.isEnabled)
        controller.sendAcross(move: false)
        try await ready(controller)
        let extracted = target.appendingPathComponent("Plan 2.txt")
        XCTAssertEqual(receiving.browser.selected.first?.url.path, extracted.path)
        controller.openURL(root)
        try await ready(controller)
        let index = try XCTUnwrap(controller.browser.items.firstIndex { $0.url.path == zip.path })
        controller.browser.select([index])
        controller.sendAcross(move: false)
        try await ready(controller)
        XCTAssertEqual(receiving.browser.items.count, 2)
        controller.activate(receiving)
        controller.undo()
        try await ready(controller)
        XCTAssertEqual(controller.browser.items.map(\.name), ["Plan 2.txt"])
        controller.undo()
        try await ready(controller)
        XCTAssertTrue(controller.browser.items.isEmpty)
        controller.redo()
        try await ready(controller)
        controller.redo()
        try await ready(controller)
        XCTAssertEqual(try String(contentsOf: extracted), "Test document")
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent(zip.lastPathComponent)), try Data(contentsOf: zip))
    }

    @MainActor private func ready(_ controller: ExplorerController) async throws {
        for _ in 0..<500 {
            if !controller.busy && controller.visiblePanes.allSatisfy({ !$0.loading }) {
                for pane in controller.visiblePanes { XCTAssertNil(pane.loadError) }
                return
            }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        throw OperationTimedOut()
    }
    private struct OperationTimedOut: Error {}
}
