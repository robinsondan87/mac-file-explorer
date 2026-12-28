import AppKit
import XCTest
@testable import Explorer

@MainActor final class TransferManagerTests: XCTestCase {
    private func waitUntil(_ check: () -> Bool) async throws {
        for _ in 0..<400 {
            if check() { return }
            try await Task.sleep(nanoseconds: 12_000_000)
        }
        throw CocoaError(.fileReadUnknown)
    }

    private func fixture() throws -> (URL, URL, URL) {
        _ = NSApplication.shared
        let root = try Files.createFolder(in: FileManager.default.temporaryDirectory, name: UUID().uuidString)
        let folder = try Files.createFolder(in: root, name: "Target")
        let file = try Files.createFile(in: root, name: "Note.txt")
        try Data("Hello".utf8).write(to: file)
        return (root, folder, file)
    }

    func testPausedCopyAllowsAnotherPasteAndCancelReleasesCutReservation() async throws {
        let (root, folder, file) = try fixture()
        let other = try Files.createFile(in: root, name: "Other.txt")
        let old = FileClipboard.pasteboard
        let board = NSPasteboard.withUniqueName()
        FileClipboard.pasteboard = board
        let owner = ExplorerController(folder: folder)
        defer {
            FileClipboard.pasteboard = old
            board.releaseGlobally()
            owner.window?.close()
            try? FileManager.default.removeItem(at: root)
        }
        let manager = owner.transfers
        FileClipboard.write([file], move: true)
        owner.paste()
        let held = try XCTUnwrap(manager.jobs.first)
        manager.pause(held)
        XCTAssertTrue(owner.busy)
        XCTAssertFalse(FileClipboard.canPaste)
        FileClipboard.finishMove(board.changeCount)
        XCTAssertEqual(FileClipboard.cutURLs, [file])
        owner.paste()
        XCTAssertEqual(manager.jobs.count, 1)
        manager.cancel(held)
        XCTAssertFalse(owner.busy)
        XCTAssertTrue(FileClipboard.canPaste)
        XCTAssertEqual(FileClipboard.cutURLs, [file])

        owner.paste()
        let move = try XCTUnwrap(manager.jobs.last)
        manager.pause(move)
        FileClipboard.write([other], move: false)
        owner.paste()
        XCTAssertEqual(manager.jobs.count, 3)
        try await waitUntil { manager.jobs.last?.finished == true }
        XCTAssertTrue(owner.busy)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Other.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        manager.pause(move)
        try await waitUntil { !owner.busy }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("Note.txt")), "Hello")
        XCTAssertEqual(FileClipboard.read(), [other])
        manager.clearFinished()
        XCTAssertTrue(manager.jobs.isEmpty)
    }

    func testFailedRetryOnlyReplaysFailedRequests() async throws {
        let (root, folder, file) = try fixture()
        let absent = root.appendingPathComponent("Other.txt")
        let skipped = try Files.createFile(in: root, name: "Skip.txt")
        _ = try Files.createFile(in: folder, name: "Skip.txt")
        let owner = ExplorerController()
        defer { owner.window?.close(); try? FileManager.default.removeItem(at: root) }
        var prompts = 0
        owner.resolveTransferConflict = { _ in prompts += 1; return TransferDecision(choice: .skip) }
        owner.transfer([absent, file, skipped], to: folder, move: false)
        try await waitUntil { !owner.busy }
        let first = try XCTUnwrap(owner.transfers.jobs.first)
        XCTAssertEqual(first.errors.count, 1)
        XCTAssertEqual(first.failed.map(\.source), [absent])
        XCTAssertEqual(prompts, 1)
        try Data("New".utf8).write(to: absent)
        owner.transfers.retry(first)
        owner.transfers.retry(first)
        try await waitUntil { !owner.busy }
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(owner.transfers.jobs.count, 2)
        XCTAssertTrue(owner.transfers.jobs.last?.errors.isEmpty == true)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("Other.txt")), "New")
    }

    func testPendingCopyRejectsChangedDestinationAndSource() throws {
        let (root, folder, file) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let request = TransferRequest(source: file, folder: folder, move: true)
        let guarded = request.guardedForQueue()
        _ = try Files.rename(folder, to: "Original")
        _ = try Files.createFolder(in: root, name: "Target")
        let rejected = TransferEngine(resolve: { _ in .init(choice: .cancel) }).run([guarded])
        XCTAssertEqual(rejected.failed.count, 1)
        XCTAssertEqual(try String(contentsOf: file), "Hello")
        let next = request.guardedForQueue()
        _ = try Files.rename(file, to: "Original note")
        try Data("Replacement".utf8).write(to: file)
        let second = TransferEngine(resolve: { _ in .init(choice: .cancel) }).run([next])
        XCTAssertEqual(second.failed.count, 1)
        XCTAssertEqual(try String(contentsOf: file), "Replacement")
        XCTAssertTrue(try Files.list(folder, hidden: true).isEmpty)
    }

    func testMissingPathIsOnlyRecheckedAfterAnExplicitRetry() throws {
        let (root, folder, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("Appeared.txt")
        let guarded = TransferRequest(source: path, folder: folder, move: true).guardedForQueue()
        try Data("Newer file".utf8).write(to: path)
        let result = TransferEngine(resolve: { _ in .init(choice: .cancel) }).run([guarded])
        XCTAssertEqual(try String(contentsOf: path), "Newer file")
        XCTAssertEqual(result.failed.count, 1)
        let retry = result.failed.map { $0.guardedForQueue() }
        let again = TransferEngine(resolve: { _ in .init(choice: .cancel) }).run(retry)
        XCTAssertTrue(again.errors.isEmpty)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("Appeared.txt")), "Newer file")
    }

    func testActiveCancellationAdvancesNextJobWithoutRetryingCancellation() async throws {
        let (root, folder, file) = try fixture()
        let second = try Files.createFile(in: root, name: "Next.txt")
        let owner = ExplorerController()
        defer { owner.window?.close(); try? FileManager.default.removeItem(at: root) }
        let first = TransferRequest(source: file, folder: folder, move: false) { control in
            control.setPaused(true)
            try control.checkpoint()
        }
        owner.transfer([first], title: "First")
        owner.transfer([second], to: folder, move: false)
        try await waitUntil { owner.transfers.active?.control.isPaused == true }
        let running = try XCTUnwrap(owner.transfers.active)
        XCTAssertEqual(running.title, "First")
        XCTAssertEqual(owner.transfers.jobs.count, 2)
        owner.transfers.cancel(running)
        try await waitUntil { !owner.busy }
        XCTAssertTrue(running.finished)
        XCTAssertTrue(running.failed.isEmpty)
        XCTAssertEqual(try Files.list(folder, hidden: true).map(\.name), ["Next.txt"])
    }
}
