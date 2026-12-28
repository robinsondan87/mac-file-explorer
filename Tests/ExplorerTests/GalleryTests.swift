import AppKit
import XCTest
@testable import Explorer

final class GalleryTests: XCTestCase {
    private func preferences() -> UserDefaults {
        let domain = "GalleryTest-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        addTeardownBlock { defaults.removePersistentDomain(forName: domain) }
        return defaults
    }

    private func directory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testHomeFavouritesAndStartupFollowRelocations() throws {
        let defaults = preferences()
        let root = try directory()
        let photo = root.appendingPathComponent("Sunset.jpg")
        let newRoot = root.appendingPathComponent("New", isDirectory: true)
        XCTAssertEqual(HomeStore.startup(defaults), Locations.home)
        HomeStore.setStartup(Locations.computer, defaults: defaults)
        HomeStore.setStartup(URL(string: "https://example.com/")!, defaults: defaults)
        XCTAssertEqual(HomeStore.startup(defaults), Locations.computer)
        HomeStore.setStartup(root, defaults: defaults)
        GalleryLibrary.setFolders([root], defaults: defaults)
        HomeStore.toggle(photo, defaults: defaults)
        HomeStore.record(root, defaults: defaults)
        HomeStore.record(root, defaults: defaults)
        HomeStore.relocate(defaults: defaults) { $0 == root ? newRoot : newRoot.appendingPathComponent($0.lastPathComponent) }
        let moved = newRoot.appendingPathComponent("Sunset.jpg")
        XCTAssertEqual(HomeStore.favourites(defaults), [moved])
        XCTAssertEqual(HomeStore.frequent(excluding: [], defaults: defaults), [newRoot])
        XCTAssertEqual(HomeStore.startup(defaults), newRoot)
        XCTAssertEqual(GalleryLibrary.folders(defaults), [newRoot])
        HomeStore.toggle(moved, defaults: defaults)
        XCTAssertTrue(HomeStore.favourites(defaults).isEmpty)
    }

    func testFrequentUsesCountThenRecencySkipsPinnedAndAgesOut() throws {
        let defaults = preferences()
        let root = try directory()
        let a = root.appendingPathComponent("a", isDirectory: true)
        let b = root.appendingPathComponent("b", isDirectory: true)
        for folder in [a, root, b, root, a, root, b, Locations.home] { HomeStore.record(folder, defaults: defaults) }
        XCTAssertEqual(HomeStore.frequent(excluding: [], defaults: defaults), [root, b, a])
        XCTAssertEqual(HomeStore.frequent(excluding: [root], defaults: defaults), [b, a])
        for _ in 0..<200 { HomeStore.record(a, defaults: defaults) }
        XCTAssertEqual(HomeStore.frequent(excluding: [], defaults: defaults), [a])
        HomeStore.clearFrequency(defaults)
        XCTAssertTrue(HomeStore.frequent(excluding: [], defaults: defaults).isEmpty)
    }

    func testScanDeduplicatesSubtreesSkipsLinksPackagesAndHandlesOfflineSources() throws {
        let defaults = preferences()
        let root = try directory()
        let folder = root.appendingPathComponent("Pictures", isDirectory: true)
        let bundle = root.appendingPathComponent("Library.app", isDirectory: true)
        for url in [folder, bundle] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
        let first = folder.appendingPathComponent("Cove.JPG")
        try Data().write(to: first)
        try Data().write(to: bundle.appendingPathComponent("private.jpg"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("alias.jpg"), withDestinationURL: first)
        for name in ["Lake.png", ".Hidden.jpg", "Note.txt"] { try Data().write(to: root.appendingPathComponent(name)) }
        GalleryLibrary.setFolders([root, folder, root], defaults: defaults)
        XCTAssertEqual(GalleryLibrary.folders(defaults), [root, folder])
        let sources = GalleryLibrary.folders(defaults) + [root.appendingPathComponent("Absent")]
        let library = GalleryLibrary.scan(sources, canPreview: { _ in false }, cancelled: { false })
        XCTAssertEqual(library.count, 2)
        XCTAssertEqual(library.unavailable, 1)
        XCTAssertTrue(library.months.flatMap(\.photos).allSatisfy { !$0.isLocal && GalleryThumbnail.read($0) == nil })
        XCTAssertTrue(GalleryLibrary.scan(sources, limit: 1, cancelled: { false }).truncated)
        XCTAssertEqual(GalleryLibrary.scan(sources, cancelled: { true }).count, 0)
        GalleryLibrary.setFolders([], defaults: defaults)
        XCTAssertTrue(GalleryLibrary.folders(defaults).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
    }

    func testMonthsAreNewestFirstWithStableTies() throws {
        let root = try directory()
        let a = GalleryPhoto(url: root.appendingPathComponent("2.png"), date: Date(timeIntervalSince1970: 0), isLocal: false)
        let b = GalleryPhoto(url: root.appendingPathComponent("10.png"), date: a.date, isLocal: false)
        let c = GalleryPhoto(url: root.appendingPathComponent("1.png"), date: Date(timeIntervalSince1970: 4000000), isLocal: false)
        let library = GalleryLibrary([b, c, a])
        XCTAssertEqual(library.months.map(\.photos), [[c], [a, b]])
        XCTAssertNil(library.photo(at: IndexPath(item: 2, section: 1)))
        XCTAssertNil(library.photo(at: IndexPath(item: 0, section: 2)))
        XCTAssertEqual(library.photo(at: IndexPath(item: 1, section: 1)), b)
    }

    @MainActor
    func testGalleryResizesAndNavigatesMonthsOffscreen() throws {
        _ = NSApplication.shared
        let root = try directory()
        let gallery = GalleryController(defaults: preferences())
        let window = try XCTUnwrap(gallery.window)
        defer { window.close() }
        let photos = (0..<50).map { number in
            GalleryPhoto(url: root.appendingPathComponent("\(number).jpg"),
                         date: Date(timeIntervalSince1970: Double(number / 5) * 4000000), isLocal: false)
        }
        gallery.display(GalleryLibrary(photos))
        for width: CGFloat in [680, 1100, 810] {
            window.setContentSize(NSSize(width: width, height: 529))
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(gallery.timeline.numberOfRows, 10)
            XCTAssertEqual(gallery.grid.numberOfSections, 10)
            XCTAssertEqual(gallery.grid.numberOfItems(inSection: 0), 5)
            let frame = try XCTUnwrap(gallery.grid.collectionViewLayout?.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))).frame
            XCTAssertGreaterThan(frame.width, 115)
            XCTAssertLessThan(frame.maxX, gallery.grid.visibleRect.width)
        }
        gallery.timeline.selectRowIndexes([4], byExtendingSelection: false)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(gallery.grid.visibleRect.minY, 0)
        XCTAssertTrue(gallery.grid.indexPathsForVisibleItems().contains { $0.section == 4 })
        gallery.display(GalleryLibrary())
        XCTAssertEqual(gallery.timeline.numberOfRows, 0)
        XCTAssertEqual(gallery.grid.numberOfSections, 0)
    }

    @MainActor
    func testAddingAndRemovingSourcesScansRealImageWithoutDeletingIt() async throws {
        _ = NSApplication.shared
        let root = try directory()
        let file = root.appendingPathComponent("Shore.png")
        let pixels = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1000, pixelsHigh: 400,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(pixels.representation(using: .png, properties: [:])).write(to: file)
        let gallery = GalleryController(defaults: preferences())
        defer { gallery.window?.close() }
        gallery.updateFolders([root])
        for _ in 0..<150 where gallery.library.count == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        let photo = try XCTUnwrap(gallery.library.months.first?.photos.first)
        XCTAssertEqual(photo.url.resolvingSymlinksInPath(), file.resolvingSymlinksInPath())
        XCTAssertLessThanOrEqual(try XCTUnwrap(GalleryThumbnail.read(photo)).width, 456)
        gallery.updateFolders([])
        XCTAssertEqual(gallery.library.count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }
}
