import Darwin
import Foundation
import XCTest
@testable import Explorer

final class TransferTests: XCTestCase {
    private let manager = FileManager.default
    private var root: URL!
    private var source: URL!
    private var destination: URL!

    override func setUpWithError() throws {
        root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        source = try Files.createFolder(in: root, name: "Source")
        destination = try Files.createFolder(in: root, name: "Destination")
    }

    override func tearDownWithError() throws {
        try manager.removeItem(at: root)
    }

    @discardableResult
    private func write(_ folder: URL, _ name: String, _ text: String) throws -> URL {
        let file = try Files.createFile(in: folder, name: name)
        try Data(text.utf8).write(to: file)
        return file
    }

    private func request(_ file: URL, move: Bool = false) -> TransferRequest {
        TransferRequest(source: file, folder: destination, move: move)
    }

    private func replay(_ changes: [RestorePoint]) throws -> [RestorePoint] {
        try changes.reversed().map {
            let target = try $0.restore()
            return try XCTUnwrap($0.inverse(at: target))
        }
    }

    func testApplyToAllSkipsClashesButCopiesNewItems() throws {
        let one = try write(source, "One", "incoming")
        let two = try write(source, "Two", "incoming")
        let three = try write(source, "Three", "added")
        try write(destination, "One", "original")
        try write(destination, "Two", "original")
        var prompts = 0
        let job = TransferEngine(resolve: { conflict in
            prompts += 1
            XCTAssertEqual(conflict.kind, .files)
            return TransferDecision(choice: .skip, applyToAll: true)
        })
        let result = job.run([request(one, move: true), request(two, move: true), request(three, move: true)])
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(result.retry, [one, two])
        XCTAssertTrue(result.errors.isEmpty, "\(result.errors)")
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("One")), "original")
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("Three")), "added")
        XCTAssertFalse(manager.fileExists(atPath: three.path))
    }

    func testReplaceFileAndUndoRedoRestoresBothVersions() throws {
        let name = UUID().uuidString
        let file = try write(source, name, "incoming")
        let old = try write(destination, name, "existing")
        let result = TransferEngine(resolve: { _ in .init(choice: .replace) }).run([request(file)])
        XCTAssertTrue(result.errors.isEmpty, "\(result.errors)")
        XCTAssertEqual(try String(contentsOf: old), "incoming")
        let redo = try replay(result.changes)
        XCTAssertEqual(try String(contentsOf: old), "existing")
        let undo = try replay(redo)
        XCTAssertEqual(try String(contentsOf: old), "incoming")
        // Return the remaining fixture from Trash before temporary directory cleanup.
        _ = try Files.rename(old, to: "After redo")
        _ = try XCTUnwrap(undo.first).restore()
    }

    func testMergeFoldersAndMoveWithNestedReplacementHasOneReversibleJournal() throws {
        let name = UUID().uuidString
        let incoming = try Files.createFolder(in: source, name: name)
        let existing = try Files.createFolder(in: destination, name: name)
        let left = try Files.createFolder(in: incoming, name: "Nested")
        let right = try Files.createFolder(in: existing, name: "Nested")
        let file = try write(left, "Note", "new")
        let prior = try write(right, "Note", "old")
        try write(left, "Added", "added")
        let retained = try write(existing, "Unrelated", "retained")
        var kinds: [TransferConflict.Kind] = []
        let result = TransferEngine(resolve: { conflict in
            kinds.append(conflict.kind)
            return .init(choice: conflict.kind == .folders ? .merge : .replace, applyToAll: true)
        }).run([request(incoming, move: true)])
        XCTAssertEqual(kinds, [.folders, .files])
        XCTAssertTrue(result.errors.isEmpty, "\(result.errors)")
        XCTAssertFalse(manager.fileExists(atPath: incoming.path))
        XCTAssertEqual(try String(contentsOf: retained), "retained")
        XCTAssertEqual(try String(contentsOf: prior), "new")
        let redo = try replay(result.changes)
        XCTAssertEqual(try String(contentsOf: prior), "old")
        XCTAssertEqual(try String(contentsOf: file), "new")
        XCTAssertEqual(try String(contentsOf: retained), "retained")
        let undo = try replay(redo)
        XCTAssertEqual(try String(contentsOf: prior), "new")
        XCTAssertFalse(manager.fileExists(atPath: incoming.path))
        _ = try replay(undo)
    }

    func testCopyFolderRetainsMetadataAndSymlinksAndKeepsExistingTree() throws {
        let tree = try Files.createFolder(in: source, name: "Folder")
        _ = try Files.createFolder(in: destination, name: "Folder")
        let note = try write(tree, "Note", "contents")
        let modified = Date(timeIntervalSince1970: 1_600_000_000)
        try manager.setAttributes([.modificationDate: modified], ofItemAtPath: note.path)
        try manager.createSymbolicLink(atPath: tree.appendingPathComponent("Alias").path, withDestinationPath: "Note")
        let result = TransferEngine(resolve: { _ in .init(choice: .keepBoth) }).run([request(tree)])
        XCTAssertTrue(result.errors.isEmpty, "\(result.errors)")
        let copied = try XCTUnwrap(result.outputs.first)
        XCTAssertEqual(copied.lastPathComponent, "Folder (2)")
        XCTAssertEqual(try manager.destinationOfSymbolicLink(atPath: copied.appendingPathComponent("Alias").path), "Note")
        XCTAssertEqual(try Files.item(copied.appendingPathComponent("Note")).modified, modified)
        XCTAssertEqual(try String(contentsOf: copied.appendingPathComponent("Alias")), "contents")
    }

    func testPartialFolderMoveLeavesSkippedFilesInSourceAndPreservesCut() throws {
        let incoming = try Files.createFolder(in: source, name: "Notes")
        let existing = try Files.createFolder(in: destination, name: "Notes")
        let skipped = try write(incoming, "Entry", "new")
        let prior = try write(existing, "Entry", "old")
        let added = try write(incoming, "New", "moved")
        let result = TransferEngine(resolve: { conflict in
            .init(choice: conflict.kind == .folders ? .merge : .skip)
        }).run([request(incoming, move: true)])
        XCTAssertTrue(result.errors.isEmpty)
        XCTAssertEqual(result.retry, [incoming])
        XCTAssertEqual(try String(contentsOf: prior), "old")
        XCTAssertEqual(try String(contentsOf: skipped), "new")
        XCTAssertFalse(manager.fileExists(atPath: added.path))
        _ = try replay(result.changes)
        XCTAssertEqual(try String(contentsOf: added), "moved")
    }

    func testCancelOnConflictKeepsPriorBatchChangesUndoable() throws {
        let first = try write(source, "First", "moved")
        let second = try write(source, "Second", "new")
        let last = try write(source, "Last", "waiting")
        let old = try write(destination, "Second", "old")
        var updates: [TransferProgress] = []
        let job = TransferEngine(interval: 0, resolve: { _ in .init(choice: .cancel) }) { updates.append($0) }
        let result = job.run([first, second, last].map { request($0, move: true) })
        XCTAssertTrue(result.cancelled)
        XCTAssertTrue(result.errors.isEmpty)
        XCTAssertEqual(result.retry, [second, last])
        XCTAssertTrue(updates.contains { $0.itemsPerSecond > 0 && $0.finished == 1 && $0.count == 3 })
        XCTAssertEqual(try String(contentsOf: old), "old")
        XCTAssertEqual(try String(contentsOf: second), "new")
        XCTAssertEqual(try String(contentsOf: last), "waiting")
        _ = try replay(result.changes)
        XCTAssertEqual(try String(contentsOf: first), "moved")
    }

    func testCopyOntoSelfAndDanglingLinksUseAvailableNumber() throws {
        let file = try write(source, "Note.txt", "original")
        let link = source.appendingPathComponent("Note (2).txt")
        try manager.createSymbolicLink(atPath: link.path, withDestinationPath: "Missing")
        let request = TransferRequest(source: file, folder: source, move: false)
        let result = TransferEngine(resolve: { _ in
            XCTFail("Never offer to replace the source")
            return .init(choice: .cancel)
        }).run([request])
        XCTAssertTrue(result.errors.isEmpty)
        XCTAssertEqual(result.outputs.first?.lastPathComponent, "Note (3).txt")
        XCTAssertEqual(try manager.destinationOfSymbolicLink(atPath: link.path), "Missing")
        XCTAssertEqual(try String(contentsOf: file), "original")
    }

    func testChangingASourceWhileCopyingDoesNotPublishIt() throws {
        let file = try Files.createFile(in: source, name: "Editing")
        try Data(repeating: 0, count: 2_097_152).write(to: file)
        var changed = false
        let job = TransferEngine(interval: 0, resolve: { _ in .init(choice: .cancel) }) { value in
            if value.completed > 0 && !changed {
                changed = true
                try? Data("Edited".utf8).write(to: file, options: .atomic)
            }
        }
        let result = job.run([request(file)])
        XCTAssertTrue(changed)
        XCTAssertEqual(try String(contentsOf: file), "Edited")
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertTrue(try manager.contentsOfDirectory(atPath: destination.path).isEmpty)
    }

    func testCancellationDuringLargeFileDoesNotReplaceOrPublishPartialOutput() throws {
        let name = UUID().uuidString
        let file = try Files.createFile(in: source, name: name)
        try Data(repeating: 88, count: 8_388_608).write(to: file)
        let target = try write(destination, name, "keep")
        let control = TransferControl()
        var partial: TransferProgress?
        let engine = TransferEngine(control: control, interval: 0, resolve: { _ in .init(choice: .replace) }) { value in
            if value.completed > 0 && value.completed < value.total {
                partial = value
                control.cancel()
            }
        }
        let result = engine.run([request(file)])
        XCTAssertTrue(result.cancelled)
        XCTAssertTrue(result.errors.isEmpty)
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertGreaterThan(try XCTUnwrap(partial).bytesPerSecond, 0)
        XCTAssertEqual(try String(contentsOf: target), "keep")
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: destination.path), [name])
    }

    func testPausedWorkerSleepsAndResumesOrCancels() throws {
        for cancel in [false, true] {
            let control = TransferControl()
            control.setPaused(true)
            let started = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                started.signal()
                do { try control.checkpoint(); XCTAssertFalse(cancel) }
                catch { XCTAssertTrue(cancel) }
                finished.signal()
            }
            XCTAssertEqual(started.wait(timeout: .now() + 2), .success)
            XCTAssertEqual(finished.wait(timeout: .now() + 0.05), .timedOut)
            if cancel { control.cancel() } else { control.setPaused(false) }
            XCTAssertEqual(finished.wait(timeout: .now() + 2), .success)
        }
    }

    func testReplacingAChangedDestinationAndCopyToDescendantAreRejected() throws {
        let file = try write(source, "File", "new")
        let target = try write(destination, "File", "old")
        let job = TransferEngine(resolve: { _ in
            try? Data("changed in another app".utf8).write(to: target)
            return .init(choice: .replace)
        })
        let result = job.run([request(file), TransferRequest(source: root, folder: destination, move: true)])
        XCTAssertEqual(result.errors.count, 2)
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertEqual(try String(contentsOf: target), "changed in another app")
        XCTAssertEqual(try String(contentsOf: file), "new")
    }
}
