import AppKit
import XCTest
@testable import Explorer

final class SearchOptionsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".noindex", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func find(_ query: String, _ area: SearchArea = .recursive) throws -> Set<String> {
        Set(try IndexedSearch.run(root, query: query, hidden: false, limit: 50, area: area,
                                  progress: { _ in }, cancelled: { false }).map(\.name))
    }

    func testFolderOnlyAndRecursiveKinds() throws {
        let subfolder = try Files.createFolder(in: root, name: "Subfolder")
        _ = try Files.createFile(in: root, name: "One.PDF")
        _ = try Files.createFile(in: subfolder, name: "Two.txt")
        _ = try Files.createFile(in: subfolder, name: "Three.jpg")
        XCTAssertEqual(try find("kind:document", .folder), ["One.PDF"])
        XCTAssertEqual(try find("kind:document"), ["One.PDF", "Two.txt"])
        XCTAssertEqual(try find("kind:folder"), ["Subfolder"])
        XCTAssertEqual(try find("kind:picture kind:pdf size:<1KB"), ["One.PDF", "Three.jpg"])
        XCTAssertEqual(try find("ext:jpg kind:image", .folder), [])
        XCTAssertEqual(try find("kind:file", .folder), ["One.PDF"])
        XCTAssertNil(SearchFilter("kind:"))
        XCTAssertNil(SearchFilter("tag:"))
        XCTAssertNil(SearchFilter("kind:invalid"))
    }

    func testFinderTagOnDiskAndQuotedFilter() throws {
        let document = try Files.createFile(in: root, name: "Tagged.txt")
        _ = try Files.createFile(in: root, name: "Untagged.txt")
        try (document as NSURL).setResourceValue(["Reading list", "Archive"], forKey: .tagNamesKey)
        guard (try document.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []).contains("Reading list")
            else { throw XCTSkip("The test volume did not preserve Finder tags.") }
        XCTAssertEqual(try find("tag:\"reading list\""), ["Tagged.txt"])
        XCTAssertEqual(try find("tag:archive ext:txt"), ["Tagged.txt"])
        XCTAssertEqual(try find("tag:other tag:archive kind:document"), ["Tagged.txt"])
        XCTAssertEqual(try find("tag:archive kind:folder"), [])
        XCTAssertEqual(SearchFilter("name:\"example tag:Red\"")?.term, "example tag:Red")
    }

    func testScopeFiltersSpotlightAndWholeMacUsesLocalIndex() throws {
        let subfolder = try Files.createFolder(in: root, name: "Subfolder")
        let child = try Files.createFile(in: subfolder, name: "Nested.txt")
        var direct = SearchScope(root: root, route: root, hidden: true, area: .folder)
        XCTAssertNil(direct.item(at: child.path))
        XCTAssertEqual(direct.item(at: subfolder.path)?.url.path, subfolder.path)
        var all = SearchScope(root: root, route: root, hidden: true, area: .mac)
        XCTAssertNil(all.item(at: "/Volumes/" + UUID().uuidString + "/File.txt"))
        XCTAssertTrue(all.excludedFromWalk.contains(root.appendingPathComponent("Library").path))
        XCTAssertEqual(Visit(folder: Locations.computer).searchArea, .mac)
        XCTAssertEqual(Visit(folder: Locations.home).searchArea, .recursive)
        let unique = UUID().uuidString
        var finishedIndex = false
        let results = try IndexedSearch.run(root, query: unique, hidden: false, limit: 10, area: .mac,
            status: { if $0 != .spotlight { finishedIndex = true } }, progress: { _ in }, cancelled: { finishedIndex })
        XCTAssertTrue(finishedIndex)
        XCTAssertTrue(results.isEmpty)
    }

    func testSavedSearchPreservesOriginalScopeAndHistory() throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let first = SavedSearch(name: "Reports", folder: root, area: .recursive, query: "ext:pdf")
        first.save(defaults)
        let second = SavedSearch(name: "reports", folder: root, area: .folder, query: "ext:pdf")
        second.save(defaults)
        first.remove(defaults)
        XCTAssertEqual(SavedSearch.read(defaults), [second])
        let tab = ExplorerTab(root)
        tab.go(first.visit)
        tab.go(second.visit)
        XCTAssertEqual(tab.current.searchArea, .folder)
        tab.previous()
        XCTAssertEqual(tab.current, first.visit)
        tab.next()
        XCTAssertEqual(tab.current, second.visit)
        second.remove(defaults)
        XCTAssertTrue(SavedSearch.read(defaults).isEmpty)
    }

    @MainActor func testSearchScopeMenuCanBeCopiedAndApplied() throws {
        _ = NSApplication.shared
        let controller = ExplorerController(folder: root)
        defer { controller.window?.close() }
        let template = try XCTUnwrap(controller.nav.search.searchMenuTemplate)
        let copied = try XCTUnwrap(template.copy() as? NSMenu)
        let index = try XCTUnwrap(copied.items.firstIndex { $0.title.hasPrefix("This Folder Only") })
        controller.nav.search.stringValue = "kind:document"
        copied.performActionForItem(at: index)
        XCTAssertEqual(controller.visit.query, "kind:document")
        XCTAssertEqual(controller.visit.searchArea, .folder)
    }
}
