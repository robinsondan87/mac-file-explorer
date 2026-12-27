import Foundation
import XCTest
@testable import Explorer

final class NavigationTests: XCTestCase {
    func testBreadcrumbsAndParentNavigation() {
        XCTAssertNil(Locations.parent(Locations.home))
        XCTAssertEqual(Locations.parent(Locations.computer), Locations.home)
        XCTAssertEqual(Locations.parent(Locations.root), Locations.computer)
        XCTAssertEqual(Locations.title(Locations.home), "Home")
        XCTAssertEqual(Locations.title(Locations.computer), "This Mac")
        XCTAssertFalse(Locations.title(Locations.root).isEmpty)
        XCTAssertEqual(Locations.volumes.first, Locations.root)
        XCTAssertEqual(Locations.ancestors(of: Locations.home), [Locations.home])
        XCTAssertEqual(Locations.ancestors(of: Locations.root), [Locations.computer, Locations.root])

        let volume = URL(fileURLWithPath: "/Volumes/External drive", isDirectory: true)
        let photos = volume.appendingPathComponent("Photos", isDirectory: true)
        XCTAssertEqual(Locations.parent(volume), Locations.computer)
        XCTAssertEqual(Locations.title(photos), "Photos")
        XCTAssertEqual(Locations.ancestors(of: photos), [Locations.computer, volume, photos])
    }

    func testAddressBarAcceptsQuotedRelativeAbsoluteAndFileURLPaths() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: base) }
        let child = base.appendingPathComponent("Notes #2", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        XCTAssertEqual(Locations.resolve("  \"Notes #2\" ", relativeTo: base), child.standardizedFileURL)
        XCTAssertEqual(Locations.resolve(child.path, relativeTo: Locations.home), child.standardizedFileURL)
        XCTAssertEqual(Locations.resolve(child.absoluteString, relativeTo: base), child.standardizedFileURL)
        XCTAssertEqual(Locations.resolve("..", relativeTo: child), base.standardizedFileURL)
        XCTAssertEqual(Locations.resolve(".", relativeTo: child), child.standardizedFileURL)
        XCTAssertNil(Locations.resolve("  ", relativeTo: child))
        XCTAssertNil(Locations.resolve("\"\"", relativeTo: child))
    }

    func testAddressBarShortcutsAndVirtualLocations() {
        XCTAssertEqual(Locations.resolve("This PC", relativeTo: Locations.home), Locations.computer)
        XCTAssertEqual(Locations.resolve("THIS MAC", relativeTo: Locations.home), Locations.computer)
        XCTAssertEqual(Locations.resolve("home", relativeTo: Locations.root), Locations.home)
        XCTAssertEqual(Locations.resolve("~", relativeTo: Locations.root), Locations.user)
        let relative = Locations.resolve("example.txt", relativeTo: Locations.computer)
        XCTAssertEqual(relative?.deletingLastPathComponent(), Locations.user)
        XCTAssertEqual(relative, Locations.resolve("~/example.txt", relativeTo: Locations.root))
    }

    func testSearchScopeAndPresentation() {
        let home = Visit(folder: Locations.home)
        XCTAssertTrue(home.overview)
        XCTAssertFalse(home.searching)
        XCTAssertEqual(home.scope, Locations.user)
        let search = Visit(folder: Locations.home, query: "report")
        XCTAssertTrue(search.searching)
        XCTAssertFalse(search.overview)
        XCTAssertEqual(search.scope, Locations.user)
        XCTAssertTrue(search.title.contains("report"))
        let directory = Visit(folder: Locations.root)
        XCTAssertFalse(directory.overview)
        XCTAssertEqual(directory.scope, Locations.root)
        XCTAssertEqual(directory.title, Locations.title(Locations.root))
    }

    func testHistoryRestoresSelectionAndQueryAcrossBackForwardAndBranching() {
        let tab = ExplorerTab(Locations.home)
        tab.previous()
        tab.next()
        XCTAssertEqual(tab.current, Visit(folder: Locations.home))
        let browse = Visit(folder: Locations.user, selection: [Locations.user.appendingPathComponent("Notes")])
        let search = Visit(folder: Locations.user, query: "*.txt", selection: [Locations.user.appendingPathComponent("A.txt")])
        tab.go(browse)
        tab.go(search)
        tab.previous()
        XCTAssertEqual(tab.current, browse)
        // A selection change within this folder preserves forward history.
        tab.go(Visit(folder: Locations.user))
        XCTAssertEqual(tab.back.count, 1)
        tab.next()
        XCTAssertEqual(tab.current, search)
        tab.previous()
        XCTAssertTrue(tab.current.selection.isEmpty)
        tab.go(Visit(folder: Locations.computer))
        XCTAssertTrue(tab.forward.isEmpty)
        tab.next()
        XCTAssertEqual(tab.current.folder, Locations.computer)
    }

    func testTabsKeepIndependentBoundedHistoriesAndViews() {
        let tab = ExplorerTab(Locations.user, grid: true)
        let other = ExplorerTab(Locations.home)
        tab.sortKey = "size"
        tab.ascending = false
        for index in 1...160 { tab.go(Visit(folder: Locations.user, query: String(index))) }
        XCTAssertEqual(tab.back.count, 150)
        XCTAssertEqual(tab.back.first?.query, "10")
        for _ in 1...151 { tab.previous() }
        XCTAssertEqual(tab.current.query, "10")
        XCTAssertEqual(tab.forward.count, 150)
        for _ in 1...151 { tab.next() }
        XCTAssertEqual(tab.current.query, "160")
        XCTAssertTrue(tab.grid)
        XCTAssertFalse(other.grid)
        XCTAssertEqual(other.sortKey, "name")
        XCTAssertTrue(other.ascending)
        XCTAssertEqual(other.current.folder, Locations.home)
        XCTAssertTrue(other.back.isEmpty)
        XCTAssertTrue(other.forward.isEmpty)
    }

    func testFolderObserverReportsExternalFileCreationOnMainThread() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let observer = FolderObserver()
        defer { observer.stop() }
        let changed = expectation(description: "A file appeared in the watched folder")
        observer.watch(folder) {
            XCTAssertTrue(Thread.isMainThread)
            changed.fulfill()
        }

        // Source registration occurs asynchronously. Keep changing the folder
        // until the first notification, with more time than the debounce delay.
        let writer = DispatchSource.makeTimerSource(queue: .main)
        writer.schedule(deadline: .now() + 0.05, repeating: 1)
        writer.setEventHandler {
            do {
                try Data().write(to: folder.appendingPathComponent(UUID().uuidString))
            } catch {
                XCTFail("Could not create watcher fixture. \(error)")
            }
        }
        writer.resume()
        defer { writer.cancel() }
        wait(for: [changed], timeout: 5)
    }
}
