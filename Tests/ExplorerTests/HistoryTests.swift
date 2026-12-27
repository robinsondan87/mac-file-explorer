import AppKit
import XCTest
@testable import Explorer

final class HistoryTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    @MainActor private func apply(_ direction: FileHistory.Direction, _ history: FileHistory) throws {
        let batch = try XCTUnwrap(history.next(direction))
        var blocked: UUID?
        let changes = try batch.points.indices.map { index in
            let (_, inverse) = try batch.restore(at: index, blocked: &blocked)
            return try XCTUnwrap(inverse)
        }
        history.finish(direction, inverses: changes)
    }

    @MainActor func testMoveAndTrashUndoRefuseRedirectedParent() throws {
        let parent = try Files.createFolder(in: root, name: "Source")
        let other = try Files.createFolder(in: root, name: "Unrelated")
        let first = try Files.createFile(in: parent, name: "Move")
        let second = try Files.createFile(in: parent, name: UUID().uuidString)
        let moved = try Files.transfer(first, to: root, move: true, keepBoth: false)
        let trashed = try Files.trash(second)
        let move = try XCTUnwrap(RestorePoint(first, moved))
        let putBack = try XCTUnwrap(RestorePoint.trashed(second, trashed))
        let saved = try Files.rename(parent, to: "Saved")
        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: other)
        XCTAssertThrowsError(try move.restore())
        XCTAssertThrowsError(try putBack.restore())
        XCTAssertTrue(try Files.list(other, hidden: true).isEmpty)
        try FileManager.default.removeItem(at: parent)
        _ = try Files.rename(saved, to: "Source")
        XCTAssertEqual(try move.restore(), first)
        XCTAssertEqual(try putBack.restore(), second)
    }

    @MainActor func testMergeUndoRefusesReplacementParentThenRetriesAndRedoes() throws {
        let history = FileHistory()
        let target = try Files.createFolder(in: root, name: "Destination")
        let name = UUID().uuidString
        let original = try Files.createFolder(in: root, name: name)
        let existing = try Files.createFolder(in: target, name: name)
        let child = try Files.createFile(in: original, name: "Child")
        let moved = existing.appendingPathComponent("Child")
        let result = TransferEngine(resolve: { _ in .init(choice: .merge) }).run([
            .init(source: original, folder: target, move: true)
        ])
        XCTAssertTrue(result.errors.isEmpty)
        history.record(result.changes, title: "Move")
        let replacement = try Files.createFolder(in: root, name: name)
        let batch = try XCTUnwrap(history.next(.undo))
        XCTAssertEqual(batch.points.count, 2)
        for point in batch.points { XCTAssertThrowsError(try point.restore()) }
        XCTAssertTrue(try Files.list(replacement, hidden: true).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
        _ = try Files.rename(replacement, to: "Unrelated")
        try apply(.undo, history)
        XCTAssertTrue(FileManager.default.fileExists(atPath: child.path))
        try apply(.redo, history)
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
        try apply(.undo, history)
        XCTAssertTrue(FileManager.default.fileExists(atPath: child.path))
    }

    @MainActor func testReplaceDoesNotTrashLiveCopyWhenBackupIsMissing() throws {
        let history = FileHistory()
        let target = try Files.createFolder(in: root, name: "Target")
        let name = UUID().uuidString
        let source = try Files.createFile(in: root, name: name)
        try Data("New".utf8).write(to: source)
        let old = try Files.createFile(in: target, name: name)
        let result = TransferEngine(resolve: { _ in .init(choice: .replace) }).run([
            .init(source: source, folder: target, move: false)
        ])
        XCTAssertTrue(result.errors.isEmpty)
        history.record(result.changes, title: "Copy")
        let backup = try XCTUnwrap(result.changes.first?.current)
        try Files.moveExclusive(backup, to: root.appendingPathComponent("Recovered"))
        XCTAssertThrowsError(try apply(.undo, history))
        XCTAssertEqual(try String(contentsOf: old), "New")
    }

    @MainActor func testCrossVolumeMoveJournalKeepsLiveCopyOnUndoAndRedoCollision() throws {
        // Simulate the two-volume journal on one disk: publish a copy, then trash the source.
        let history = FileHistory()
        let target = try Files.createFolder(in: root, name: "Target")
        let name = UUID().uuidString
        let original = try Files.createFile(in: root, name: name)
        try Data("Work".utf8).write(to: original)
        let copy = try Files.transfer(original, to: target, move: false, keepBoth: false)
        let trashed = try Files.trash(original)
        var points = [try XCTUnwrap(RestorePoint.created(copy)), try XCTUnwrap(RestorePoint.trashed(original, trashed))]
        RestorePoint.link(&points, from: 0)
        history.record(points, title: "Move")
        for direction in [FileHistory.Direction.undo, .redo] {
            let live = direction == .undo ? copy : original
            let folder = direction == .undo ? root! : target
            let blocker = try Files.createFile(in: folder, name: name)
            let batch = try XCTUnwrap(history.next(direction))
            var blocked: UUID?
            for index in batch.points.indices {
                XCTAssertThrowsError(try batch.restore(at: index, blocked: &blocked))
            }
            XCTAssertEqual(try String(contentsOf: live), "Work")
            XCTAssertEqual(try String(contentsOf: blocker), "")
            _ = try Files.rename(blocker, to: "Blocker")
            try apply(direction, history)
        }
        let remaining = try XCTUnwrap(history.next(.undo)?.points.first)
        _ = try remaining.restore()
    }

    @MainActor func testCreateRenameTrashRoundTrip() throws {
        let history = FileHistory()
        let name = UUID().uuidString
        let file = try Files.createFile(in: root, name: name)
        try Data("Important".utf8).write(to: file)
        history.recordCreated([file], title: "New Text Document")
        let renamed = try Files.rename(file, to: name + ".txt")
        history.record([try XCTUnwrap(RestorePoint(file, renamed))], title: "Rename")
        let trashed = try Files.trash(renamed)
        history.record([try XCTUnwrap(RestorePoint.trashed(renamed, trashed))], title: "Move to Trash")
        XCTAssertEqual(history.undoTitle, "Undo Move to Trash")
        try apply(.undo, history)
        XCTAssertEqual(try String(contentsOf: renamed), "Important")
        XCTAssertEqual(history.undoTitle, "Undo Rename")
        try apply(.undo, history)
        XCTAssertEqual(try String(contentsOf: file), "Important")
        XCTAssertEqual(history.undoTitle, "Undo New Text Document")
        try apply(.undo, history)
        XCTAssertFalse(history.canUndo)
        XCTAssertEqual(history.redoTitle, "Redo New Text Document")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try apply(.redo, history)
        try apply(.redo, history)
        try apply(.redo, history)
        XCTAssertFalse(history.canRedo)
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamed.path))
        try apply(.undo, history)
        XCTAssertEqual(try String(contentsOf: renamed), "Important")
    }

    @MainActor func testCapacityAndBranching() throws {
        let history = FileHistory(capacity: 2)
        var source = try Files.createFile(in: root, name: "Start")
        for i in 1...3 {
            let output = try Files.rename(source, to: "Name-\(i)")
            history.record([try XCTUnwrap(RestorePoint(source, output))], title: "Rename \(i)")
            source = output
        }
        try apply(.undo, history)
        try apply(.undo, history)
        XCTAssertFalse(history.canUndo)
        XCTAssertEqual(history.redoTitle, "Redo Rename 2")
        let other = try Files.createFile(in: root, name: "New")
        history.recordCreated([other], title: "New Text Document")
        XCTAssertFalse(history.canRedo)
        XCTAssertEqual(history.undoTitle, "Undo New Text Document")
    }

    @MainActor func testCreationUndoDoesNotTrashChangedTreesOrReplacementFiles() throws {
        let tree = try Files.createFolder(in: root, name: "Extracted")
        let sub = try Files.createFolder(in: tree, name: "Child")
        let file = try Files.createFile(in: sub, name: "Note.txt")
        let history = FileHistory()
        history.recordCreated([tree, file], title: "Extract")
        XCTAssertEqual(history.next(.undo)?.points.count, 1)
        try Data("New work".utf8).write(to: file)
        XCTAssertThrowsError(try apply(.undo, history))
        XCTAssertEqual(try String(contentsOf: file), "New work")
        history.recordCreated([file], title: "Copy")
        _ = try Files.rename(file, to: "Original")
        let replacement = try Files.createFile(in: sub, name: "Note.txt")
        XCTAssertThrowsError(try apply(.undo, history))
        XCTAssertTrue(FileManager.default.fileExists(atPath: replacement.path))
    }

    @MainActor func testNestedCreationsCanBeRewoundAndReplayed() throws {
        let history = FileHistory()
        let folder = try Files.createFolder(in: root, name: UUID().uuidString)
        history.recordCreated([folder], title: "New Folder")
        let child = try Files.createFile(in: folder, name: UUID().uuidString)
        history.recordCreated([child], title: "New Text Document")
        try apply(.undo, history)
        try apply(.undo, history)
        XCTAssertTrue(try Files.list(root, hidden: true).isEmpty)
        try apply(.redo, history)
        try apply(.redo, history)
        XCTAssertTrue(FileManager.default.fileExists(atPath: child.path))
    }

    @MainActor func testFailedMembersOfOneBatchCanBeRetriedIndependently() throws {
        let history = FileHistory()
        let folder = try Files.createFolder(in: root, name: "Target")
        let files = try ["One", "Two"].map { try Files.createFile(in: root, name: $0) }
        let moves = try files.map { file in
            let url = try Files.transfer(file, to: folder, move: true, keepBoth: true)
            return try XCTUnwrap(RestorePoint(file, url))
        }
        history.record(moves, title: "Move")
        let blocker = try Files.createFile(in: root, name: "Two")
        let batch = try XCTUnwrap(history.next(.undo))
        XCTAssertThrowsError(try batch.points[0].restore())
        let successful = batch.points[1]
        let output = try successful.restore()
        history.finish(.undo, inverses: [try XCTUnwrap(successful.inverse(at: output))], retry: [batch.points[0]])
        XCTAssertEqual(history.next(.undo)?.points.count, 1)
        XCTAssertEqual(history.next(.redo)?.points.count, 1)
        _ = try Files.rename(blocker, to: "Blocker")
        try apply(.undo, history)
        XCTAssertTrue(try Files.list(folder, hidden: true).isEmpty)
        try apply(.redo, history)
        try apply(.redo, history)
        XCTAssertEqual(Set(try Files.list(folder, hidden: true).map(\.name)), ["One", "Two"])
    }

    @MainActor func testZipAndExtractionRoundTripPreservesExistingItems() throws {
        let history = FileHistory()
        let folder = try Files.createFolder(in: root, name: UUID().uuidString)
        let child = try Files.createFile(in: folder, name: "Nested.txt")
        try Data("Nested".utf8).write(to: child)
        let file = try Files.createFile(in: root, name: UUID().uuidString)
        try Data("Separate".utf8).write(to: file)
        let zip = try Files.compress([folder, file])
        history.recordCreated([zip], title: "Compress")
        let destination = try Files.createFolder(in: root, name: "Output")
        let prior = try Files.createFile(in: destination, name: file.lastPathComponent)
        try Data("Prior".utf8).write(to: prior)
        let extracted = try ArchiveReader(zip).extract([], to: destination)
        XCTAssertEqual(extracted.count, 2)
        history.record(FileHistory.createdChanges(extracted), title: "Extract")
        try apply(.undo, history)
        XCTAssertEqual(try Files.list(destination, hidden: true).map(\.name), [prior.lastPathComponent])
        try apply(.undo, history)
        XCTAssertFalse(FileManager.default.fileExists(atPath: zip.path))
        try apply(.redo, history)
        try apply(.redo, history)
        XCTAssertTrue(FileManager.default.fileExists(atPath: zip.path))
        let nested = destination.appendingPathComponent(folder.lastPathComponent).appendingPathComponent("Nested.txt")
        XCTAssertEqual(try String(contentsOf: nested), "Nested")
        let duplicate = try XCTUnwrap(extracted.first { $0.lastPathComponent != folder.lastPathComponent })
        XCTAssertEqual(try String(contentsOf: duplicate), "Separate")
        XCTAssertEqual(try String(contentsOf: prior), "Prior")
    }

    @MainActor func testGroupedCopyAndMoveUseOneWindowHistoryAcrossTabs() async throws {
        _ = NSApplication.shared
        let controller = ExplorerController(folder: root)
        defer { controller.window?.close() }
        let names = [UUID().uuidString, UUID().uuidString]
        let files = try names.map { try Files.createFile(in: root, name: $0) }
        let destination = try Files.createFolder(in: root, name: "Destination")
        let second = try Files.createFolder(in: root, name: "Second")
        let copies = names.map { destination.appendingPathComponent($0) }
        controller.transfer(files, to: destination, move: false)
        try await wait(for: controller)
        controller.newTab(destination)
        controller.transfer(copies, to: second, move: true)
        try await wait(for: controller)
        XCTAssertEqual(controller.history.undoTitle, "Undo Move")
        controller.undo()
        try await wait(for: controller)
        XCTAssertEqual(controller.history.undoTitle, "Undo Copy")
        XCTAssertEqual(try Files.list(destination, hidden: false).count, 2)
        controller.chooseTab(0)
        controller.undo()
        try await wait(for: controller)
        XCTAssertFalse(controller.history.canUndo)
        XCTAssertTrue(try Files.list(destination, hidden: false).isEmpty)
        for _ in 0..<2 {
            controller.redo()
            try await wait(for: controller)
        }
        XCTAssertFalse(controller.history.canRedo)
        XCTAssertEqual(Set(try Files.list(second, hidden: false).map(\.name)), Set(names))
        XCTAssertTrue(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    @MainActor private func wait(for controller: ExplorerController) async throws {
        for _ in 0..<200 {
            if !controller.busy { return }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        XCTFail("File operation timed out")
    }
}
