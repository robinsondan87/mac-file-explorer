import AppKit
import XCTest
@testable import Explorer

final class OperationsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testBatchDoesNotSeparateChildrenFromSelectedParents() throws {
        let parent = try Files.createFolder(in: root, name: "Selected")
        let child = try Files.createFolder(in: parent, name: "Child")
        let grandchild = try Files.createFile(in: child, name: "Selected file")
        let other = try Files.createFile(in: root, name: "Selected file")
        XCTAssertEqual(Files.topLevel([grandchild, parent, child, other, parent]), [parent, other])
        XCTAssertEqual(Files.topLevel([grandchild, other]), [grandchild, other])
    }

    func testUndoNeverOverwritesAnOccupiedPathOrMovesAReplacement() throws {
        let file = try Files.createFile(in: root, name: "First")
        let moved = try Files.rename(file, to: "Second")
        let restore = try XCTUnwrap(RestorePoint(file, moved))
        let blocker = try Files.createFile(in: root, name: "First")
        XCTAssertThrowsError(try restore.restore())
        _ = try Files.rename(blocker, to: "Third")
        XCTAssertEqual(try restore.restore(), file)
        _ = try Files.createFile(in: root, name: "Second")
        _ = try Files.rename(file, to: "Fourth")
        XCTAssertThrowsError(try restore.restore())
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
    }

    @MainActor func testClipboardMovesAcrossTabsPreservesSourceOnCopyAndSupportsUndo() async throws {
        _ = NSApplication.shared
        let isolated = NSPasteboard.withUniqueName()
        let original = FileClipboard.pasteboard
        FileClipboard.pasteboard = isolated
        let folder = try Files.createFolder(in: root, name: "Destination")
        let file = try Files.createFile(in: root, name: "Note.txt")
        try Data("Hello".utf8).write(to: file)
        let window = ExplorerController(folder: root)
        window.resolveTransferConflict = { conflict in
            XCTAssertEqual(conflict.kind, .files)
            return TransferDecision(choice: .keepBoth)
        }
        defer {
            window.window?.close()
            FileClipboard.pasteboard = original
            isolated.releaseGlobally()
        }
        try await waitUntil { window.browser.items.count == 2 }
        window.browser.select([1])
        XCTAssertEqual(window.selected.first?.url.path, file.path)
        window.editCommand("x")
        XCTAssertEqual(FileClipboard.cutURLs.map(\.path), [file.path])
        window.newTab(folder)
        window.editCommand("v")
        let destination = folder.appendingPathComponent("Note.txt")
        try await waitUntil { !window.busy && window.selected.first?.url.path == destination.path }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try String(contentsOf: destination), "Hello")
        XCTAssertTrue(FileClipboard.cutURLs.isEmpty)
        window.editCommand("z")
        try await waitUntil { !window.busy && window.browser.items.isEmpty }
        XCTAssertEqual(try String(contentsOf: file), "Hello")
        window.chooseTab(0)
        try await waitUntil { window.selected.first?.url.path == file.path }
        window.editCommand("c")
        window.chooseTab(1)
        window.editCommand("v")
        try await waitUntil { !window.busy && window.browser.items.count == 1 }
        window.editCommand("v")
        try await waitUntil { !window.busy && window.browser.items.count == 2 }
        XCTAssertEqual(try String(contentsOf: file), "Hello")
        XCTAssertEqual(try String(contentsOf: destination), "Hello")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("Note (2).txt")), "Hello")
        window.closeTab(1)
        XCTAssertEqual(window.tabs.count, 1)
        XCTAssertEqual(window.visit.folder, root)
    }

    @MainActor private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        throw OperationTimedOut()
    }

    private struct OperationTimedOut: Error {}
}
