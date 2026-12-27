import AppKit
import XCTest
@testable import Explorer

final class GuideTests: XCTestCase {
    private var directory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Documentation")
    }

    func testGuideImagesResolveAndSearchFiltersAcrossSections() throws {
        let chapters = try GuideChapter.parse(String(contentsOf: directory.appendingPathComponent("Guide.md")))
        XCTAssertEqual(chapters.first?.title, "Start here")
        XCTAssertEqual(Set(chapters.map(\.title)).count, chapters.count)
        XCTAssertGreaterThanOrEqual(chapters.count, 10)
        let search = chapters.filter { $0.matches("SIZE:>100MB datemodified") }
        XCTAssertEqual(search.map(\.title), ["Search by name, size or date"])
        XCTAssertTrue(chapters.contains { $0.matches("smb://nas/Photos") })
        XCTAssertTrue(chapters.contains { $0.matches("Restore To…") })
        let images = chapters.flatMap(\.lines).compactMap(GuideChapter.illustration)
        XCTAssertGreaterThanOrEqual(images.count, 4)
        for picture in images {
            XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent(picture).path))
        }
        XCTAssertNil(GuideChapter.illustration("![x](../secret.png)"))
        XCTAssertNil(GuideChapter.illustration("![x](https://example.org/image.png)"))
    }

    @MainActor func testReaderRendersTextAndInlineArtworkOffline() throws {
        _ = NSApplication.shared
        let reader = GuideController(directory: directory)
        defer { reader.window?.close() }
        func views<T: NSView>(_ view: NSView, of type: T.Type) -> [T] {
            var matches: [T] = []
            if let item = view as? T { matches.append(item) }
            for child in view.subviews { matches.append(contentsOf: views(child, of: type)) }
            return matches
        }
        let root = try XCTUnwrap(reader.window?.contentView)
        let text = try XCTUnwrap(views(root, of: NSTextView.self).first(where: { !$0.isEditable }))
        let search = try XCTUnwrap(views(root, of: NSSearchField.self).first)
        XCTAssertTrue(text.string.contains("one-minute tour"))
        XCTAssertTrue(text.attributedString().containsAttachments)
        let textColor = text.attributedString().attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        XCTAssertEqual(textColor, NSColor.labelColor)
        search.stringValue = "datemodified:this week"
        reader.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertTrue(text.string.contains("100MB"))
        search.stringValue = "NoTopicMatchesThis"
        reader.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertTrue(text.string.contains("No matching topics"))
    }
}
