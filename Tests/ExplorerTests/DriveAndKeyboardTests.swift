import AppKit
import XCTest
@testable import Explorer

final class DriveAndKeyboardTests: XCTestCase {
    func testServerAndShareNames() throws {
        XCTAssertEqual(ShareDiscovery.server(#"\\nas"#)?.absoluteString, "smb://nas")
        XCTAssertEqual(ShareDiscovery.server("smb://Media.local:444/")?.port, 444)
        for raw in ["", "//user:pass@server", "smb://host/share", "smb://invalid?x", "https://example.com", "smb://server:0", "smb://-h", "smb://bad%2Fhost"] {
            XCTAssertNil(ShareDiscovery.server(raw), raw)
        }
        let output = """
        Share                                           Type    Comments
        -----------------------------------
        Media 2                                         Disk    Family
        Family Photos                                   Disk
        IPC$                                            Pipe    IPC Service
        ..                                              Disk
        foo/bar                                         Disk
        Media 2                                         Disk    Duplicate
        """
        XCTAssertEqual(ShareDiscovery.parse(output), ["Family Photos", "Media 2"])
        let root = URL(fileURLWithPath: "/Volumes/Media", isDirectory: true)
        XCTAssertTrue(root.appendingPathComponent("Images").belongs(to: root))
        XCTAssertTrue(root.belongs(to: root))
        XCTAssertFalse(URL(fileURLWithPath: "/Volumes/Media 2").belongs(to: root))
        XCTAssertFalse(Locations.home.belongs(to: root))
        XCTAssertEqual(NetworkShare.mountOptions()["SoftMount"] as? Bool, true)
    }

    @MainActor func testWindowsNumberKeysAndOpenSelectedFolders() async throws {
        _ = NSApplication.shared
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: base) }
        for name in ["A", "B"] { _ = try Files.createFolder(in: base, name: name) }
        let controller = ExplorerController(folder: base)
        defer { controller.window?.close() }
        for _ in 0..<300 where controller.pane.loading { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(controller.browser.items.count, 2)
        controller.browser.select([0,1])
        controller.openSelection()
        XCTAssertEqual(Set(controller.tabs.map { $0.current.folder.lastPathComponent }), [base.lastPathComponent, "A", "B"])
        for (key, code) in [(1,18), (2,19), (3,20), (9,25)] {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
                timestamp: 0, windowNumber: 0, context: nil, characters: String(key), charactersIgnoringModifiers: String(key),
                isARepeat: false, keyCode: UInt16(code)))
            XCTAssertTrue(controller.handleKey(event))
            XCTAssertEqual(controller.index, min(key - 1, 2))
        }
        controller.closeTab(controller.index)
        XCTAssertEqual(controller.tabs.count, 2)
        XCTAssertTrue(controller.performShortcut(.reopenTab))
        XCTAssertEqual(controller.tabs.count, 3)
    }
}
