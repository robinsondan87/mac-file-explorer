import Foundation
import XCTest
@testable import Explorer

final class AddressBarTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        for name in ["Folder 10", "Folder 2", ".config", "Tools.app"] {
            _ = try Files.createFolder(in: root, name: name)
        }
        _ = try Files.createFile(in: root, name: "Folder.txt")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testSiblingMenusShowFoldersDrivesAndVirtualLocations() throws {
        let folder = root.appendingPathComponent("Folder 2", isDirectory: true)
        let items = try AddressBar.siblings(of: folder, hidden: false)
        XCTAssertEqual(items.map(\.lastPathComponent), ["Folder 2", "Folder 10"])
        XCTAssertTrue(try AddressBar.siblings(of: folder, hidden: true).contains { $0.lastPathComponent == ".config" })
        XCTAssertTrue(try AddressBar.siblings(of: Locations.root, hidden: false).contains(Locations.root))
        XCTAssertTrue(try AddressBar.siblings(of: Locations.home, hidden: false).contains(Locations.computer))
    }

    func testPathCompletionPreservesPrefixAndPrioritizesFolders() throws {
        let matches = try AddressBar.completions("FoL", relativeTo: root, hidden: false)
        XCTAssertEqual(matches, ["Folder 2/", "Folder 10/", "Folder.txt"])
        let folder = root.appendingPathComponent("Folder 2", isDirectory: true)
        XCTAssertEqual(try AddressBar.completions("../folder 1", relativeTo: folder, hidden: false), ["../Folder 10/"])
        XCTAssertEqual(try AddressBar.completions("\"./Folder 2\"", relativeTo: root, hidden: false), ["./Folder 2/"])
        XCTAssertEqual(try AddressBar.completions("~", relativeTo: root, hidden: false), ["~/"])
        XCTAssertEqual(try AddressBar.completions("Tools", relativeTo: root, hidden: false), ["Tools.app"])
        XCTAssertTrue(try AddressBar.completions("missing", relativeTo: root, hidden: false).isEmpty)
    }

    func testAbsolutePathsEncodedURLsAndExplicitlyTypedHiddenNames() throws {
        let prefix = root.path + "/Folder 2/"
        XCTAssertEqual(try AddressBar.completions(prefix + ".c", relativeTo: root, hidden: false), [])
        let file = root.appendingPathComponent("Folder 2", isDirectory: true)
        _ = try Files.createFile(in: file, name: ".config")
        _ = try Files.createFile(in: file, name: "Report #2.md")
        XCTAssertEqual(try AddressBar.completions(file.absoluteString + "Re", relativeTo: root, hidden: false),
                       [prefix + "Report #2.md"])
        XCTAssertEqual(try AddressBar.completions(prefix, relativeTo: root, hidden: false), [prefix + "Report #2.md"])
        XCTAssertEqual(try AddressBar.completions(prefix + ".c", relativeTo: root, hidden: false), [prefix + ".config"])
    }
}
