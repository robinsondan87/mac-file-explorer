import AppKit
import XCTest
@testable import Explorer

final class DropPolicyTests: XCTestCase {
    @MainActor
    func testCrossVolumeDragsAndOptionCopyNeverBecomeMoves() {
        let both: NSDragOperation = [.copy, .move]
        XCTAssertEqual(DropPolicy.preferredOperation(sameVolume: true, allowed: both, copy: false), .move)
        XCTAssertEqual(DropPolicy.preferredOperation(sameVolume: false, allowed: both, copy: false), .copy)
        XCTAssertEqual(DropPolicy.preferredOperation(sameVolume: true, allowed: .copy, copy: false), .copy)
        XCTAssertEqual(DropPolicy.preferredOperation(sameVolume: true, allowed: both, copy: true), .copy)
        XCTAssertEqual(DropPolicy.preferredOperation(sameVolume: true, allowed: .move, copy: true), [])
        XCTAssertEqual(DropPolicy.preferredOperation(sameVolume: false, allowed: .move, copy: false), [])
    }

    @MainActor
    func testRejectsWholeBatchOnSelfDropOrInvalidDestination() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let source = try Files.createFile(in: root, name: "A.txt")
        let target = try Files.createFolder(in: root, name: "Target")
        let child = try Files.createFolder(in: target, name: "Child")
        let alias = root.appendingPathComponent("Shortcut")
        try manager.createSymbolicLink(at: alias, withDestinationURL: child)
        func operation(_ urls: [URL], _ folder: URL, copy: Bool = false) -> NSDragOperation {
            DropPolicy.operation(urls, to: folder, allowed: [.copy, .move], copy: copy)
        }
        XCTAssertEqual(operation([source], target), .move)
        XCTAssertEqual(operation([source], alias), .move)
        XCTAssertEqual(operation([source], target, copy: true), .copy)
        XCTAssertEqual(operation([source], root), [])
        XCTAssertEqual(operation([source], root, copy: true), .copy)
        XCTAssertEqual(operation([source, target], target), [])
        XCTAssertEqual(operation([source, target], child, copy: true), [])
        XCTAssertEqual(operation([source, target], alias), [])
        XCTAssertEqual(operation([source], Locations.home), [])
        XCTAssertEqual(operation([target], source), [])
        XCTAssertEqual(operation([], target), [])
        try manager.removeItem(at: source)
        XCTAssertEqual(operation([source], target), [])
    }
}
