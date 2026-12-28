import AppKit
import Carbon.HIToolbox
import ExplorerHotKey
import XCTest
@testable import Explorer

final class ShortcutsTests: XCTestCase {
    func testDefaultsProvideUniqueRoutesAndRetainMacAndWindowsAliases() throws {
        let settings = ShortcutSettings()
        var seen = Set<ShortcutBinding>()
        for command in ShortcutCommand.allCases {
            for binding in settings.bindings(command) {
                try binding.validate(for: command)
                XCTAssertTrue(seen.insert(binding).inserted)
                let expected: ShortcutCommand? = command == .launcher ? nil : command
                XCTAssertEqual(settings.match(binding, editing: false), expected)
            }
        }
        XCTAssertEqual(settings.match(.init("F2"), editing: false), .rename)
        XCTAssertEqual(settings.match(.init("F3"), editing: false), .find)
        XCTAssertEqual(settings.match(.init("F4"), editing: false), .address)
        XCTAssertEqual(settings.match(.init("F5"), editing: false), .refresh)
        XCTAssertEqual(settings.match(.init("F6"), editing: false), .switchPane)
        XCTAssertEqual(settings.match(.init("←", .option), editing: false), .back)
        for modifier: NSEvent.ModifierFlags in [.control, .command] {
            XCTAssertEqual(settings.match(.init("T", modifier), editing: false), .newTab)
            XCTAssertEqual(settings.match(.init("S", [modifier, .shift]), editing: false), .split)
            XCTAssertEqual(settings.match(.init("R", [modifier, .shift]), editing: false), .batchRename)
            XCTAssertEqual(settings.match(.init("F", modifier), editing: true), .find)
            XCTAssertNil(settings.match(.init("Delete", modifier), editing: true))
        }
        XCTAssertNil(settings.match(.init("F2"), editing: true))
    }

    func testReassignmentReleasesAliasesAndResetIsAtomic() throws {
        var settings = ShortcutSettings()
        let custom = ShortcutBinding("K", [.option, .command])
        try settings.assign(custom, to: .refresh)
        XCTAssertEqual(settings.match(custom, editing: false), .refresh)
        for binding in ShortcutCommand.refresh.defaults { XCTAssertNil(settings.match(binding, editing: false)) }
        try settings.assign(.init("F5"), to: .compare)
        XCTAssertThrowsError(try settings.reset(.refresh))
        XCTAssertEqual(settings.match(.init("F5"), editing: false), .compare)
        XCTAssertEqual(settings.match(custom, editing: false), .refresh)
        try settings.assign(nil, to: .compare)
        try settings.reset(.refresh)
        XCTAssertEqual(settings.bindings(.refresh), ShortcutCommand.refresh.defaults)
        XCTAssertNil(settings.match(custom, editing: false))
    }

    func testRejectsCollisionsWithAliasesFixedKeysAndLauncher() throws {
        var settings = ShortcutSettings()
        for attempted in [
            ShortcutBinding("E", .control), .init("F3"), .init("J"), .init("Q", .command),
            .init("V", .control), .init("Z", [.command, .shift]), .init("M", .command),
            .init("3", [.control, .shift]), .init("E", [.option, .command]), .init("unknown", .command)
        ] {
            XCTAssertThrowsError(try settings.assign(attempted, to: .rename))
        }
        XCTAssertThrowsError(try settings.assign(nil, to: .launcher))
        XCTAssertThrowsError(try settings.assign(.init("K", .command), to: .launcher))
        XCTAssertEqual(settings.bindings(.rename), [.init("F2")])
    }

    func testLauncherSharesKeyCodesWithTheExistingGlobalRegistration() throws {
        var settings = ShortcutSettings()
        XCTAssertEqual(settings.launcher.carbonCode, GlobalShortcut.defaultCode)
        XCTAssertEqual(settings.launcher.carbonModifiers, GlobalShortcut.defaultModifiers)
        XCTAssertEqual(settings.launcher.display, "⌥⌘E")
        let candidate = ShortcutBinding("K", [.control, .shift, .option])
        try settings.assign(candidate, to: .launcher)
        XCTAssertEqual(settings.launcher.carbonCode, UInt32(kVK_ANSI_K))
        XCTAssertEqual(settings.launcher.carbonModifiers, UInt32(controlKey | shiftKey | optionKey))
        XCTAssertNil(settings.match(candidate, editing: false))
        XCTAssertThrowsError(try settings.assign(candidate, to: .compare))
        try settings.assign(.init("E", [.option, .command]), to: .compare)
    }

    func testExistingBindingsTakePrecedenceOverNewShelfAndInspectorDefaults() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let previous = ["Rename": [ShortcutBinding("B", .control)],
                        "Compare Folders…": [ShortcutBinding("P", [.option, .shift])],
                        "Refresh": [ShortcutBinding("F9")]]
        defaults.set(try JSONEncoder().encode(previous), forKey: ShortcutSettings.preferenceKey)
        let migrated = ShortcutSettings.read(defaults)
        XCTAssertEqual(migrated.match(.init("B", .control), editing: false), .rename)
        XCTAssertEqual(migrated.match(.init("B", .command), editing: false), .shelf)
        XCTAssertEqual(migrated.match(.init("F9"), editing: false), .refresh)
        XCTAssertEqual(migrated.match(.init("P", [.option, .shift]), editing: false), .compare)
        XCTAssertTrue(migrated.bindings(.inspector).isEmpty)
    }

    func testPreferencesRoundTripAndClearWithRestoreDefaults() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var draft = ShortcutSettings()
        let chord = ShortcutBinding("F9")
        try draft.assign(nil, to: .refresh)
        try draft.assign(chord, to: .copyAcross)
        try draft.assign(.init("B", [.control, .option]), to: .launcher)
        XCTAssertNil(ShortcutSettings.read(defaults).match(chord, editing: false))
        try draft.save(defaults)
        let loaded = ShortcutSettings.read(defaults)
        XCTAssertEqual(loaded.match(chord, editing: false), .copyAcross)
        XCTAssertEqual(loaded.launcher, draft.launcher)
        XCTAssertTrue(loaded.bindings(.refresh).isEmpty)
        defaults.set(Data("broken".utf8), forKey: ShortcutSettings.preferenceKey)
        XCTAssertEqual(ShortcutSettings.read(defaults).bindings(.refresh), ShortcutCommand.refresh.defaults)
        try ShortcutSettings().save(defaults)
        XCTAssertNil(defaults.object(forKey: ShortcutSettings.preferenceKey))
    }

    @MainActor func testEventConversionStripsCapsLockAndFunctionFlags() throws {
        _ = NSApplication.shared
        let settings = ShortcutSettings()
        var codes = Set<UInt32>()
        for name in ShortcutBinding.keys {
            let binding = ShortcutBinding(name, [.control, .option])
            XCTAssertTrue(codes.insert(binding.carbonCode).inserted)
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [.capsLock, .function, .control, .option], timestamp: 0,
                windowNumber: 0, context: nil, characters: binding.equivalent,
                charactersIgnoringModifiers: binding.equivalent, isARepeat: false, keyCode: UInt16(binding.carbonCode)))
            XCTAssertEqual(ShortcutBinding(event: event), binding)
        }
        let f2 = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .function,
            timestamp: 0, windowNumber: 0, context: nil, characters: "\u{f705}",
            charactersIgnoringModifiers: "\u{f705}", isARepeat: false, keyCode: 120))
        let result = try XCTUnwrap(ShortcutBinding(event: f2))
        XCTAssertEqual(result.equivalent, "\u{f705}")
        XCTAssertEqual(settings.match(result, editing: false), .rename)
    }

    @MainActor func testMenuUpdatesPrimaryShortcutsWithoutInterferingWithTextCommands() {
        _ = NSApplication.shared
        let workspace = ActionItem("Refresh") {}
        let menu = NSMenu([workspace])
        let spaces = Workspaces()
        menu.delegate = spaces
        withExtendedLifetime(spaces) { _ = Shortcuts.updateMenu(menu) }
        XCTAssertTrue(workspace.keyEquivalent.isEmpty)
        let rename = ActionItem("Rename") {}
        let preview = ActionItem("Preview pane") {}
        let copy = ActionItem("Copy", key: "c") {}
        Shortcuts.updateMenu(NSMenu([rename, preview, copy]))
        XCTAssertEqual(rename.keyEquivalent, Shortcuts.settings.bindings(.rename).first?.equivalent ?? "")
        XCTAssertEqual(preview.keyEquivalentModifierMask, Shortcuts.settings.bindings(.preview).first?.modifiers ?? [])
        XCTAssertEqual(copy.keyEquivalent, "c")
        XCTAssertEqual(copy.keyEquivalentModifierMask, .command)
    }
}
