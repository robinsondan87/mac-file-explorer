import Foundation
import XCTest
@testable import Explorer

final class FilesTests: XCTestCase {
    private let manager = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try manager.removeItem(at: root)
    }

    private func link(_ name: String, to target: URL, in folder: URL? = nil) throws -> URL {
        let url = (folder ?? root!).appendingPathComponent(name, isDirectory: false)
        try manager.createSymbolicLink(at: url, withDestinationURL: target)
        return url
    }

    private func expectCollision<T>(_ operation: @autoclosure () throws -> T,
                                    file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try operation(), file: file, line: line) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteFileExists, file: file, line: line)
        }
    }

    func testListItemsAndHiddenFiles() throws {
        let dir = try Files.createFolder(in: root, name: "Documents")
        let app = try Files.createFolder(in: root, name: "Editor.app")
        let note = try Files.createFile(in: root, name: "Note.txt")
        try Data("hello".utf8).write(to: note)
        _ = try Files.createFile(in: root, name: ".settings")
        let items = try Files.list(root, hidden: false)
        XCTAssertEqual(Set(items.map(\.name)), ["Documents", "Editor.app", "Note.txt"])
        XCTAssertEqual(items.filter(\.isFolder).map(\.url), [dir])
        XCTAssertFalse(try Files.item(app).isFolder)
        let entry = try Files.item(note)
        XCTAssertEqual(entry.size, 5)
        XCTAssertNotNil(entry.modified)
        XCTAssertFalse(entry.kind.isEmpty)
        XCTAssertEqual(try Files.list(root, hidden: true).filter(\.isHidden).map(\.name), [".settings"])
        XCTAssertThrowsError(try Files.list(note, hidden: true))
    }

    func testRecursiveSearchMatchesWildcardsAndSkipsPackages() throws {
        let dir = try Files.createFolder(in: root, name: "Notes")
        let app = try Files.createFolder(in: root, name: "Editor.app")
        let hidden = try Files.createFolder(in: dir, name: ".cache")
        let note = try Files.createFile(in: dir, name: "Café 2.MD")
        let other = try Files.createFile(in: root, name: "Old.md")
        _ = try Files.createFile(in: app, name: "inside.md")
        _ = try Files.createFile(in: hidden, name: "secret.md")
        _ = try link("Cycle", to: root, in: dir)
        func find(_ text: String, hidden: Bool = false, limit: Int = 10) throws -> [URL] {
            try Files.search(root, query: text, hidden: hidden, limit: limit, cancelled: { false }).map(\.url)
        }
        XCTAssertEqual(Set(try find("*.md")), [note, other])
        XCTAssertEqual(try find("cafe"), [note])
        XCTAssertEqual(try find("cafe ?.md"), [note])
        XCTAssertEqual(try find("*.md", hidden: true).count, 3)
        XCTAssertEqual(try find("*", limit: 1).count, 1)
        XCTAssertTrue(try find("*\\").isEmpty)
        XCTAssertTrue(try find("").isEmpty)
        XCTAssertTrue(try Files.search(root, query: "*", hidden: true, limit: 10, cancelled: { true }).isEmpty)
        XCTAssertThrowsError(try Files.search(root.appendingPathComponent("missing"), query: "*",
                                              hidden: true, limit: 10, cancelled: { false }))
    }

    func testOpenLinkedFolderWithoutLosingItsLogicalPath() throws {
        let dir = try Files.createFolder(in: root, name: "Data")
        _ = try Files.createFile(in: dir, name: "File")
        let shortcut = try link("Shortcut", to: dir)
        let path = shortcut.appendingPathComponent("File", isDirectory: false)
        let item = try Files.item(shortcut)
        XCTAssertTrue(item.isLink)
        XCTAssertTrue(item.isFolder)
        XCTAssertEqual(try Files.list(shortcut, hidden: false).map(\.url), [path])
        XCTAssertEqual(try Files.search(shortcut, query: "*", hidden: false, limit: 5,
                                        cancelled: { false }).map(\.url), [path])
        let copy = try Files.transfer(shortcut, to: dir, move: false, keepBoth: false)
        XCTAssertTrue(try Files.item(copy).isLink)
        let dead = try link("Broken", to: root.appendingPathComponent("missing"))
        XCTAssertFalse(try Files.item(dead).isFolder)
        XCTAssertEqual(Files.uniqueName("Broken", in: root), "Broken (2)")
        expectCollision(try Files.createFile(in: root, name: "Broken"))
        expectCollision(try Files.rename(shortcut, to: "Broken"))
        XCTAssertFalse(manager.fileExists(atPath: root.appendingPathComponent("missing").path))
    }

    func testNameValidationAndNoClobber() throws {
        let dir = try Files.createFolder(in: root, name: "Sub")
        let note = try Files.createFile(in: dir, name: "report.txt")
        let other = try Files.createFile(in: dir, name: "other.txt")
        let bytes = Data("Keep this".utf8)
        try bytes.write(to: note)
        for invalid in ["", ".", "..", "  ", "a/b", "../\u{301}x", "x\0y"] {
            XCTAssertThrowsError(try Files.createFile(in: dir, name: invalid))
            XCTAssertThrowsError(try Files.createFolder(in: dir, name: invalid))
            XCTAssertThrowsError(try Files.rename(note, to: invalid))
        }
        expectCollision(try Files.createFile(in: dir, name: "report.txt"))
        expectCollision(try Files.rename(other, to: "report.txt"))
        expectCollision(try Files.createFolder(in: dir, name: "report.txt"))
        XCTAssertEqual(try Data(contentsOf: note), bytes)
        let renamed = try Files.rename(note, to: "Report.txt")
        XCTAssertEqual(try Data(contentsOf: renamed), bytes)
        XCTAssertEqual(try Files.list(dir, hidden: true).map(\.name).sorted(), ["Report.txt", "other.txt"])
        XCTAssertEqual(try Files.rename(renamed, to: "Report.txt"), renamed)
    }

    func testCopyMoveAndKeepBoth() throws {
        let dir = try Files.createFolder(in: root, name: "Inbox")
        let note = try Files.createFile(in: root, name: "report.txt")
        let original = Data("first".utf8)
        try original.write(to: note)
        let first = try Files.transfer(note, to: dir, move: false, keepBoth: false)
        try Data("second".utf8).write(to: note)
        expectCollision(try Files.transfer(note, to: dir, move: false, keepBoth: false))
        expectCollision(try Files.transfer(note, to: dir, move: true, keepBoth: false))
        let second = try Files.transfer(note, to: dir, move: false, keepBoth: true)
        XCTAssertEqual(second.lastPathComponent, "report (2).txt")
        let third = try Files.transfer(note, to: dir, move: true, keepBoth: true)
        XCTAssertEqual(third.lastPathComponent, "report (3).txt")
        XCTAssertFalse(manager.fileExists(atPath: note.path))
        XCTAssertEqual(try Data(contentsOf: first), original)
        XCTAssertEqual(try Data(contentsOf: third), Data("second".utf8))
        XCTAssertEqual(try Files.transfer(third, to: dir, move: true, keepBoth: true), third)
        let copy = try Files.transfer(dir, to: root, move: false, keepBoth: true)
        XCTAssertEqual(try Files.list(copy, hidden: false).count, 3)
    }

    func testRecursiveTransferIsRejectedThroughLinksAndSimilarNamesAreAllowed() throws {
        let dir = try Files.createFolder(in: root, name: "Main")
        let inside = try Files.createFolder(in: dir, name: "Child")
        let similar = try Files.createFolder(in: root, name: "Main Backup")
        let shortcut = try link("Shortcut", to: inside)
        for destination in [dir, inside, shortcut] {
            for move in [false, true] {
                XCTAssertThrowsError(try Files.transfer(dir, to: destination, move: move, keepBoth: true))
            }
        }
        let copy = try Files.transfer(dir, to: similar, move: false, keepBoth: false)
        XCTAssertEqual(try Files.list(copy, hidden: true).map(\.name), ["Child"])
        XCTAssertTrue(try Files.list(inside, hidden: true).isEmpty)
    }

    func testTrashIsRecoverable() throws {
        let file = try Files.createFile(in: root, name: "\(UUID().uuidString).txt")
        let payload = Data("Recovery test".utf8)
        try payload.write(to: file)
        let trashed = try Files.trash(file)
        XCTAssertFalse(manager.fileExists(atPath: file.path))
        XCTAssertNotEqual(file.path, trashed.path)
        try manager.moveItem(at: trashed, to: file)
        XCTAssertEqual(try Data(contentsOf: file), payload)
    }
}

extension FilesTests {
    func testCompressesMultipleFilesIncludingNestedItemsWithoutOverwriting() throws {
        let directory = try Files.createFolder(in: root, name: "Test folder")
        let one = try Files.createFile(in: directory, name: "Inside.txt")
        let two = try Files.createFile(in: root, name: "-Notes.txt")
        let prior = try Files.createFile(in: root, name: "Archive.zip")
        try Data("original".utf8).write(to: prior)
        try Data("inside".utf8).write(to: one)
        try Data("notes".utf8).write(to: two)
        XCTAssertThrowsError(try Files.compress([one, two]))
        let output = try Files.compress([directory, two])
        XCTAssertEqual(output.lastPathComponent, "Archive (2).zip")
        XCTAssertEqual(try String(contentsOf: prior), "original")
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        reader.arguments = ["-p", output.path]
        let pipe = Pipe()
        reader.standardOutput = pipe
        try reader.run()
        reader.waitUntilExit()
        XCTAssertEqual(reader.terminationStatus, 0)
        XCTAssertEqual(String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8), "insidenotes")
    }
}
