import Foundation
import XCTest
@testable import Explorer

final class ArchiveFormatTests: XCTestCase {
    private var root: URL!
    private var output: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        output = try Files.createFolder(in: root, name: "Results")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    // Hand-built, single-file RAR4 and RAR5 archives. Both store the same
    // short text under Notes/Hello.txt with valid header and data checksums.
    private let rar4 = "UmFyIRoHAM+QcwAADQAAAAAAAAD4+3QAgC8AFQAAABUAAAAC8N1IqkA4s1gUMA8AIAAAAE5vdGVzXEhlbGxvLnR4dEhlbGxvIGZyb20gRXhwbG9yZXIhCsQ9ewBABwA="
    private let rar5 = "UmFyIRoHAQDFGjMyAwEAAAv4oYMgAgIVBhUgAPFTZfDdSKoAAA9Ob3Rlcy9IZWxsby50eHRIZWxsbyBmcm9tIEV4cGxvcmVyIQodd1ZRAwUEAA=="
    private let payload = Data("Hello from Explorer!\n".utf8)

    func testRAR4AndRAR5BrowsePreviewSearchAndExtract() throws {
        for fixture in [rar4, rar5] {
            let source = root.appendingPathComponent(UUID().uuidString + ".RAR")
            try XCTUnwrap(Data(base64Encoded: fixture)).write(to: source)
            XCTAssertTrue(ArchiveReader.supports(source))
            let root = ArchiveLocation(source: source)
            XCTAssertEqual(try root.items(hidden: false).map(\.name), ["Notes"])
            let address = try XCTUnwrap(ArchiveLocation.resolve(source.path + "/Notes")?.archive)
            let file = try XCTUnwrap(address.items(hidden: false).first)
            XCTAssertEqual(file.name, "Hello.txt")
            XCTAssertEqual(file.size, Int64(payload.count))
            XCTAssertEqual(try root.items(hidden: false, query: "ext:txt size:>20B datemodified:>2020-01-01"), [file])
            XCTAssertEqual(try root.items(hidden: false, query: "size:>21B"), [])
            XCTAssertEqual(try root.items(hidden: false, query: "content:Explorer"), [])
            let preview = try ArchivePreview(XCTUnwrap(file.url.archive))
            try withExtendedLifetime(preview) { XCTAssertEqual(try Data(contentsOf: preview.file), payload) }
            let extracted = try XCTUnwrap(root.reader().extract(["Notes/Hello.txt"], to: output).first)
            XCTAssertEqual(try Data(contentsOf: extracted), payload)
        }
    }

    func testUnsafeRarPathAndCorruptPayloadProduceNoOutput() throws {
        let source = root.appendingPathComponent("Unsafe.rar")
        let escaping = "UmFyIRoHAQDFGjMyAwEAAMdyd/0dAgIVBhUgAPFTZfDdSKoAAAwuLi9IZWxsby50eHRIZWxsbyBmcm9tIEV4cGxvcmVyIQodd1ZRAwUEAA=="
        try XCTUnwrap(Data(base64Encoded: escaping)).write(to: source)
        XCTAssertThrowsError(try ArchiveReader(source))
        for fixture in [rar4, rar5] {
            var data = try XCTUnwrap(Data(base64Encoded: fixture))
            let range = try XCTUnwrap(data.range(of: payload))
            data[range.lowerBound] ^= 1
            try data.write(to: source)
            XCTAssertThrowsError(try ArchiveReader(source).extract([], to: output))
        }
        XCTAssertTrue(try Files.list(output, hidden: true).isEmpty)
    }

    func testAllCreationFormatsRoundTripIncludingUnusualNamesAndEmptyFolders() throws {
        let folder = try Files.createFolder(in: root, name: "-Photos")
        let empty = try Files.createFolder(in: folder, name: "Empty")
        let photo = try Files.createFile(in: folder, name: "Café 🍎.txt")
        try payload.write(to: photo)
        let hidden = try Files.createFile(in: folder, name: ".hidden")
        let literal = try Files.createFile(in: root, name: "@Archive.txt")
        try payload.write(to: literal)
        for format in ArchiveFormat.allCases {
            let archive = try ArchiveCreator.create([folder, literal], format: format)
            XCTAssertEqual(archive.lastPathComponent, "Archive." + format.rawValue.lowercased())
            XCTAssertTrue(ArchiveReader.supports(archive))
            let reader = try ArchiveReader(archive)
            XCTAssertEqual(reader.members.count, 5, format.rawValue)
            let destination = try Files.createFolder(in: output, name: format.rawValue)
            let copied = try reader.extract([], to: destination)
            let album = try XCTUnwrap(copied.first { $0.lastPathComponent == folder.lastPathComponent })
            XCTAssertEqual(try Data(contentsOf: album.appendingPathComponent(photo.lastPathComponent)), payload)
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(literal.lastPathComponent)), payload)
            XCTAssertEqual(try Files.list(album, hidden: true).count, 3)
            XCTAssertTrue(FileManager.default.fileExists(atPath: album.appendingPathComponent(hidden.lastPathComponent).path))
            XCTAssertTrue(try Files.list(album.appendingPathComponent(empty.lastPathComponent), hidden: true).isEmpty)
        }
    }

    func testDuplicateMultipartArchiveKeepsBothAndRejectsLinksWithoutStagingResidue() throws {
        let file = try Files.createFile(in: root, name: "Ticket.txt")
        try payload.write(to: file)
        let previous = try Files.createFile(in: root, name: "Ticket.tar.gz")
        try payload.write(to: previous)
        let archive = try ArchiveCreator.create([file], format: .tarGzip)
        XCTAssertEqual(archive.lastPathComponent, "Ticket (2).tar.gz")
        XCTAssertEqual(try Data(contentsOf: previous), payload)
        XCTAssertTrue(ArchiveReader.supports(archive))
        let link = output.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let before = Set(try Files.list(root, hidden: true).map(\.name))
        XCTAssertThrowsError(try ArchiveCreator.create([output], format: .sevenZip))
        XCTAssertThrowsError(try ArchiveCreator.create([link, file], format: .tar))
        XCTAssertThrowsError(try ArchiveCreator.create([], format: .tarXZ))
        XCTAssertEqual(Set(try Files.list(root, hidden: true).map(\.name)), before)
    }
}
