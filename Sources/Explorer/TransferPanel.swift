import AppKit

/// A transfer window stays usable alongside the browser. Short operations
/// finish without flashing a progress panel. Conflicts always ask immediately.
@MainActor
final class TransferPanel: NSObject {
    let control = TransferControl()
    private let panel: NSPanel
    private let glass = GlassBackdrop()
    private let item = label("", 14, .labelColor, .medium)
    private let amount = label("", 12, .secondaryLabelColor)
    private let speed = label("", 12, .secondaryLabelColor)
    private let bar = NSProgressIndicator()
    private let duration: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute, .second]
        formatter.maximumUnitCount = 2
        formatter.unitsStyle = .abbreviated
        return formatter
    }()
    private let pause = NSButton(title: "Pause", target: nil, action: nil)
    private let cancel = NSButton(title: "Cancel", target: nil, action: nil)
    private var ended = false
    private var prompting = false
    private var readyToShow = false
    private var cancelling = false
    private var latest: TransferProgress?
    private weak var owner: ExplorerController?
    private let title: String

    init(_ title: String, owner: ExplorerController) {
        self.title = title
        self.owner = owner
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 464, height: 174),
                        styleMask: [.titled, .utilityWindow], backing: .buffered, defer: true)
        super.init()
        panel.title = title
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = false
        item.stringValue = "Preparing…"
        item.lineBreakMode = .byTruncatingMiddle
        item.frame = NSRect(x: 20, y: 132, width: 424, height: 22)
        amount.frame = NSRect(x: 20, y: 104, width: 424, height: 20)
        bar.frame = NSRect(x: 20, y: 84, width: 424, height: 13)
        bar.style = .bar
        bar.maxValue = 1
        bar.isIndeterminate = true
        bar.setAccessibilityLabel("File transfer progress")
        speed.frame = NSRect(x: 20, y: 54, width: 424, height: 21)
        pause.frame = NSRect(x: 248, y: 12, width: 98, height: 32)
        cancel.frame = NSRect(x: 345, y: 12, width: 105, height: 32)
        for button in [pause, cancel] { button.target = self }
        pause.action = #selector(togglePause)
        cancel.action = #selector(stop)
        [item, amount, bar, speed, pause, cancel].forEach { panel.contentView?.addSubview($0) }
        NotificationCenter.default.addObserver(self, selector: #selector(applyTheme),
                                               name: ExplorerTheme.didChange, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(applyTheme),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        applyTheme()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
            guard let self, !ended else { return }
            readyToShow = true
            if !prompting { show() }
        }
    }

    @objc private func applyTheme() {
        guard let view = panel.contentView else { return }
        panel.backgroundColor = ExplorerTheme.isGlass ? .windowBackgroundColor : Palette.surface
        glass.position(in: view, regions: [NSRect(x: 8, y: 8, width: 448, height: 118)], radius: 14)
    }

    private func show() {
        if let frame = owner?.window?.frame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width/2, y: frame.midY - panel.frame.height/2))
        } else { panel.center() }
        if bar.isIndeterminate { bar.startAnimation(nil) }
        panel.orderFront(nil)
    }

    @objc private func togglePause() {
        control.setPaused(!control.isPaused)
        pause.title = control.isPaused ? "Resume" : "Pause"
        if control.isPaused {
            bar.stopAnimation(nil)
            speed.stringValue = "Paused"
            setStatus("Paused · " + title)
        } else {
            if bar.isIndeterminate { bar.startAnimation(nil) }
            if let latest { update(latest) }
        }
    }

    @objc private func stop() {
        cancelling = true
        control.cancel()
        pause.isEnabled = false
        cancel.isEnabled = false
        speed.stringValue = "Cancelling… Completed items will be kept."
        setStatus("Cancelling…")
    }

    private func setStatus(_ status: String) {
        owner?.operationStatus = status
        owner?.ui.status.status.stringValue = status
    }

    func update(_ value: TransferProgress) {
        guard !ended, !cancelling else { return }
        latest = value
        guard !control.isPaused else { return }
        item.stringValue = value.name
        let position = value.scanning ? "Preparing…" : "Item \(value.position) of \(value.count)"
        let determining = value.scanning || (value.total == 0 && value.count <= 1)
        if bar.isIndeterminate != determining {
            bar.isIndeterminate = determining
            if determining { bar.startAnimation(nil) }
            else { bar.stopAnimation(nil) }
        }
        func size(_ bytes: Int64) -> String {
            ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        func remaining(_ seconds: Double) -> String {
            guard seconds < 365 * 86_400 else { return "More than a year remaining" }
            let time = duration.string(from: ceil(seconds)) ?? ""
            return seconds < 1 ? "Less than a second remaining" : "About \(time) remaining"
        }
        if determining {
            amount.stringValue = position
            speed.stringValue = ""
        } else if value.total > 0 {
            let fraction = min(1, Double(value.completed) / Double(value.total))
            bar.doubleValue = fraction
            let counter = "\(size(value.completed)) of \(size(value.total))"
            amount.stringValue = "\(position)    ·    \(counter)    ·    \(Int(100*fraction))%"
            if value.bytesPerSecond > 0 {
                let seconds = Double(max(0, value.total - value.completed)) / value.bytesPerSecond
                let rate = Int64(min(Double(Int64.max).nextDown, value.bytesPerSecond))
                speed.stringValue = "\(size(rate))/s    ·    \(remaining(seconds))"
            } else { speed.stringValue = "Calculating speed and time remaining…" }
        } else {
            // Renames within a drive don't stream any bytes.
            bar.doubleValue = Double(value.finished) / Double(value.count)
            amount.stringValue = position
            if value.itemsPerSecond > 0 {
                let seconds = Double(value.count - value.finished) / value.itemsPerSecond
                speed.stringValue = String(format: "%.1f items/s    ·    ", value.itemsPerSecond) + remaining(seconds)
            } else { speed.stringValue = "Calculating speed and time remaining…" }
        }
        let status = title + "  ·  " + amount.stringValue + "  ·  " + value.name
        setStatus(status)
    }

    func resolve(_ conflict: TransferConflict) -> TransferDecision {
        prompting = true
        panel.orderOut(nil)
        defer {
            prompting = false
            if readyToShow { show() }
        }
        let alert = NSAlert()
        alert.messageText = "“" + conflict.destination.lastPathComponent + "” already exists"
        var detail = "Incoming  ·  \(conflict.incoming)\n\(conflict.source.deletingLastPathComponent().path)\n\n"
        detail += "Existing  ·  \(conflict.existing)\n\(conflict.destination.deletingLastPathComponent().path)\n\n"
        if conflict.kind == .folders {
            detail += "Merge Folders combines their contents and asks about conflicting files. Replace moves the entire existing folder to Trash."
        } else {
            detail += "Replace moves the existing item to Trash. Keep Both adds a number to the new name."
        }
        alert.informativeText = detail
        var options: [(String, TransferDecision.Choice)] = [("Keep Both", .keepBoth)]
        if conflict.kind == .folders { options.insert(("Merge Folders", .merge), at: 0) }
        options += [("Replace", .replace), ("Skip", .skip), ("Cancel", .cancel)]
        for (title, choice) in options {
            let button = alert.addButton(withTitle: title)
            if choice == .replace { button.hasDestructiveAction = true }
        }
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Apply to all remaining conflicts of this type"
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard options.indices.contains(index) else { return TransferDecision(choice: .cancel) }
        return TransferDecision(choice: options[index].1, applyToAll: alert.suppressionButton?.state == .on)
    }

    func finish() {
        ended = true
        bar.stopAnimation(nil)
        panel.orderOut(nil)
        panel.close()
    }
}
