import AppKit

/// View-wide options apply to all panes, including already open windows.
enum BrowserOption: String, CaseIterable {
    case checkboxes = "Item check boxes"
    case extensions = "File name extensions"
    case windowsMouse = "Windows mouse controls"

    static let changed = Notification.Name("Explorer.browserOptionsChanged")
    private var key: String { "Explorer.view." + String(describing: self) }
    func enabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? (self != .checkboxes)
    }
    func toggle(in defaults: UserDefaults = .standard) {
        defaults.set(!enabled(in: defaults), forKey: key)
        NotificationCenter.default.post(name: Self.changed, object: defaults)
    }
}

extension FileItem {
    /// Keep the complete name in the model, rename field, drag and tooltip.
    func label(showExtensions: Bool) -> String {
        guard !showExtensions, !isFolder, !url.pathExtension.isEmpty else { return name }
        let stem = (name as NSString).deletingPathExtension
        return stem.isEmpty ? name : stem
    }
}

/// A native check box so mouse, keyboard and assistive actions agree. Reuse
/// is keyed by URL, never by a row that might have moved during a refresh.
final class SelectionCheck: NSButton {
    private weak var browser: FileBrowser?
    private var item: URL?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setButtonType(.switch)
        title = ""
        target = self
        action = #selector(toggle)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ file: FileItem, browser: FileBrowser, selected: Bool) {
        self.browser = browser
        item = file.url
        state = selected ? .on : .off
        setAccessibilityLabel("Select " + file.name)
        toolTip = "Select " + file.name
    }

    @objc private func toggle() {
        guard let browser, let item, let index = browser.items.firstIndex(where: { $0.url == item }) else { return }
        browser.toggleSelection(index)
    }
}

/// Schedule in tracking mode too. Repeated validation callbacks for a
/// stationary pointer must not keep restarting the timer.
@MainActor
final class DragSpring {
    private var timer: Timer?
    private var target: URL?
    private var sequence: Int?
    private let delay: TimeInterval

    init(delay: TimeInterval = 0.75) { self.delay = delay }

    func cancel() {
        timer?.invalidate()
        timer = nil
        target = nil
        sequence = nil
    }

    func update(_ info: NSDraggingInfo, to url: URL?, activate: @escaping () -> Void) {
        update(sequence: info.draggingSequenceNumber, to: url, activate: activate)
    }

    func update(sequence: Int, to url: URL?, activate: @escaping () -> Void) {
        guard self.sequence != sequence || url != target else { return }
        cancel()
        guard let url else { return }
        target = url
        self.sequence = sequence
        let pending = Timer(timeInterval: delay, repeats: false) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.timer === timer else { return }
                self.timer = nil
                activate()
            }
        }
        timer = pending
        RunLoop.main.add(pending, forMode: .common)
    }
}
