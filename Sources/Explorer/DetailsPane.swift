import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

enum ItemDetails {
    typealias Fields = SelectionProperties.Rows

    static func read(_ item: FileItem) async -> Fields {
        var fields: Fields = [("Type", item.kind)]
        if let cloud = item.cloud { fields.append(("Availability", cloud.label)) }
        if let size = item.size {
            fields.append(("Size", ByteCountFormatter.string(fromByteCount: size, countStyle: .file) + " (\(size.formatted()) bytes)"))
        }
        if let modified = item.modified { fields.append(("Modified", modified.formatted(date: .long, time: .shortened))) }
        fields.append(("Location", item.url.deletingLastPathComponent().path))
        guard item.url.isFileURL, !item.isLink, !Task.isCancelled else { return fields }
        guard item.cloud?.canRead != false else {
            fields.insert(("Cloud file", "Download this item to see more details."), at: 0)
            return fields
        }
        let url = item.url
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_flags & UInt32(SF_DATALESS) == 0 else { return fields }
        let created = Date(timeIntervalSince1970: TimeInterval(info.st_birthtimespec.tv_sec))
        fields.append(("Created", created.formatted(date: .long, time: .shortened)))
        if !item.tags.isEmpty { fields.insert(("Finder tags", item.tags.joined(separator: ", ")), at: 1) }
        if let metadata = try? FinderMetadata(url) {
            if item.tags.isEmpty, !metadata.tags.isEmpty { fields.append(("Finder tags", metadata.tags.joined(separator: ", "))) }
            if !metadata.comment.isEmpty { fields.append(("Comment", metadata.comment)) }
        }
        // Remote previews are explicit. Don't stream a whole network video
        // for metadata simply because the selection changed.
        guard !url.onExternalVolume, !Task.isCancelled, item.canReadForPreview,
              let type = UTType(filenameExtension: url.pathExtension) else { return fields }
        var media: Fields = []
        if type.conforms(to: .image) {
            media = imageMetadata(url)
        } else if type.conforms(to: .pdf), let pdf = CGPDFDocument(url as CFURL), pdf.isUnlocked {
            media.append(("Pages", pdf.numberOfPages.formatted()))
        } else if type.conforms(to: .audiovisualContent) {
            let asset = AVURLAsset(url: url)
            if let duration = try? await asset.load(.duration), duration.seconds.isFinite, duration.seconds >= 0 {
                media.append(("Duration", duration.seconds.formatted(.number.precision(.fractionLength(0...2))) + " s"))
            }
            if !Task.isCancelled, let video = try? await asset.loadTracks(withMediaType: .video).first,
               let size = try? await video.load(.naturalSize), let rotation = try? await video.load(.preferredTransform) {
                let effective = size.applying(rotation)
                media.append(("Dimensions", abs(effective.width).formatted() + " × " + abs(effective.height).formatted() + " px"))
            }
        }
        fields.insert(contentsOf: media, at: 1)
        return fields
    }

    private static func imageMetadata(_ url: URL) -> Fields {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let attributes = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any] else { return [] }
        var fields: Fields = []
        if let width = attributes[kCGImagePropertyPixelWidth] as? NSNumber,
           let height = attributes[kCGImagePropertyPixelHeight] as? NSNumber {
            fields.append(("Dimensions", "\(width) × \(height) px"))
        }
        if let profile = attributes[kCGImagePropertyProfileName] as? String { fields.append(("Colour profile", profile)) }
        if let tiff = attributes[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            if let camera = tiff[kCGImagePropertyTIFFModel] as? String { fields.append(("Camera", camera)) }
            if let author = tiff[kCGImagePropertyTIFFArtist] as? String { fields.append(("Photographer", author)) }
        }
        if let exif = attributes[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            if let date = exif[kCGImagePropertyExifDateTimeOriginal] as? String { fields.append(("Date taken", date)) }
            if let lens = exif[kCGImagePropertyExifLensModel] as? String { fields.append(("Lens", lens)) }
            if let f = exif[kCGImagePropertyExifFNumber] as? NSNumber { fields.append(("Aperture", "ƒ/\(f)")) }
            if let time = exif[kCGImagePropertyExifExposureTime] as? NSNumber { fields.append(("Exposure", "\(time) s")) }
            if let mm = exif[kCGImagePropertyExifFocalLength] as? NSNumber { fields.append(("Focal length", "\(mm) mm")) }
            if let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first { fields.append(("ISO", iso.stringValue)) }
        }
        return fields
    }
}

final class DetailsPane: Panel {
    private let heading = label("", 14, .labelColor, .semibold)
    private let icon = NSImageView()
    private let scroll = NSScrollView()
    private let text = NSTextView()
    private let edit = NSButton(title: "Edit Tags & Comments…", target: nil, action: nil)
    private var job: Task<Void, Never>?
    private var active: [FileItem]?
    private var generation = UUID()

    override init(frame: NSRect) {
        super.init(frame: frame)
        heading.lineBreakMode = .byTruncatingMiddle
        text.isEditable = false
        text.drawsBackground = false
        text.isHorizontallyResizable = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.setAccessibilityLabel("File details")
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = text
        edit.target = self
        edit.action = #selector(editSelection)
        edit.font = .systemFont(ofSize: 12)
        [heading, icon, scroll, edit].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        icon.frame = NSRect(x: 15, y: 2, width: 34, height: 34)
        heading.frame = NSRect(x: 58, y: 8, width: max(1, w-71), height: 22)
        scroll.frame = NSRect(x: 10, y: 49, width: max(1, w-20), height: max(1, h-(edit.isHidden ? 60 : 99)))
        text.frame.size.width = scroll.contentSize.width
        edit.frame = NSRect(x: 10, y: h-43, width: max(1, w-20), height: 34)
    }

    @objc private func editSelection() {
        (window?.windowController as? ExplorerController)?.editMetadata()
    }

    func clear() {
        job?.cancel()
        job = nil
        active = nil
        generation = UUID()
    }

    func show(_ items: [FileItem]) {
        guard active != items else { return }
        clear()
        active = items
        needsLayout = true
        edit.isHidden = true
        scroll.contentView.scroll(to: .zero)
        guard items.count == 1, let file = items.first else {
            icon.image = Icons.symbol("info.circle", color: Palette.accent, size: 24)
            heading.stringValue = items.isEmpty ? "File details" : "\(items.count.formatted()) items selected"
            heading.toolTip = nil
            let note = items.isEmpty ? "Select a file or folder to see details." : "Select one item for metadata or choose Properties for combined sizes and permissions."
            setFields([("Selection", note)])
            return
        }
        heading.stringValue = file.name
        heading.toolTip = file.displayTip
        icon.image = file.displayIcon(size: 34)
        edit.isHidden = !FinderMetadata.supported(file)
        setFields([("Type", file.kind), ("Location", file.url.deletingLastPathComponent().path)])
        let token = generation
        job = Task { [weak self] in
            let reader = Task.detached(priority: .userInitiated) { await ItemDetails.read(file) }
            let rows = await withTaskCancellationHandler(operation: { await reader.value }, onCancel: { reader.cancel() })
            guard let self, !Task.isCancelled, token == generation else { return }
            setFields(rows)
        }
    }

    private func setFields(_ rows: ItemDetails.Fields) {
        let result = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = 9
        for (label, value) in rows {
            result.append(NSAttributedString(string: label + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor]))
            result.append(NSAttributedString(string: value + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]))
        }
        text.textStorage?.setAttributedString(result)
    }
}

extension ExplorerController {
    func toggleDetails() { toggleInspector(details: true) }

    func toggleInspector(details: Bool) {
        if ui.inspecting && ui.inspector.details == details { hideInspector(); return }
        guard !visit.overview else { return }
        ui.inspector.details = details
        ui.inspecting = true
        ui.layoutSubtreeIfNeeded()
        updateUI()
    }

    func hideInspector() {
        ui.inspecting = false
        ui.layoutSubtreeIfNeeded()
        updateUI()
    }
}
