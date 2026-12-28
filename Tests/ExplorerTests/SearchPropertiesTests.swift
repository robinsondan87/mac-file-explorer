import AppKit
import XCTest
@testable import Explorer

final class SearchPropertiesTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".noindex", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testNestedTotalsSkipLinkTargetsAndAvoidDoubleCounting() throws {
        let folder = try Files.createFolder(in: root, name: "Reports")
        let sub = try Files.createFolder(in: folder, name: "Hidden contents")
        let note = try Files.createFile(in: sub, name: ".hidden.txt")
        try Data(count: 1_275).write(to: note)
        let sibling = try Files.createFile(in: root, name: "Other.txt")
        try Data(count: 111).write(to: sibling)
        let link = folder.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../Other.txt")
        let totals = PropertyTotals.measure([folder, note, sub, sibling, note], cancelled: { false })
        XCTAssertEqual(totals.bytes, 1_275 + 111 + Int64("../Other.txt".utf8.count))
        XCTAssertEqual(totals.files, 3)
        XCTAssertEqual(totals.folders, 1)
        XCTAssertEqual(totals.skipped, 0)
        XCTAssertEqual(PropertyTotals.measure([folder], cancelled: { true }).bytes, 0)
        XCTAssertEqual(PropertyTotals.measure([root.appendingPathComponent("missing")], cancelled: { false }).skipped, 1)
    }

    func testSelectionAndPermissions() throws {
        let a = try Files.createFile(in: root, name: "A.txt")
        let b = try Files.createFile(in: root, name: "B.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: a.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: b.path)
        let files = try [a, b].map(Files.item)
        let first = SelectionProperties.summary([files[0]], cancelled: { false })
        XCTAssertTrue(first.permissions.contains { $0.0 == "POSIX mode" && $0.1 == "0640" })
        XCTAssertTrue(first.details.contains { $0.0 == "Path" && $0.1 == a.path })
        let both = SelectionProperties.summary(files, cancelled: { false })
        XCTAssertTrue(both.general.contains { $0.0 == "Selection" && $0.1 == "2 items" })
        XCTAssertTrue(both.permissions.contains { $0.0 == "POSIX mode" && $0.1 == "Mixed" })
    }
}
