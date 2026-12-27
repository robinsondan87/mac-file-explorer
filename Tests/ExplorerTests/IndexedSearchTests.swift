import Foundation
import XCTest
@testable import Explorer

final class IndexedSearchTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".noindex", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func search(_ term: String, in folder: URL? = nil, hidden: Bool = false) throws -> [URL] {
        try IndexedSearch.run(folder ?? root, query: term, hidden: hidden, limit: 100,
                              progress: { _ in }, cancelled: { false }).map(\.url)
    }

    func testFiltersAndGlobsOnANonIndexedVolume() throws {
        let folder = try Files.createFolder(in: root, name: "Reports")
        let note = try Files.createFile(in: folder, name: "Café 2.MD")
        let longer = try Files.createFile(in: folder, name: "Cafe 20.md")
        let backup = try Files.createFile(in: root, name: "Café 2.md.bak")
        XCTAssertEqual(Set(try search("cafe")), [note, longer, backup])
        XCTAssertEqual(try search("Name: \"cafe ?.md\""), [note])
        XCTAssertEqual(Set(try search("ext:.md")), [note, longer])
        XCTAssertEqual(Set(try search("ext:*.MD")), [note, longer])
        XCTAssertEqual(try search("*.md.bak"), [backup])
        XCTAssertTrue(try search("ext:").isEmpty)
        XCTAssertTrue(try search("name:  ").isEmpty)
        XCTAssertTrue(try search("*\\").isEmpty)
    }

    func testContentFallbackOnlyExaminesLocalTextInScope() throws {
        let folder = try Files.createFolder(in: root, name: "Search")
        let hidden = try Files.createFolder(in: folder, name: ".hidden")
        let app = try Files.createFolder(in: folder, name: "Editor.app")
        func note(in parent: URL) throws -> URL {
            let url = try Files.createFile(in: parent, name: "Notes.txt")
            try Data("Late lunch at Café Central".utf8).write(to: url)
            return url
        }
        let file = try note(in: folder)
        let secret = try note(in: hidden)
        _ = try note(in: app)
        let outside = try note(in: root)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("Shortcut.txt"), withDestinationURL: outside)
        XCTAssertEqual(try search("content:\"cafe central\"", in: folder), [file])
        XCTAssertEqual(Set(try search("CONTENT: cafe", in: folder, hidden: true)), [file, secret])
        XCTAssertTrue(try search("name:cafe", in: folder).isEmpty)
    }

    func testLinkedRootUsesTheBrowsedPath() throws {
        let folder = try Files.createFolder(in: root, name: "Real")
        _ = try Files.createFile(in: folder, name: "Example.txt")
        let link = root.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        XCTAssertEqual(try search("example", in: link), [link.appendingPathComponent("Example.txt")])
    }

    func testLimitProgressAndCancellation() throws {
        for n in 1...20 { _ = try Files.createFile(in: root, name: "Document \(n).txt") }
        var stages: [IndexedSearch.Stage] = []
        var counts: [Int] = []
        let results = try IndexedSearch.run(root, query: "ext:txt", hidden: false, limit: 7,
            status: { stages.append($0) }, progress: { counts.append($0.count) }, cancelled: { false })
        XCTAssertEqual(stages.first, .spotlight)
        XCTAssertEqual(stages.last, .fallback)
        XCTAssertEqual(Set(results.map(\.url)).count, 7)
        XCTAssertFalse(counts.isEmpty)
        XCTAssertTrue(counts.allSatisfy { (1...7).contains($0) })
        var stop = false
        let partial = try IndexedSearch.run(root, query: "*.txt", hidden: false, limit: 20,
            progress: { _ in stop = true }, cancelled: { stop })
        XCTAssertEqual(partial.count, 1)
        let cancelled = try IndexedSearch.run(root, query: "Document", hidden: false, limit: 10,
            progress: { _ in XCTFail("Unexpected results after cancelling") }, cancelled: { true })
        XCTAssertTrue(cancelled.isEmpty)
    }
}
