import Darwin
import Foundation
import XCTest
@testable import Explorer

final class ArchiveReaderTests: XCTestCase {
    private var root: URL!
    private var folder: URL!
    private var output: URL!
    private let text = Data(String(repeating: "Read me! ", count: 16_384).utf8)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        output = try Files.createFolder(in: root, name: "Results")
        folder = try Files.createFolder(in: root, name: "Photos")
        _ = try Files.createFolder(in: folder, name: "Empty")
        _ = try Files.createFile(in: folder, name: ".hidden")
        try text.write(to: folder.appendingPathComponent("Café 🍎.txt"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func fixture(_ filename: String, _ flags: [String] = [], inputs: [String] = ["Photos"]) throws -> URL {
        let file = root.appendingPathComponent(filename)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        task.environment = ["COPYFILE_DISABLE": "1", "LC_ALL": "en_US.UTF-8"]
        task.currentDirectoryURL = root
        task.arguments = ["-cf", file.path] + flags + inputs
        try task.run()
        task.waitUntilExit()
        XCTAssertEqual(task.terminationStatus, 0)
        return file
    }

    func testBrowsingAndExtractingSupportedFormats() throws {
        let formats = [("a.7z", ["--format", "7zip"]), ("b.tar.gz", ["-z"]),
                       ("c.tbz2", ["-j"]), ("d.txz", ["-J"]), ("e.tar", [])]
        for (name, flags) in formats {
            let archive = try fixture(name, flags)
            XCTAssertTrue(ArchiveReader.supports(archive))
            let reader = try ArchiveReader(archive)
            XCTAssertEqual(try reader.list("", hidden: true).map(\.name), ["Photos"])
            let children = try reader.list("Photos", hidden: false)
            XCTAssertEqual(Set(children.map(\.name)), ["Café 🍎.txt", "Empty"])
            XCTAssertEqual(children.first { !$0.isFolder }?.size, Int64(text.count))
            XCTAssertEqual(try reader.list("Photos", hidden: true).count, 3)
            XCTAssertTrue(try reader.list("Photos/Empty", hidden: false).isEmpty)
            XCTAssertThrowsError(try reader.list("Photos/missing", hidden: true))
            XCTAssertThrowsError(try reader.extract(["../"], to: output))
            let files = try reader.extract([], to: output)
            XCTAssertEqual(files.count, 1)
            XCTAssertEqual(try Data(contentsOf: files[0].appendingPathComponent("Café 🍎.txt")), text)
            XCTAssertTrue(FileManager.default.fileExists(atPath: files[0].appendingPathComponent("Empty").path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: files[0].appendingPathComponent(".hidden").path))
        }
        XCTAssertEqual(try Files.list(output, hidden: true).count, formats.count)
    }

    func testZipRoundTripAndSelectingDirectoriesWithoutDuplicates() throws {
        let archive = try Files.compress([folder])
        let reader = try ArchiveReader(archive)
        let selected = try reader.extract(["Photos/Café 🍎.txt", "Photos", "Photos"], to: output)
        XCTAssertEqual(selected.map(\.lastPathComponent), ["Photos"])
        XCTAssertEqual(try Data(contentsOf: selected[0].appendingPathComponent("Café 🍎.txt")), text)
        let single = try reader.extract(["Photos/Café 🍎.txt"], to: output)
        XCTAssertEqual(single.map(\.lastPathComponent), ["Café 🍎.txt"])
        XCTAssertEqual(try Data(contentsOf: single[0]), text)
        let info = try FileManager.default.attributesOfItem(atPath: single[0].path)
        XCTAssertEqual(info[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try Files.list(output, hidden: true).count, 2)
    }

    func testInferredFoldersAndConflictingBasenamesKeepBoth() throws {
        let nested = try Files.createFolder(in: folder, name: "Nested")
        let a = try Files.createFile(in: nested, name: "Notes.txt")
        try Data("first".utf8).write(to: a)
        let b = try Files.createFile(in: folder, name: "Notes.txt")
        try Data("second".utf8).write(to: b)
        let selection = ["Photos/Nested/Notes.txt", "Photos/Notes.txt"]
        let archive = try fixture("Read.ZIP", ["--format", "zip"], inputs: selection)
        XCTAssertTrue(ArchiveReader.supports(archive))
        let reader = try ArchiveReader(archive)
        XCTAssertEqual(try reader.list("Photos/Nested", hidden: false).map(\.name), ["Notes.txt"])
        let results = try reader.extract(selection, to: output)
        XCTAssertEqual(results.map(\.lastPathComponent), ["Notes.txt", "Notes (2).txt"])
        XCTAssertEqual(try results.map { try String(contentsOf: $0) }, ["first", "second"])
    }

    func testRejectsTraversalLinksAndChangedSources() throws {
        let malicious = try fixture("Path.tar", ["-s", "|^Photos|../escape|"])
        XCTAssertThrowsError(try ArchiveReader(malicious))
        let link = folder.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: output)
        let linked = try fixture("Link.tar")
        XCTAssertThrowsError(try ArchiveReader(linked))
        let badZip = try Files.compress([folder])
        XCTAssertThrowsError(try ArchiveReader(badZip))
        try FileManager.default.removeItem(at: link)
        let safe = try fixture("Safe.tar")
        let reader = try ArchiveReader(safe)
        XCTAssertTrue(reader.isCurrent())
        try Data("changed".utf8).write(to: safe, options: .atomic)
        XCTAssertFalse(reader.isCurrent())
        XCTAssertThrowsError(try reader.extract([], to: output))
        XCTAssertEqual(try Files.list(output, hidden: true).count, 0)
        XCTAssertThrowsError(try ArchiveReader(safe))
    }

    func testQuarantineSurvivesExtraction() throws {
        let archive = try Files.compress([folder])
        let key = "com.apple.quarantine"
        let marker = Data("0081;6742A800;ExplorerTests;".utf8)
        let status = marker.withUnsafeBytes { setxattr(archive.path, key, $0.baseAddress, $0.count, 0, 0) }
        if status != 0 { throw XCTSkip("This volume does not support quarantine.") }
        let files = try ArchiveReader(archive).extract([], to: output)
        let directory = try XCTUnwrap(files.first)
        for url in [directory, directory.appendingPathComponent("Café 🍎.txt")] {
            var data = Data(count: 256)
            let count = data.withUnsafeMutableBytes { getxattr(url.path, key, $0.baseAddress, $0.count, 0, 0) }
            XCTAssertEqual(data.prefix(max(count, 0)), marker)
        }
    }

    func testDamagedZipPayloadDoesNotPublishPartialOutput() throws {
        let archive = root.appendingPathComponent("Damaged.zip")
        let payload = Data("Original contents".utf8)
        let document = root.appendingPathComponent("Document.txt")
        try payload.write(to: document)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = root
        zip.arguments = ["-0q", archive.path, document.lastPathComponent]
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
        var bytes = try Data(contentsOf: archive)
        let range = try XCTUnwrap(bytes.range(of: payload))
        bytes[range.lowerBound] ^= 1
        try bytes.write(to: archive)
        let reader = try ArchiveReader(archive)
        XCTAssertThrowsError(try reader.extract([], to: output))
        XCTAssertEqual(try Files.list(output, hidden: true).count, 0)
    }

    func testPartialExtractionIdentifiesPublishedOutputsForUndo() throws {
        let first = "First.txt"
        // The original fits, but adding a conflict suffix exceeds NAME_MAX.
        let long = String(repeating: "x", count: Int(NAME_MAX))
        _ = try Files.createFile(in: root, name: first)
        _ = try Files.createFile(in: root, name: long)
        let existing = try Files.createFile(in: output, name: long)
        try text.write(to: existing)
        let archive = try fixture("Conflict.tar", inputs: [first, long])
        let reader = try ArchiveReader(archive)
        XCTAssertThrowsError(try reader.extract([first, long], to: output)) { error in
            XCTAssertEqual((error as? ArchivePartialExtraction)?.outputs.map(\.lastPathComponent), [first])
        }
        XCTAssertEqual(try Data(contentsOf: existing), text)
        XCTAssertEqual(Set(try Files.list(output, hidden: true).map(\.name)), [first, long])
    }
}
