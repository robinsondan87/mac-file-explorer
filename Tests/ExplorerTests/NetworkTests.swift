import AppKit
import XCTest
@testable import Explorer

final class NetworkTests: XCTestCase {
    func testSMBAndUNCNamesAndPorts() throws {
        let share = try XCTUnwrap(NetworkShare(#"\\MediaNAS\Family Photos"#))
        XCTAssertEqual(share.url.absoluteString, "smb://medianas/Family%20Photos")
        XCTAssertEqual(share, NetworkShare("smb://MediaNAS/Family%20Photos/"))
        XCTAssertEqual(share.title, "medianas/Family Photos")
        XCTAssertTrue(share.matches(try XCTUnwrap(URL(string:"smb://user@medianas/Family%20Photos"))))
        XCTAssertFalse(share.matches(try XCTUnwrap(URL(string:"smb://other/Family%20Photos"))))
        XCTAssertEqual(NetworkShare("//127.0.0.1:12345/Test")?.url.port, 12345)
        XCTAssertTrue(try XCTUnwrap(NetworkShare("http://127.0.0.1:8080/")).guest)
        XCTAssertFalse(try XCTUnwrap(NetworkShare("https://dav.example.org/Share")).guest)
    }

    func testMountTableRemovesLoginAndPortDistinguishesServers() throws {
        let source = try XCTUnwrap(DriveList.server("//guest:@127.0.0.1:55001/Photos"))
        XCTAssertEqual(source.absoluteString, "smb://127.0.0.1:55001/Photos")
        XCTAssertTrue(try XCTUnwrap(NetworkShare("smb://127.0.0.1:55001/Photos")).matches(source))
        XCTAssertFalse(try XCTUnwrap(NetworkShare("smb://127.0.0.1:55002/Photos")).matches(source))
        XCTAssertNil(DriveList.server("/dev/disk1"))
        XCTAssertTrue(Locations.volumes.contains(Locations.root))
    }

    func testInvalidLocationsAndEmbeddedCredentialsAreRejected() {
        for item in ["", "server", "smb://", "smb://nosharename", "smb://me@example.org/share",
                     "smb://user:pass@example.org/share", "https://host/path?secret=test", "smb://host/share/../etc",
                     "file:///private", "ftp://host/path", "smb://host/path%2fchild", "https://host:99000/share",
                     "smb://host/share%00", "smb://host/share#name"] {
            XCTAssertNil(NetworkShare(item), item)
        }
    }

    func testPersistenceReplacesDuplicateAndSupportsForget() throws {
        let suite = UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let share = try XCTUnwrap(NetworkShare("smb://MediaNAS/Family Photos"))
        share.remember(true, in: store)
        let guest = try XCTUnwrap(NetworkShare(#"\\MediaNAS\Family Photos"#, guest: true))
        guest.remember(true, in: store)
        XCTAssertEqual(NetworkShare.saved(store), [guest])
        guest.remember(false, in: store)
        XCTAssertTrue(NetworkShare.saved(store).isEmpty)
    }
}

extension NetworkTests {
    @MainActor func testStalledFileProviderCanBeStoppedWithoutTouchingCloudData() async throws {
        _ = NSApplication.shared
        let controller = ExplorerController()
        defer { controller.window?.close() }
        let folder = Locations.user.appendingPathComponent("Library/CloudStorage/OneDrive-Example/Offline", isDirectory: true)
        XCTAssertTrue(folder.mayBlockOnAccess)
        XCTAssertFalse(folder.onExternalVolume)
        XCTAssertFalse(Locations.user.mayBlockOnAccess)
        let pending = controller.pane
        pending.tab.current = Visit(folder: folder)
        pending.loading = true
        let job = BlockOperation()
        pending.job = job
        XCTAssertFalse(controller.writableLocation)
        XCTAssertFalse(controller.canPasteHere)
        controller.stopWaiting(for: pending, timedOut: false)
        XCTAssertTrue(job.isCancelled)
        XCTAssertTrue(pending.loadError?.contains("OneDrive") == true)
        controller.navigate(Locations.home)
        XCTAssertNil(pending.loadError)
    }

    @MainActor func testStopWaitingForDriveLeavesOtherPaneAvailable() {
        _ = NSApplication.shared
        let window = ExplorerController()
        defer { window.window?.close() }
        window.toggleSplit()
        let other = window.ui.other.tab
        let pending = window.pane
        pending.tab.current = Visit(folder: URL(fileURLWithPath: "/Volumes/Unavailable", isDirectory: true))
        pending.loading = true
        let token = pending.generation
        let job = BlockOperation()
        pending.job = job
        XCTAssertFalse(window.writableLocation)
        window.stopWaiting(for: pending, timedOut: true)
        XCTAssertTrue(job.isCancelled)
        XCTAssertNotEqual(token, pending.generation)
        XCTAssertFalse(window.writableLocation)
        XCTAssertFalse(pending.loading)
        XCTAssertNotNil(pending.loadError)
        XCTAssertTrue(window.ui.other.tab === other)
        window.navigate(Locations.home)
        XCTAssertNil(pending.loadError)
        window.stopWaiting(for: pending, timedOut: true)
        XCTAssertNil(pending.loadError)
    }
}
