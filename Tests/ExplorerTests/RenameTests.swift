import AppKit
import XCTest
@testable import Explorer

final class RenameTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".noindex", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func file(_ name: String) throws -> RenameSource {
        let url = try Files.createFile(in: root, name: name)
        try Data(name.utf8).write(to: url)
        return try RenameSource(Files.item(url))
    }

    func testNumberingAndLiteralChangesPreserveFileExtensionsAndDirectoryDots() throws {
        let folder = try Files.createFolder(in: root, name: "Summer.2026")
        let sources = try [file("Sun🌄.JPG"), file("Sun.day.png"), file(".profile"), RenameSource(Files.item(folder))]
        XCTAssertEqual(try RenameRule.numbered(base: "Holiday", start: 8).names(for: sources),
                       ["Holiday (8).JPG", "Holiday (9).png", "Holiday (10)", "Holiday (11)"])
        XCTAssertEqual(try RenameRule.replace(find: "Sun", with: "Moon").names(for: sources),
                       ["Moon🌄.JPG", "Moon.day.png", ".profile", "Summer.2026"])
        XCTAssertEqual(try RenameRule.prefix("Sent ").names(for: sources)[1], "Sent Sun.day.png")
        XCTAssertEqual(try RenameRule.suffix("-final").names(for: sources)[1], "Sun.day-final.png")
        XCTAssertThrowsError(try RenameRule.numbered(base: "x", start: .max).names(for: sources))
        XCTAssertTrue(sources[0].changesExtension(to: "Sun.png"))
        XCTAssertTrue(sources[0].changesExtension(to: "New"))
        XCTAssertFalse(sources[0].changesExtension(to: "Sun.jpg"))
        XCTAssertFalse(sources[3].changesExtension(to: "Winter.2027"))
    }

    func testDetectsInvalidNamesCollisionsAndDanglingLinksBeforeAnyChanges() throws {
        let sources = try [file("First.txt"), file("Second.txt")]
        let dead = root.appendingPathComponent("Taken.txt")
        try FileManager.default.createSymbolicLink(at: dead, withDestinationURL: root.appendingPathComponent("missing"))
        for bad in ["", "..", "  ", "../invalid", "../\u{301}x", "a\0b", "Taken.txt", "First.txt", "New.txt"] {
            XCTAssertThrowsError(try RenamePlan(sources: sources, names: ["New.txt", bad]))
        }
        XCTAssertThrowsError(try RenamePlan(sources: sources, names: ["First.txt", "Second.txt"]))
        XCTAssertThrowsError(try RenamePlan(sources: sources, names: ["Second.txt", "First.txt"]))
        for source in sources { XCTAssertEqual(try String(contentsOf: source.item.url), source.item.name) }
    }

    func testChangedSourceOrNewCollisionAfterPreviewRollsBackEarlierChanges() throws {
        let sources = try [file("A.txt"), file("B.txt")]
        let plan = try RenamePlan(sources: sources, names: ["First.txt", "Second.txt"])
        let blocker = try file("Second.txt")
        let conflict = plan.apply()
        XCTAssertNotNil(conflict.error)
        XCTAssertTrue(conflict.changes.isEmpty)
        XCTAssertEqual(try String(contentsOf: blocker.item.url), "Second.txt")
        try FileManager.default.removeItem(at: blocker.item.url)
        let saved = try Files.rename(sources[1].item.url, to: "Saved.txt")
        let replacement = try file("B.txt")
        try Data("New contents".utf8).write(to: replacement.item.url)
        let result = plan.apply()
        XCTAssertNotNil(result.error)
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertEqual(try String(contentsOf: sources[0].item.url), "A.txt")
        XCTAssertEqual(try String(contentsOf: sources[1].item.url), "New contents")
        XCTAssertEqual(try String(contentsOf: saved), "B.txt")
    }

    func testRejectsParentChildSelectionAndRenamesLinksWithoutMovingTargets() throws {
        let folder = try Files.createFolder(in: root, name: "Parent")
        let child = try Files.createFile(in: folder, name: "Child.txt")
        let nested = try [folder, child].map { try RenameSource(Files.item($0)) }
        XCTAssertThrowsError(try RenamePlan(sources: nested, names: ["New Folder", "New.txt"]))
        let link = root.appendingPathComponent("Shortcut")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: child)
        let source = try RenameSource(Files.item(link))
        let result = try RenamePlan(sources: [source], names: ["New Shortcut"]).apply()
        XCTAssertNil(result.error)
        let output = try XCTUnwrap(result.outputs.first)
        XCTAssertTrue(try Files.item(output).isLink)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: output.path), child.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: child.path))
    }

    @MainActor func testBatchCanBeUndoneAndRedoneAsOneChangeWithoutTouchingUnmatchedNames() throws {
        let sources = try [file("a.txt"), file("b.txt"), file("c.txt")]
        let plan = try RenamePlan(sources: sources, names: ["A.txt", "Second.txt", "c.txt"])
        let result = plan.apply()
        XCTAssertNil(result.error)
        XCTAssertEqual(result.outputs.map(\.lastPathComponent), ["A.txt", "Second.txt", "c.txt"])
        let history = FileHistory()
        history.record(result.changes, title: "Batch Rename")
        for direction in [FileHistory.Direction.undo, .redo] {
            let batch = try XCTUnwrap(history.next(direction))
            XCTAssertEqual(batch.points.count, 2)
            let inverses = try batch.points.map { point in
                let restored = try point.restore()
                return try XCTUnwrap(point.inverse(at: restored))
            }
            history.finish(direction, inverses: inverses)
            let paths = direction == .undo ? sources.map(\.item.url) : result.outputs
            XCTAssertEqual(try paths.map { try String(contentsOf: $0) }, ["a.txt", "b.txt", "c.txt"])
        }
        XCTAssertFalse(history.canRedo)
    }

    @MainActor func testInlineEditorCancelConflictRenameAndUndo() async throws {
        _ = NSApplication.shared
        let entry = try file("Apple 🍏.txt")
        let taken = try file("Other.txt")
        let controller = ExplorerController(folder: root)
        defer { controller.window?.close() }
        try await ready(controller)
        let index = try XCTUnwrap(controller.browser.items.firstIndex { $0.url.path == entry.item.url.path })
        controller.browser.select([index])
        controller.ui.layoutSubtreeIfNeeded()
        controller.startRename()
        let cancelled = try XCTUnwrap(controller.renameEditor)
        cancelled.field.stringValue = "Not saved.txt"
        cancelled.cancel()
        XCTAssertNil(controller.renameEditor)
        XCTAssertFalse(controller.history.canUndo)
        XCTAssertEqual(try String(contentsOf: entry.item.url), entry.item.name)
        controller.startRename()
        let editor = try XCTUnwrap(controller.renameEditor)
        editor.field.stringValue = taken.item.name
        editor.save()
        XCTAssertTrue(editor === controller.renameEditor)
        XCTAssertEqual(try String(contentsOf: taken.item.url), taken.item.name)
        editor.field.stringValue = "Moved.txt"
        editor.save()
        try await ready(controller)
        XCTAssertNil(controller.renameEditor)
        XCTAssertEqual(controller.selected.first?.name, "Moved.txt")
        XCTAssertEqual(controller.history.undoTitle, "Undo Rename")
        controller.undo()
        try await ready(controller)
        XCTAssertEqual(try String(contentsOf: entry.item.url), entry.item.name)
    }

    @MainActor func testGroupedGridEditorCancelsWhenTabChanges() async throws {
        _ = NSApplication.shared
        let entry = try file("Sample.txt")
        let controller = ExplorerController(folder: root)
        defer { controller.window?.close() }
        try await ready(controller)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        controller.browser.viewStore = FolderViewStore(defaults: defaults)
        controller.browser.grid = true
        controller.browser.group(by: .kind)
        controller.ui.layoutSubtreeIfNeeded()
        controller.browser.select([0])
        controller.startRename()
        let editor = try XCTUnwrap(controller.renameEditor)
        XCTAssertTrue(editor.field.superview === controller.browser)
        editor.field.stringValue = "Uncommitted.txt"
        controller.newTab(root)
        XCTAssertNil(controller.renameEditor)
        XCTAssertNil(editor.field.superview)
        editor.save()
        XCTAssertFalse(controller.history.canUndo)
        XCTAssertEqual(try String(contentsOf: entry.item.url), entry.item.name)
    }

    @MainActor private func ready(_ controller: ExplorerController) async throws {
        for _ in 0..<400 {
            if !controller.busy && !controller.pane.loading { return }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        throw CocoaError(.fileReadUnknown)
    }
}
