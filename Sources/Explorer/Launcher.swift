import AppKit
import ExplorerHotKey

/// The app owns its shortcut while running. When explicitly requested, it
/// hands the shortcut to a small, visible menu-bar app on Quit.
@MainActor final class LauncherControl {
    private var key: GlobalShortcut?
    private var retry: DispatchWorkItem?
    private let enabledKey = "globalShortcutEnabled"
    private let afterQuitKey = "shortcutAfterQuit"
    private var enabled: Bool {
        get { (UserDefaults.standard.object(forKey: enabledKey) as? Bool) ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }
    private var afterQuit: Bool {
        get { UserDefaults.standard.bool(forKey: afterQuitKey) }
        set { UserDefaults.standard.set(newValue, forKey: afterQuitKey) }
    }
    private var helper: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ExplorerLauncher")
    }
    private let option = NSMenuItem()
    private let background = NSMenuItem()
    var showExplorer: (() -> Void)?
    private var binding = Shortcuts.settings.launcher
    private var code: UInt32 { binding.carbonCode }
    private var modifiers: UInt32 { binding.carbonModifiers }
    private var title: String { binding.display }

    /// Reserve the new chord before releasing the old one. If the launcher
    /// is disabled, keep it disabled and register only when explicitly enabled.
    func changeShortcut(_ next: ShortcutBinding) throws {
        guard next != binding else { return }
        var replacement: GlobalShortcut?
        if enabled {
            replacement = GlobalShortcut(code: next.carbonCode, modifiers: next.carbonModifiers) { [weak self] in
                self?.showExplorer?()
            }
            if replacement == nil {
                throw ShortcutProblem(next.display + " is unavailable on this Mac. Choose another global shortcut.")
            }
        }
        retry?.cancel()
        binding = next
        key = replacement
        updateMenu()
    }

    func setup() {
        if let id = Bundle.main.bundleIdentifier {
            DistributedNotificationCenter.default().postNotificationName(Notification.Name(id + ".launcherStop"),
                object: nil, userInfo: nil, deliverImmediately: true)
        }
        register()
    }

    func register() {
        retry?.cancel()
        key = nil
        if enabled {
            key = GlobalShortcut(code: code, modifiers: modifiers) { [weak self] in self?.showExplorer?() }
            if key == nil {
                // The helper may still be handing the hot key back during launch.
                let attempt = DispatchWorkItem { [weak self] in
                    guard let self, enabled else { return }
                    key = GlobalShortcut(code: code, modifiers: modifiers) { [weak self] in self?.showExplorer?() }
                    updateMenu()
                }
                retry = attempt
                DispatchQueue.main.asyncAfter(deadline: .now()+0.6, execute: attempt)
            }
        }
        updateMenu()
    }

    func commands() -> [NSMenuItem] {
        option.target = self
        option.action = #selector(toggleShortcut)
        background.target = self
        background.action = #selector(toggleBackground)
        updateMenu()
        return [option, background]
    }

    private func updateMenu() {
        option.title = "Global Shortcut  " + title + (enabled && key == nil ? " (unavailable)" : "")
        option.state = enabled ? .on : .off
        background.title = "Keep Shortcut in Menu Bar After Quit"
        background.state = afterQuit ? .on : .off
        background.isEnabled = key != nil && FileManager.default.isExecutableFile(atPath: helper.path)
    }

    @objc private func toggleShortcut() {
        enabled.toggle()
        register()
    }
    @objc private func toggleBackground() {
        afterQuit.toggle()
        updateMenu()
    }

    func stop() {
        retry?.cancel()
        let handOff = key != nil && afterQuit
        key = nil
        guard handOff, FileManager.default.isExecutableFile(atPath: helper.path) else { return }
        let process = Process()
        process.executableURL = helper
        process.arguments = [String(code), String(modifiers), title]
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { NSLog("File Explorer launcher: %@", error.localizedDescription) }
    }
}
