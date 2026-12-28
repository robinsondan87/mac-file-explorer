import AppKit

/// List fills each column from top to bottom. Groups occupy consecutive
/// columns, with their title above them and a single horizontal scroll axis.
final class FileListLayout: NSCollectionViewFlowLayout {
    private struct Section {
        let x: CGFloat
        let width: CGFloat
        let count: Int
    }

    private var groups = [Section]()
    private var viewport = NSSize.zero
    private var rows = 1
    private var width: CGFloat = 200
    private let height: CGFloat = 24
    private var header: CGFloat = 0
    private var contentSize = NSSize.zero

    override var collectionViewContentSize: NSSize { contentSize }

    override func prepare() {
        super.prepare()
        guard let grid = collectionView as? FileGrid else { return }
        viewport = grid.enclosingScrollView?.contentSize ?? grid.bounds.size
        header = grid.browser?.sections.hasHeaders == true ? 30 : 0
        rows = max(1, Int((viewport.height - header - 12) / height))
        let available = max(80, viewport.width - 16)
        width = min(270, floor(available / max(1, floor(available / 205))))
        groups.removeAll(keepingCapacity: true)
        var x: CGFloat = 8
        for section in 0..<grid.numberOfSections {
            let count = grid.numberOfItems(inSection: section)
            // A collapsed section still needs room for its expand button.
            let columns = max(header > 0 ? 1 : 0, (count + rows - 1) / rows)
            let sectionWidth = CGFloat(columns) * width
            groups.append(Section(x: x, width: sectionWidth, count: count))
            x += sectionWidth + 8
        }
        contentSize = NSSize(width: max(x, viewport.width), height: viewport.height)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        collectionView?.enclosingScrollView?.contentSize != viewport
    }

    override func layoutAttributesForItem(at path: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard groups.indices.contains(path.section), (0..<groups[path.section].count).contains(path.item) else { return nil }
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: path)
        attributes.frame = NSRect(x: groups[path.section].x + CGFloat(path.item / rows) * width,
                                  y: header + 6 + CGFloat(path.item % rows) * height,
                                  width: width - 4, height: height)
        return attributes
    }

    override func layoutAttributesForSupplementaryView(ofKind kind: NSCollectionView.SupplementaryElementKind,
                                                        at path: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard kind == NSCollectionView.elementKindSectionHeader, header > 0,
              groups.indices.contains(path.section) else { return nil }
        let group = groups[path.section]
        let attributes = NSCollectionViewLayoutAttributes(forSupplementaryViewOfKind: kind, with: path)
        attributes.frame = NSRect(x: group.x, y: 0, width: group.width, height: header)
        return attributes
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        var result = [NSCollectionViewLayoutAttributes]()
        for (section, group) in groups.enumerated() where group.x + group.width > rect.minX && group.x < rect.maxX {
            if let title = layoutAttributesForSupplementaryView(ofKind: NSCollectionView.elementKindSectionHeader,
                                                               at: IndexPath(item: 0, section: section)) {
                result.append(title)
            }
            // Only materialize the visible columns, even for very large folders.
            let start = Int(max(0, rect.minX - group.x) / width) * rows
            let end = min(group.count, Int(ceil(min(group.width, rect.maxX - group.x) / width)) * rows)
            guard end > start else { continue }
            for item in start..<end {
                if let attributes = layoutAttributesForItem(at: IndexPath(item: item, section: section)) {
                    result.append(attributes)
                }
            }
        }
        return result
    }
}
