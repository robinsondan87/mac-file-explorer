import XCTest
@testable import Explorer

final class SearchAttributesTests: XCTestCase {
    func testFilterOnlyAndContentOnDisk() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".noindex")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let text = root.appendingPathComponent("Field notes.TXT")
        try Data("Contents from a green room".utf8).write(to: text)
        let larger = root.appendingPathComponent("Field photos.JPG")
        try Data(count: 1_536).write(to: larger)
        let big = root.appendingPathComponent("Data.bin")
        _ = FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 104_857_601)
        try handle.close()
        func find(_ query: String, _ limit: Int = 25) throws -> Set<String> {
            Set(try IndexedSearch.run(root, query: query, hidden: false, limit: limit,
                                   progress: { _ in }, cancelled: { false }).map(\.name))
        }
        XCTAssertEqual(try find("size:>100MB"), ["Data.bin"])
        XCTAssertEqual(try find("name:Field size:>=1.5 kb size:<2MB"), ["Field photos.JPG"])
        XCTAssertEqual(try find("ext:txt size:<1KB datemodified:this week", 1), ["Field notes.TXT"])
        XCTAssertEqual(try find("content:\"green room\" size:>0"), ["Field notes.TXT"])
        XCTAssertEqual(try find("ext:jpg ext:txt modified:today"), ["Field photos.JPG","Field notes.TXT"])
        XCTAssertTrue(try find("size:>2GB").isEmpty)
        XCTAssertTrue(try find("datemodified:last year").isEmpty)
        XCTAssertTrue(try find("datemodified:2025-02-30").isEmpty)
    }

    func testLocalWeekAndMidnightBoundaries() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 30, hour: 1)))
        let today = calendar.startOfDay(for: now)
        func match(_ query: String, _ date: Date) throws -> Bool {
            let filter = try XCTUnwrap(SearchAttributes(query, now: now, calendar: calendar))
            return filter.matches(FileItem(url: URL(fileURLWithPath: "/file"), name: "file", isFolder: false,
                                          isHidden: false, size: 1, modified: date, kind: "File", isLink: false))
        }
        XCTAssertTrue(try match("datemodified:this week", today))
        XCTAssertFalse(try match("datemodified:this week", today.addingTimeInterval(-1)))
        XCTAssertTrue(try match("datemodified:last week", today.addingTimeInterval(-1)))
        XCTAssertTrue(try match("datemodified:yesterday", today.addingTimeInterval(-23*3600)))
        XCTAssertFalse(try match("datemodified:yesterday", today.addingTimeInterval(-23*3600-1)))
        XCTAssertTrue(try match("datemodified:>=2026-03-30", today))
        XCTAssertFalse(try match("datemodified:>2026-03-30", now))
        XCTAssertNil(SearchFilter("size:1.2.3MB"))
        XCTAssertNil(SearchFilter("size:99999999999999TB"))
        XCTAssertEqual(SearchFilter("name:\"review size:20MB\"")?.term, "review size:20MB")
    }
}
