import AppKit
import ImageIO
import Quartz
import UniformTypeIdentifiers
import XCTest
@testable import Explorer

final class CloudDetailsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".noindex", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testProviderPathsAndEmptyListingWarning() {
        func provider(_ path: String) -> CloudStatus.Provider? {
            CloudStatus.Provider.at(root.appendingPathComponent(path, isDirectory: true), home: root)
        }
        XCTAssertEqual(provider("Library/CloudStorage/OneDrive-Business/Reports"), .oneDrive)
        XCTAssertEqual(provider("Library/CloudStorage/Dropbox/Photos"), .other)
        XCTAssertEqual(provider("Library/Mobile Documents/com~apple~CloudDocs/Folder"), .iCloud)
        XCTAssertNil(provider("Downloads/OneDrive-Personal/Photos"))
        XCTAssertNil(provider("Library/Mobile Documents/com~apple~CloudDocs2"))
        let synthetic = Locations.user.appendingPathComponent("Library/CloudStorage/OneDrive-Example/Files", isDirectory: true)
        XCTAssertTrue(CloudStatus.emptyMessage(for: synthetic).contains("OneDrive"))
        XCTAssertFalse(CloudStatus.emptyMessage(for: synthetic).contains("empty"))
        XCTAssertEqual(CloudStatus.emptyMessage(for: root), "This folder is empty.")
    }

    func testAvailabilityUsesProviderSignalsAndNeverAssumesAllChildrenAreOffline() {
        let placeholder = CloudStatus.status(provider: .oneDrive, folder: false, dataless: true)
        XCTAssertEqual(placeholder.state, .online)
        XCTAssertFalse(placeholder.canRead)
        XCTAssertEqual(CloudStatus.status(provider: .iCloud, folder: false, dataless: false, notDownloaded: true).state, .online)
        XCTAssertEqual(CloudStatus.status(provider: .oneDrive, folder: true, dataless: false).state, .folder)
        XCTAssertEqual(CloudStatus.status(provider: .oneDrive, folder: false, dataless: false).state, .downloaded)
        XCTAssertEqual(CloudStatus.status(provider: .oneDrive, folder: false, dataless: true, downloading: true).state, .downloading)
        let syncing = CloudStatus.status(provider: .iCloud, folder: false, dataless: false, uploading: true, fullyUploaded: true)
        XCTAssertEqual(syncing.state, .uploading)
        XCTAssertFalse(syncing.canEvict)
        let uploaded = CloudStatus.status(provider: .iCloud, folder: false, dataless: false, fullyUploaded: true)
        XCTAssertTrue(uploaded.canEvict)
        XCTAssertFalse(CloudStatus.status(provider: .oneDrive, folder: false, dataless: false, fullyUploaded: true).canEvict)
        XCTAssertFalse(CloudStatus.status(provider: .iCloud, folder: false, dataless: false, failed: true, fullyUploaded: true).canEvict)
    }

    @MainActor
    func testPreviewChecksProviderFilesOffMainAndRejectsStaleEntries() async throws {
        let url = try Files.createFile(in: root, name: "Example.txt")
        let content = Data("preview text".utf8)
        try content.write(to: url)
        var original = try Files.item(url)
        original.cloud = .status(provider: .oneDrive, folder: false, dataless: false)
        let item = original
        XCTAssertFalse(item.canReadForPreview)
        let preview = try await Task.detached { try LocalPreview(item) }.value
        XCTAssertNotEqual(preview.file, url)
        XCTAssertEqual(try Data(contentsOf: preview.file), content)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: preview.file)
        let stale = await Task.detached { try? LocalPreview(item) }.value
        XCTAssertNil(stale)
    }

    func testClickToDownloadAndPreviewRejectLinks() throws {
        let file = try Files.createFile(in: root, name: "Safe.dat")
        try Data(count: 2_100_000).write(to: file)
        let alias = root.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        XCTAssertFalse(CloudStatus.canPreview(alias))
        XCTAssertFalse(CloudStatus.canPreview(root))
        XCTAssertTrue(CloudStatus.canPreview(file))
        var item = try Files.item(file)
        item.cloud = .status(provider: .oneDrive, folder: false, dataless: true)
        XCTAssertFalse(item.canReadForPreview)
        XCTAssertFalse(FinderMetadata.supported(item))
        XCTAssertTrue(CloudFiles.begin(file))
        defer { CloudFiles.end(file) }
        XCTAssertFalse(CloudFiles.begin(file))
        try CloudFiles.perform(item, evict: false)
        XCTAssertThrowsError(try CloudFiles.perform(item, evict: true))
        XCTAssertThrowsError(try CloudFiles.perform(Files.item(alias), evict: false))
    }

    func testTagsAndCommentPersistAndStaleEditsAreRejected() async throws {
        let file = try Files.createFile(in: root, name: "Sample.txt")
        let value = try FinderMetadata(file)
        try value.save(tagLines: "Invoices\n Tax, UK \ninvoices", comment: "Paid ✓")
        let updated = try FinderMetadata(file)
        XCTAssertEqual(Set(updated.tags), ["Invoices", "Tax, UK"])
        XCTAssertEqual(updated.comment, "Paid ✓")
        let item = try Files.item(file)
        XCTAssertTrue(item.tags.contains("Invoices"))
        XCTAssertTrue(item.displayTip.contains("Tax, UK"))
        let rows = await ItemDetails.read(item)
        XCTAssertTrue(rows.contains { $0.0 == "Comment" && $0.1 == "Paid ✓" })
        XCTAssertThrowsError(try value.save(tagLines: "", comment: "Stale editor"))
        XCTAssertEqual(try FinderMetadata(file).comment, "Paid ✓")
        try updated.save(tagLines: "", comment: "")
        XCTAssertTrue(try FinderMetadata(file).tags.isEmpty)
        XCTAssertEqual(try FinderMetadata(file).comment, "")
        let stale = try FinderMetadata(file)
        try FileManager.default.moveItem(at: file, to: root.appendingPathComponent("Old.txt"))
        _ = try Files.createFile(in: root, name: "Sample.txt")
        XCTAssertThrowsError(try stale.save(tagLines: "Tag", comment: "Replaced file"))
        let link = root.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try FinderMetadata(link))
    }

    func testUnindexedPhotoAndPDFDetailsAndCloudGuard() async throws {
        let image = root.appendingPathComponent("Photo.jpg")
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(image as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:03:01 16:30:00"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "FixtureCam"]
        ]
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), metadata as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        var file = try Files.item(image)
        let photo = await ItemDetails.read(file)
        XCTAssertTrue(photo.contains { $0.0 == "Dimensions" && $0.1 == "64 × 32 px" })
        XCTAssertTrue(photo.contains { $0.0 == "Camera" && $0.1 == "FixtureCam" })
        XCTAssertTrue(photo.contains { $0.0 == "Date taken" && $0.1.contains("2026") })
        file.cloud = .status(provider: .oneDrive, folder: false, dataless: true)
        let blocked = await ItemDetails.read(file)
        XCTAssertFalse(blocked.contains { $0.0 == "Camera" || $0.0 == "Dimensions" })
        XCTAssertTrue(blocked.contains { $0.0 == "Cloud file" })
        let pdf = root.appendingPathComponent("Document.pdf")
        let writer = try XCTUnwrap(CGContext(pdf as CFURL, mediaBox: nil, nil))
        for _ in 0..<3 { writer.beginPDFPage(nil); writer.endPDFPage() }
        writer.closePDF()
        let pages = try await ItemDetails.read(Files.item(pdf))
        XCTAssertTrue(pages.contains { $0.0 == "Pages" && $0.1 == "3" })
    }

    @MainActor func testInspectorModesAndBadgesStaySeparate() async throws {
        _ = NSApplication.shared
        let inspector = Inspector(frame: NSRect(x: 0, y: 0, width: 270, height: 445))
        let path = try Files.createFile(in: root, name: "Example.pdf")
        var item = try Files.item(path)
        item.cloud = .status(provider: .oneDrive, folder: false, dataless: true)
        inspector.show([item])
        XCTAssertFalse(inspector.subviews.contains { $0 is QLPreviewView })
        inspector.details = true
        inspector.show([item])
        inspector.layoutSubtreeIfNeeded()
        let panel = try XCTUnwrap(inspector.subviews.compactMap { $0 as? DetailsPane }.first)
        XCTAssertFalse(panel.isHidden)
        let scroll = try XCTUnwrap(panel.subviews.compactMap { $0 as? NSScrollView }.first)
        let text = try XCTUnwrap(scroll.documentView as? NSTextView)
        for _ in 0..<100 {
            if text.string.contains("Online only") { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(text.string.contains("Online only"))
        XCTAssertGreaterThan(text.frame.width, 180)
        XCTAssertGreaterThan(scroll.frame.height, 170)
        XCTAssertTrue(panel.subviews.compactMap { $0 as? NSButton }.allSatisfy(\.isHidden))
        inspector.details = false
        inspector.show([item])
        XCTAssertTrue(panel.isHidden)
        let browser = FileBrowser(frame: NSRect(x: 0, y: 0, width: 1024, height: 420))
        browser.display([item], search: false, selecting: [item.url])
        browser.layoutSubtreeIfNeeded()
        let menu = try XCTUnwrap(browser.columnsMenuItem(enabled: true).submenu)
        XCTAssertEqual(menu.item(withTitle: "Availability")?.state, .on)
        XCTAssertNotNil(menu.item(withTitle: "Finder tags"))
        for mode in [FileViewMode.list, .tiles, .content, .icons] {
            browser.viewMode = mode
            browser.layoutSubtreeIfNeeded()
            let tile = try XCTUnwrap(browser.tiles.item(at: IndexPath(item: 0, section: 0)))
            XCTAssertTrue(tile.view.toolTip?.contains("Online only") == true)
            XCTAssertTrue(tile.view.subviews.contains { $0.toolTip?.contains("OneDrive") == true })
        }
    }
}
