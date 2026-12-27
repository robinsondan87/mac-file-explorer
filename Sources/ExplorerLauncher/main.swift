import AppKit
import ExplorerHotKey

/// Opt-in, login-session-only companion. It exists only while the main app
/// is quit, and has a visible menu with an explicit Quit command.
@MainActor final class ShortcutLauncher: NSObject, NSApplicationDelegate {
    private var key: GlobalShortcut?
    private var status: NSStatusItem?
    private let parent = Bundle.main.executableURL!.deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let id = Bundle(url: parent)?.bundleIdentifier,
              CommandLine.arguments.count == 4,
              let code = UInt32(CommandLine.arguments[1]), let flags = UInt32(CommandLine.arguments[2]) else {
            NSApp.terminate(nil)
            return
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(quit),
            name: Notification.Name(id + ".launcherStop"), object: nil)
        key = GlobalShortcut(code: code, modifiers: flags) { [weak self] in self?.launch() }
        guard key != nil else { NSApp.terminate(nil); return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "folder.badge.gearshape", accessibilityDescription: "File Explorer launcher")
        item.button?.toolTip = "File Explorer  " + CommandLine.arguments[3]
        let menu = NSMenu()
        let open = menu.addItem(withTitle: "Open File Explorer  " + CommandLine.arguments[3], action: #selector(launch), keyEquivalent: "")
        open.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Shortcut Launcher", action: #selector(quit), keyEquivalent: "").target = self
        item.menu = menu
        status = item
    }

    @objc private func launch() {
        NSWorkspace.shared.openApplication(at: parent, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { DispatchQueue.main.async { NSApp.presentError(error) } }
        }
    }
    @objc private func quit() { key = nil; NSApp.terminate(nil) }
}

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = ShortcutLauncher()
    application.setActivationPolicy(.accessory)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
}
