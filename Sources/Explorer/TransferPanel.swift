import AppKit

/// A modeless panel for a window's transfers. Short jobs still appear in
/// history, but the panel only opens automatically for slow or failed jobs.
@MainActor
final class TransferPanel: NSObject, NSWindowDelegate {
    typealias Job = TransferManager.Job
    private weak var manager: TransferManager?
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 604, height: 370),
                                styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: true)
    private let glass = GlassBackdrop()
    private let summary = label("", 13, .secondaryLabelColor, .medium)
    private let clear = NSButton(title: "Clear Finished", target: nil, action: nil)
    private let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 604, height: 322))
    private let list = Panel()
    private let empty = label("No transfers in this window.", 14, .secondaryLabelColor)
    private var rows = [TransferRow]()
    var isVisible: Bool { panel.isVisible }

    init(manager: TransferManager) {
        self.manager = manager
        super.init()
        panel.delegate = self
        panel.title = "Transfer Manager"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = false
        panel.level = .normal
        summary.frame = NSRect(x: 17, y: 335, width: 423, height: 22)
        clear.frame = NSRect(x: 446, y: 329, width: 145, height: 32)
        clear.target = self
        clear.action = #selector(clearHistory)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = list
        empty.frame = NSRect(x: 15, y: 145, width: 570, height: 24)
        empty.alignment = .center
        list.addSubview(empty)
        [summary, clear, scroll].forEach { panel.contentView?.addSubview($0) }
        NotificationCenter.default.addObserver(self, selector: #selector(applyTheme),
                                               name: ExplorerTheme.didChange, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(applyTheme),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        applyTheme()
    }

    @objc private func clearHistory() { manager?.clearFinished() }

    @objc private func applyTheme() {
        guard let view = panel.contentView else { return }
        panel.backgroundColor = .windowBackgroundColor
        glass.position(in: view, regions: [NSRect(x: 8, y: 8, width: 588, height: 313)], radius: 14)
        for row in rows { row.applyTheme() }
    }

    func show(near window: NSWindow?, activate: Bool) {
        if !panel.isVisible {
            if let frame = window?.frame {
                panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width/2, y: frame.midY - panel.frame.height/2))
            } else { panel.center() }
            list.scroll(.zero)
        }
        if activate { panel.makeKeyAndOrderFront(nil) }
        else { panel.orderFront(nil) }
    }

    func windowWillClose(_ notification: Notification) { manager?.userClosedPanel() }
    func hide() { panel.orderOut(nil) }

    func update(_ jobs: [Job]) {
        guard let manager else { return }
        let pending = jobs.filter { !$0.finished }
        let past = jobs.filter(\.finished)
        let ordered = pending + past.reversed()
        summary.stringValue = "\(pending.count) in progress or queued   ·   \(past.count) finished"
        clear.isEnabled = !past.isEmpty
        empty.isHidden = !jobs.isEmpty
        if list.frame.width == 0 || !rows.elementsEqual(ordered, by: { $0.job === $1 }) {
            rows.forEach { $0.removeFromSuperview() }
            rows = ordered.map { TransferRow($0, manager: manager) }
            list.frame.size = NSSize(width: 585, height: max(322, 105 * rows.count + 6))
            for (index, row) in rows.enumerated() {
                row.frame = NSRect(x: 14, y: 4 + index * 105, width: 562, height: 100)
                list.addSubview(row)
            }
        }
        for row in rows { row.refresh() }
    }

    static func resolve(_ conflict: TransferConflict) -> TransferDecision {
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

}

private final class TransferRow: Panel {
    let job: TransferManager.Job
    private weak var manager: TransferManager?
    private let name = label("", 14, .labelColor, .medium)
    private let path = label("", 12, .secondaryLabelColor)
    private let bar = NSProgressIndicator()
    private let status = label("", 12, .secondaryLabelColor)
    private let action = NSButton(title: "Pause", target: nil, action: nil)
    private let more = NSButton(title: "Cancel", target: nil, action: nil)
    private static let duration: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute, .second]
        formatter.maximumUnitCount = 2
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    init(_ job: TransferManager.Job, manager: TransferManager) {
        self.job = job
        self.manager = manager
        super.init(frame: .zero)
        radius = 10
        name.frame = NSRect(x: 12, y: 8, width: 400, height: 20)
        name.lineBreakMode = .byTruncatingMiddle
        path.frame = NSRect(x: 12, y: 30, width: 400, height: 18)
        path.lineBreakMode = .byTruncatingMiddle
        path.stringValue = job.path
        path.toolTip = job.path
        bar.frame = NSRect(x: 12, y: 51, width: 400, height: 13)
        bar.maxValue = 1
        bar.isIndeterminate = false
        bar.setAccessibilityLabel("Progress for " + job.description)
        status.frame = NSRect(x: 12, y: 70, width: 535, height: 20)
        action.frame = NSRect(x: 424, y: 6, width: 129, height: 32)
        more.frame = NSRect(x: 424, y: 38, width: 129, height: 32)
        action.target = self
        action.action = #selector(primary)
        more.target = self
        more.action = #selector(secondary)
        [name, path, bar, status, action, more].forEach(addSubview)
        applyTheme()
    }
    required init?(coder: NSCoder) { fatalError() }

    func applyTheme() {
        fill = ExplorerTheme.isGlass ? .controlBackgroundColor : Palette.surface
        border = Palette.line
    }

    @objc private func primary() {
        if job.finished { manager?.retry(job) }
        else { manager?.pause(job) }
    }
    @objc private func secondary() {
        guard job.finished else { manager?.cancel(job); return }
        let alert = NSAlert()
        alert.messageText = job.description
        let suffix = job.errors.count > 12 ? "\n… and \(job.errors.count - 12) more." : ""
        alert.informativeText = job.errors.prefix(12).joined(separator: "\n") + suffix
        alert.runModal()
    }

    func refresh() {
        let paused = job.control.isPaused
        name.stringValue = job.description
        name.toolTip = job.description
        action.isHidden = job.finished && job.failed.isEmpty
        action.isEnabled = !job.cancelling || job.finished
        action.title = job.finished ? "Retry Failed" : (paused ? "Resume" : "Pause")
        more.isHidden = job.finished && job.errors.isEmpty
        more.isEnabled = !job.cancelling || job.finished
        more.title = job.finished ? "Details…" : "Cancel"
        status.textColor = job.errors.isEmpty ? .secondaryLabelColor : .systemRed
        var message = job.message
        bar.isHidden = job.finished
        if job.finished {
            if job.hasRetried { message += "  ·  Retried" }
            bar.stopAnimation(nil)
        } else if job.cancelling {
            message = "Cancelling… Completed items will be kept."
        } else if paused {
            message = job.started ? "Paused" : "Paused in queue"
            bar.stopAnimation(nil)
        } else if let value = job.progress {
            let determining = value.scanning || (value.total == 0 && value.count <= 1)
            if bar.isIndeterminate != determining { bar.isIndeterminate = determining }
            if determining { bar.startAnimation(nil) } else { bar.stopAnimation(nil) }
            let position = "Item \(value.position) of \(value.count)"
            if !value.name.isEmpty && job.requests.count > 1 {
                name.stringValue = job.description + "  ·  " + value.name
                name.toolTip = name.stringValue
            }
            if value.scanning { message = "Preparing… " + value.name }
            else if value.total > 0 {
                bar.doubleValue = Double(value.completed) / Double(value.total)
                message = "\(position)  ·  \(Int(100 * bar.doubleValue))%  ·  \(size(value.completed)) of \(size(value.total))"
                if value.bytesPerSecond > 0 {
                    let rate = Int64(min(Double(Int64.max).nextDown, value.bytesPerSecond))
                    message += "  ·  \(size(rate))/s  ·  " + remaining(Double(value.total - value.completed)/value.bytesPerSecond)
                }
            } else {
                bar.doubleValue = Double(value.finished) / Double(max(1, value.count))
                message = position
                if value.itemsPerSecond > 0 {
                    message += String(format: "  ·  %.1f items/s  ·  ", value.itemsPerSecond)
                    message += remaining(Double(value.count - value.finished) / value.itemsPerSecond)
                }
            }
        }
        status.stringValue = message
        status.toolTip = message
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    private func remaining(_ seconds: Double) -> String {
        guard seconds < 365 * 86_400 else { return "More than a year remaining" }
        return seconds < 1 ? "Less than a second remaining" : (Self.duration.string(from: ceil(seconds)) ?? "") + " left"
    }
}
