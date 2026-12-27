import Foundation
import XCTest
@testable import Explorer

final class CompareTests: XCTestCase {
    private let manager = FileManager.default
    private var root: URL!
    private var left: URL!
    private var right: URL!

    override func setUpWithError() throws {
        root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        left = try Files.createFolder(in: root, name: "Left")
        right = try Files.createFolder(in: root, name: "Right")
    }

    override func tearDownWithError() throws {
        try manager.removeItem(at: root)
    }

    @discardableResult
    private func write(_ folder: URL, _ name: String, _ value: String, date: TimeInterval = 1_600_000_000) throws -> URL {
        let url = try Files.createFile(in: folder, name: name)
        try Data(value.utf8).write(to: url)
        try manager.setAttributes([.modificationDate: Date(timeIntervalSince1970: date)], ofItemAtPath: url.path)
        return url
    }

    private func apply(_ requests: [TransferRequest]) -> TransferResult {
        TransferEngine(resolve: { _ in
            XCTFail("Missing or stale items should never prompt to overwrite")
            return .init(choice: .cancel)
        }).run(requests)
    }

    func testNestedMissingCopiesBothWaysAndDoesNotDeleteAnything() throws {
        let a = try Files.createFolder(in: left, name: "Common")
        let b = try Files.createFolder(in: right, name: "Common")
        let extra = try Files.createFolder(in: a, name: "Extra")
        _ = try Files.createFolder(in: extra, name: "Empty")
        let hidden = try write(extra, ".hidden", "hidden")
        let leftFile = try write(a, "Left file", "left")
        let rightFile = try write(b, "Right file", "right")
        try write(b, "Unticked", "keep on right")
        let preview = try FolderComparison.scan(left, right)
        XCTAssertEqual(preview.differences.map(\.path),
                       ["Common/Extra", "Common/Left file", "Common/Right file", "Common/Unticked"])
        let selected = preview.differences.filter { $0.path != "Common/Unticked" }
        let requests = selected.compactMap { $0.request(.missing) }
        XCTAssertTrue(requests.allSatisfy { !$0.move })
        let result = apply(requests)
        XCTAssertTrue(result.errors.isEmpty, "\(result.errors)")
        XCTAssertEqual(result.changes.count, 3)
        XCTAssertEqual(try String(contentsOf: hidden), "hidden")
        XCTAssertEqual(try String(contentsOf: leftFile), "left")
        XCTAssertEqual(try String(contentsOf: rightFile), "right")
        XCTAssertEqual(try String(contentsOf: b.appendingPathComponent("Extra/.hidden")), "hidden")
        XCTAssertTrue(manager.fileExists(atPath: b.appendingPathComponent("Extra/Empty").path))
        let after = try FolderComparison.scan(left, right)
        XCTAssertEqual(after.matching, 3)
        XCTAssertEqual(after.differences.map(\.path), ["Common/Unticked"])
    }

    func testBytesDecideEqualityEvenWhenSizeAndDatesAgree() throws {
        try write(left, "Same", "same contents")
        try write(right, "Same", "same contents", date: 1_700_000_000)
        let prefix = String(repeating: "a", count: 1_200_000)
        try write(left, "Different", prefix + "a")
        try write(right, "Different", prefix + "b")
        let preview = try FolderComparison.scan(left, right)
        XCTAssertEqual(preview.matching, 1)
        let row = try XCTUnwrap(preview.differences.first)
        XCTAssertEqual(row.path, "Different")
        XCTAssertEqual(row.status, .changed)
        XCTAssertNil(row.request(.missing))
        XCTAssertNil(row.request(.newer))
        XCTAssertEqual(row.action(.left), .copyLeft)
        XCTAssertEqual(row.action(.right), .copyRight)
        var prompts = 0
        let job = TransferEngine(resolve: { conflict in
            prompts += 1
            XCTAssertEqual(conflict.kind, .files)
            return .init(choice: .skip)
        })
        let result = job.run([try XCTUnwrap(row.request(.right))])
        XCTAssertEqual(prompts, 1)
        XCTAssertTrue(result.changes.isEmpty)
    }

    func testDirectionAndNewerOnlyChooseTheIntendedSources() throws {
        let newer: TimeInterval = 1_700_000_000
        let a = try write(left, "A", "new", date: newer)
        try write(right, "A", "old")
        try write(left, "B", "old")
        let b = try write(right, "B", "new", date: newer)
        let c = try write(left, "C", "left")
        let d = try write(right, "D", "right")
        let rows = try FolderComparison.scan(left, right).differences
        XCTAssertEqual(rows.map(\.status), [.leftNewer, .rightNewer, .leftOnly, .rightOnly])
        XCTAssertEqual(rows.compactMap { $0.request(.newer)?.source.path }, [a, b, c, d].map(\.path))
        XCTAssertEqual(rows.compactMap { $0.request(.missing)?.source.path }, [c, d].map(\.path))
        XCTAssertEqual(rows.compactMap { $0.request(.right)?.source.lastPathComponent }, ["A", "B", "C"])
        XCTAssertEqual(rows.compactMap { $0.request(.left)?.source.lastPathComponent }, ["A", "B", "D"])
    }

    func testUnsafeEntriesAndConflictsNeverBecomeRequests() throws {
        let outside = try Files.createFolder(in: root, name: "Outside")
        try write(outside, "Private", "outside")
        let missing = try Files.createFolder(in: left, name: "Missing")
        try manager.createSymbolicLink(at: missing.appendingPathComponent("Nested link"), withDestinationURL: outside)
        try manager.createSymbolicLink(at: right.appendingPathComponent("Link"), withDestinationURL: outside)
        try write(left, "Case", "a")
        try write(right, "case", "b")
        _ = try Files.createFolder(in: left, name: "Conflict")
        try write(right, "Conflict", "file")
        let rows = try FolderComparison.scan(left, right).differences
        XCTAssertEqual(rows.count, 4)
        XCTAssertTrue(rows.allSatisfy { $0.status == .excluded })
        for mode in CompareDirection.allCases { XCTAssertTrue(rows.compactMap { $0.request(mode) }.isEmpty) }
    }

    func testRejectsSameNestedAndLinkedRoots() throws {
        let link = root.appendingPathComponent("Alias")
        try manager.createSymbolicLink(at: link, withDestinationURL: right)
        XCTAssertThrowsError(try FolderComparison.scan(left, left))
        XCTAssertThrowsError(try FolderComparison.scan(root, right))
        XCTAssertThrowsError(try FolderComparison.scan(left, root))
        XCTAssertThrowsError(try FolderComparison.scan(link, left))
    }

    func testAddedDestinationAndChangedTreeRequireNewPreview() throws {
        let subfolder = try Files.createFolder(in: left, name: "Tree")
        let note = try write(subfolder, "Note", "old")
        try write(left, "Other", "left")
        let requests = try FolderComparison.scan(left, right).differences.compactMap { $0.request(.missing) }
        try Data("changed".utf8).write(to: note)
        let existing = try write(right, "Other", "outside change")
        let result = apply(requests)
        XCTAssertEqual(result.errors.count, 2)
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertEqual(try String(contentsOf: existing), "outside change")
        XCTAssertFalse(manager.fileExists(atPath: right.appendingPathComponent("Tree").path))
    }

    func testReplacedAncestorCannotRedirectCopyThroughSymlink() throws {
        let source = try Files.createFolder(in: left, name: "Shared")
        let target = try Files.createFolder(in: right, name: "Shared")
        let outside = try Files.createFolder(in: root, name: "Other")
        try write(source, "Draft", "new")
        let requests = try FolderComparison.scan(left, right).differences.compactMap { $0.request(.missing) }
        _ = try Files.rename(target, to: "Former")
        try manager.createSymbolicLink(at: target, withDestinationURL: outside)
        let result = apply(requests)
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertTrue(try manager.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    func testDestinationChangedWhileWaitingForEarlierConflictIsKept() throws {
        try write(left, "A", "new")
        try write(right, "A", "old")
        try write(left, "B", "new")
        let next = try write(right, "B", "old")
        let requests = try FolderComparison.scan(left, right).differences.compactMap { $0.request(.right) }
        var prompts = 0
        let job = TransferEngine(resolve: { _ in
            prompts += 1
            try? Data("third party".utf8).write(to: next)
            return .init(choice: .skip)
        })
        let result = job.run(requests)
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertEqual(try String(contentsOf: next), "third party")
    }

    func testCancelledScanStopsWithoutWriting() throws {
        try write(left, "File", "left")
        XCTAssertThrowsError(try FolderComparison.scan(left, right, cancelled: { true })) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertTrue(try manager.contentsOfDirectory(atPath: right.path).isEmpty)
    }
}
