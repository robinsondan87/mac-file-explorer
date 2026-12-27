import AppKit
import XCTest
@testable import Explorer

final class TrashStoreTests: XCTestCase {
    private var suiteID: String!
    private var defaults: UserDefaults!
    private var root: URL!
    private var source: URL!
    private var alternate: URL!
    private var bin: URL!
    private var store: TrashStore!
    private let notifications = NotificationCenter()
    private let manager = FileManager.default

    override func setUpWithError() throws {
        suiteID = UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteID))
        root = manager.temporaryDirectory.appendingPathComponent(suiteID, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        source = try Files.createFolder(in: root, name: "Source")
        alternate = try Files.createFolder(in: root, name: "Alternate")
        bin = try Files.createFolder(in: root, name: "Mock Trash")
        store = TrashStore(defaults: defaults, notifications: notifications)
        store.observe()
    }

    override func tearDownWithError() throws {
        store.flush()
        store = nil
        defaults.removePersistentDomain(forName: suiteID)
        try manager.removeItem(at: root)
    }

    private func discard(_ url: URL, as name: String) throws -> URL {
        let destination = bin.appendingPathComponent(name, isDirectory: url.hasDirectoryPath)
        try Files.moveExclusive(url, to: destination)
        notifications.post(name: .init("Explorer.didTrash"), object: nil,
                           userInfo: ["from": url, "to": destination])
        return destination
    }

    func testRestoreUsesOriginalNameAfterRelaunchAndRefusesOverwrites() throws {
        let doc = try Files.createFile(in: source, name: "Report #2.txt")
        try Data("discarded version".utf8).write(to: doc)
        let moved = try discard(doc, as: "Report #2 14.32.txt")
        store.flush()
        store = TrashStore(defaults: defaults, notifications: notifications)
        let record = try XCTUnwrap(store.inventory(in: [bin]).items.first)
        XCTAssertEqual(record.name, doc.lastPathComponent)
        XCTAssertNotNil(record.deleted)
        XCTAssertEqual(record.size, 17)
        try Data("newer".utf8).write(to: doc)
        XCTAssertThrowsError(try store.restore(record))
        XCTAssertEqual(try String(contentsOf: doc), "newer")
        XCTAssertEqual(try String(contentsOf: moved), "discarded version")
        let restored = try store.restore(record, to: alternate)
        XCTAssertEqual(restored.lastPathComponent, doc.lastPathComponent)
        XCTAssertEqual(try String(contentsOf: restored), "discarded version")
        XCTAssertTrue(store.inventory(in: [bin]).items.isEmpty)
        store.flush()
        XCTAssertTrue(TrashStore(defaults: defaults).inventory(in: [bin]).items.isEmpty)
    }

    func testUnknownItemsNeedAlternateFolderAndHiddenMetadataIsExcluded() throws {
        _ = try Files.createFile(in: bin, name: ".DS_Store")
        _ = try Files.createFile(in: bin, name: ".localized")
        let folder = try Files.createFolder(in: bin, name: "Untitled")
        let original = try Files.createFile(in: folder, name: "Contents.txt")
        let visible = store.inventory(in: [bin]).items
        XCTAssertEqual(visible.count, 1)
        let item = try XCTUnwrap(visible.first)
        XCTAssertTrue(item.folder)
        XCTAssertNil(item.original)
        XCTAssertThrowsError(try store.restore(item))
        XCTAssertThrowsError(try store.restore(item, to: bin))
        XCTAssertThrowsError(try store.restore(item, to: folder))
        let restored = try store.restore(item, to: alternate)
        XCTAssertTrue(manager.fileExists(atPath: restored.appendingPathComponent(original.lastPathComponent).path))
    }

    func testReplacementAtSameTrashPathCannotInheritOriginalLocation() throws {
        let file = try Files.createFile(in: source, name: "Source.txt")
        let moved = try discard(file, as: "Source-duplicate.txt")
        let stale = try XCTUnwrap(store.inventory(in: [bin]).items.first)
        try Files.moveExclusive(moved, to: alternate.appendingPathComponent("Old.txt"))
        try Data("different".utf8).write(to: moved)
        XCTAssertThrowsError(try store.restore(stale))
        XCTAssertThrowsError(try store.restore(stale, to: alternate))
        XCTAssertFalse(manager.fileExists(atPath: file.path))
        let replacement = try XCTUnwrap(store.inventory(in: [bin]).items.first)
        XCTAssertNil(replacement.original)
        XCTAssertThrowsError(try store.restore(replacement))
        XCTAssertEqual(try String(contentsOf: moved), "different")
    }

    func testReplacedParentFolderRequiresExplicitChoice() throws {
        let file = try Files.createFile(in: source, name: "Source.txt")
        _ = try discard(file, as: "Source.txt")
        let record = try XCTUnwrap(store.inventory(in: [bin]).items.first)
        _ = try Files.rename(source, to: "Old Source")
        _ = try Files.createFolder(in: root, name: "Source")
        XCTAssertThrowsError(try store.restore(record))
        XCTAssertFalse(manager.fileExists(atPath: file.path))
        XCTAssertEqual(try store.restore(record, to: alternate).lastPathComponent, "Source.txt")
    }

    func testOfflineTrashRetainsMappingUntilVolumeReturns() throws {
        let file = try Files.createFile(in: source, name: "Return.txt")
        _ = try discard(file, as: "Return-renamed.txt")
        let offline = try Files.rename(bin, to: "Disconnected")
        XCTAssertTrue(store.inventory(in: [bin]).items.isEmpty)
        store.flush()
        let relaunched = TrashStore(defaults: defaults, notifications: notifications)
        try Files.moveExclusive(offline, to: bin)
        let record = try XCTUnwrap(relaunched.inventory(in: [bin]).items.first)
        XCTAssertEqual(record.original?.path, file.path)
        XCTAssertEqual(try relaunched.restore(record).path, file.path)
    }

    func testAlternateRootPathDoesNotDuplicateEntriesOrLoseMapping() throws {
        let alias = root.appendingPathComponent("Other route", isDirectory: true)
        try manager.createSymbolicLink(at: alias, withDestinationURL: bin)
        let file = try Files.createFile(in: source, name: "Report.txt")
        let moved = alias.appendingPathComponent("Report-duplicate.txt")
        try Files.moveExclusive(file, to: moved)
        notifications.post(name: .init("Explorer.didTrash"), object: nil,
                           userInfo: ["from": file, "to": moved])
        let records = store.inventory(in: [bin]).items
        XCTAssertEqual(records.count, 1)
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.name, file.lastPathComponent)
        XCTAssertEqual(try store.restore(record).path, file.path)
    }

    func testActualTrashEventRestrictedListingRestoreAndUndoReplay() throws {
        let observed = TrashStore(defaults: defaults)
        observed.observe()
        observed.observe()
        let file = try Files.createFile(in: source, name: UUID().uuidString + ".txt")
        try Data("temporary".utf8).write(to: file)
        var current = try Files.trash(file)
        defer {
            if !manager.fileExists(atPath: file.path) { try? Files.moveExclusive(current, to: file) }
            observed.flush()
        }
        let folder = current.deletingLastPathComponent()
        // Simulate directory enumeration denial. Do not enumerate any other
        // items in the Mac's real Trash, even if this process has permission.
        let denied: (URL) throws -> [URL] = { _ in throw CocoaError(.fileReadNoPermission) }
        let result = observed.inventory(in: [folder], list: denied)
        XCTAssertTrue(result.limited)
        let tracked = try XCTUnwrap(result.items.first { $0.url.path == current.path })
        XCTAssertEqual(tracked.original?.path, file.path)
        let restored = try observed.restore(tracked)
        XCTAssertEqual(restored.path, file.path)
        XCTAssertEqual(try String(contentsOf: file), "temporary")
        let undo = try XCTUnwrap(RestorePoint.created(restored))
        current = try undo.restore()
        let redo = try XCTUnwrap(undo.inverse(at: current))
        let trashedAgain = observed.inventory(in: [current.deletingLastPathComponent()], list: denied)
        XCTAssertEqual(trashedAgain.items.first?.original?.path, file.path)
        XCTAssertEqual(try redo.restore().path, file.path)
        XCTAssertEqual(try String(contentsOf: file), "temporary")
        XCTAssertTrue(observed.inventory(in: [current.deletingLastPathComponent()], list: denied).items.isEmpty)
    }
}
