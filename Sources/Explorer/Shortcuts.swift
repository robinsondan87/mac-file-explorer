import AppKit
import Carbon.HIToolbox

enum ShortcutCommand: String, CaseIterable {
    case launcher = "Global Shortcut"
    case newWindow = "New Window", newTab = "New Tab", closeTab = "Close Tab"
    case reopenTab = "Reopen Closed Tab"
    case nextTab = "Next Tab", previousTab = "Previous Tab", openFolder = "Open Folder…"
    case back = "Back", forward = "Forward", up = "Up", address = "Address"
    case find = "Find", refresh = "Refresh", home = "Home", computer = "This Mac"
    case newFolder = "New Folder…", newDocument = "New Text Document…"
    case rename = "Rename", batchRename = "Batch Rename…", properties = "Properties"
    case trash = "Move to Trash…", copyPath = "Copy as Path", compare = "Compare Folders…"
    case split = "Toggle Dual Panes", switchPane = "Switch Pane"
    case copyAcross = "Copy to Other Pane", moveAcross = "Move to Other Pane"
    case inspector = "Toggle Details Pane", stage = "Add to Shelf", shelf = "File Shelf…"
    case preview = "Toggle Preview Pane", hidden = "Show Hidden Items"
    case icons = "Large Icons", list = "List", details = "Details", tiles = "Tiles", content = "Content"

    var defaults: [ShortcutBinding] {
        func both(_ name: String, shift: Bool = false) -> [ShortcutBinding] {
            [ShortcutBinding(name, shift ? [.command, .shift] : .command),
             ShortcutBinding(name, shift ? [.control, .shift] : .control)]
        }
        switch self {
        case .launcher: return [.init("E", [.option, .command])]
        case .newWindow: return both("N")
        case .newTab: return both("T")
        case .openFolder: return both("O")
        case .newFolder: return both("N", shift: true)
        case .reopenTab: return both("T", shift: true)
        case .closeTab: return both("W")
        case .nextTab: return [.init("Tab", .control)]
        case .previousTab: return [.init("Tab", [.control, .shift])]
        case .back: return both("[") + [.init("←", .option)]
        case .forward: return both("]") + [.init("→", .option)]
        case .up: return [.init("↑", .option)]
        case .address: return both("L") + [.init("D", .option), .init("F4")]
        case .find: return both("F") + both("E") + [.init("F3")]
        case .refresh: return both("R") + [.init("F5")]
        case .rename: return [.init("F2")]
        case .batchRename: return both("R", shift: true)
        case .properties: return both("I") + [.init("Return", .option)]
        case .trash: return both("Delete")
        case .copyPath: return both("C", shift: true)
        case .split: return both("S", shift: true)
        case .switchPane: return [.init("F6")]
        case .inspector: return [.init("P", [.option, .shift])]
        case .stage: return both("B", shift: true)
        case .shelf: return both("B")
        case .preview: return [.init("P", .option)]
        case .hidden: return both(".", shift: true)
        case .icons: return [.init("1", .command)]
        case .details: return [.init("2", .command)]
        case .newDocument, .home, .computer, .compare, .copyAcross, .moveAcross, .list, .tiles, .content: return []
        }
    }
}

struct ShortcutBinding: Codable, Hashable {
    static let modifiers: NSEvent.ModifierFlags = [.command, .control, .shift, .option]
    // The launcher registers physical key codes. Use the same key positions
    // for local events and keep AppKit menu equivalents alongside them.
    private static let codes: [String: UInt16] = [
        "A": 0, "S": 1, "D": 2, "F": 3, "H": 4, "G": 5, "Z": 6, "X": 7, "C": 8, "V": 9,
        "B": 11, "Q": 12, "W": 13, "E": 14, "R": 15, "Y": 16, "T": 17, "1": 18, "2": 19,
        "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28,
        "0": 29, "]": 30, "O": 31, "U": 32, "[": 33, "I": 34, "P": 35, "Return": 36,
        "L": 37, "J": 38, "K": 40, "N": 45, "M": 46, ".": 47, "Tab": 48, "Delete": 51,
        "F1": 122, "F2": 120, "F3": 99, "F4": 118, "F5": 96, "F6": 97, "F7": 98, "F8": 100,
        "F9": 101, "F10": 109, "F11": 103, "F12": 111, "F13": 105, "F14": 107, "F15": 113,
        "F16": 106, "F17": 64, "F18": 79, "F19": 80, "F20": 90,
        "←": 123, "→": 124, "↓": 125, "↑": 126
    ]
    private static let names = Dictionary(uniqueKeysWithValues: codes.map { ($1, $0) })
    static let keys = (1...20).map { "F\($0)" } + "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789[]-.=".map(String.init)
        + ["←", "→", "↑", "↓", "Tab", "Return", "Delete"]

    let key: String
    private let flags: UInt
    var modifiers: NSEvent.ModifierFlags { .init(rawValue: flags) }
    var carbonCode: UInt32 { UInt32(Self.codes[key]!) }
    var carbonModifiers: UInt32 {
        var result = 0
        if modifiers.contains(.control) { result |= controlKey }
        if modifiers.contains(.option) { result |= optionKey }
        if modifiers.contains(.shift) { result |= shiftKey }
        if modifiers.contains(.command) { result |= cmdKey }
        return UInt32(result)
    }
    var display: String {
        var result = ""
        if modifiers.contains(.control) { result += "⌃" }
        if modifiers.contains(.option) { result += "⌥" }
        if modifiers.contains(.shift) { result += "⇧" }
        if modifiers.contains(.command) { result += "⌘" }
        return result + key
    }
    private var functionNumber: Int? { key.hasPrefix("F") ? Int(key.dropFirst()) : nil }
    var equivalent: String {
        if let number = functionNumber { return String(UnicodeScalar(0xf703 + number)!) }
        switch key {
        case "Tab": return "\t"
        case "Return": return "\r"
        case "Delete": return "\u{8}"
        case "↑": return "\u{f700}"
        case "↓": return "\u{f701}"
        case "←": return "\u{f702}"
        case "→": return "\u{f703}"
        default: return key.lowercased()
        }
    }

    init(_ key: String, _ modifiers: NSEvent.ModifierFlags = []) {
        self.key = key
        flags = modifiers.rawValue
    }

    init?(event: NSEvent) {
        guard event.type == .keyDown, let key = Self.names[event.keyCode] else { return nil }
        self.init(key, event.modifierFlags.intersection(Self.modifiers))
    }

    /// Protect standard text editing, the fixed Explorer bindings and common
    /// macOS commands. Global availability is also checked at registration.
    func validate(for command: ShortcutCommand) throws {
        guard Self.codes[key] != nil, modifiers.isSubset(of: Self.modifiers) else {
            throw ShortcutProblem("Choose a supported shortcut.")
        }
        let commandKeys = modifiers.intersection([.control, .option, .command])
        guard !commandKeys.isEmpty || functionNumber != nil else {
            throw ShortcutProblem("Use Control, Option or Command with this key.")
        }
        if command == .launcher && commandKeys.rawValue.nonzeroBitCount < 2 {
            throw ShortcutProblem("Use at least two of Control, Option and Command for the global shortcut.")
        }
        if Self.reserved.contains(self) {
            throw ShortcutProblem(display + " is reserved for editing, navigation or macOS.")
        }
    }

    private static let reserved: Set<ShortcutBinding> = {
        var keys: Set<ShortcutBinding> = [
            .init("Q", .command), .init("M", .command), .init("H", .command),
            .init("H", [.option, .command]), .init("H", [.shift, .command]),
            .init("L", [.option, .command]), .init("W", [.command, .shift]),
            .init("Q", [.control, .command]), .init("F", [.control, .command]),
            .init("Tab", .command), .init("Tab", [.command, .shift]),
            .init("←", .control), .init("→", .control)
        ]
        for modifier: NSEvent.ModifierFlags in [.command, .control] {
            for key in ["A", "C", "X", "V", "Y", "Z", "↑", "↓"] { keys.insert(.init(key, modifier)) }
            for key in ["Z", "1", "2", "3", "4", "5", "6", "7", "8"] { keys.insert(.init(key, [modifier, .shift])) }
        }
        return keys
    }()
}

struct ShortcutProblem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// The editor works on a value copy. Only Save commits it. Empty overrides
/// mean an explicitly cleared shortcut, distinct from the factory bindings.
struct ShortcutSettings {
    static let preferenceKey = "explorerKeyboardShortcuts.v1"
    private var overrides: [String: [ShortcutBinding]] = [:]
    private var actions: [ShortcutBinding: ShortcutCommand] = [:]
    var launcher: ShortcutBinding { bindings(.launcher)[0] }

    init() { try? rebuild() }
    func bindings(_ command: ShortcutCommand) -> [ShortcutBinding] {
        overrides[command.rawValue] ?? command.defaults
    }
    func match(_ binding: ShortcutBinding, editing: Bool) -> ShortcutCommand? {
        guard let command = actions[binding], command != .launcher else { return nil }
        if editing && (binding.modifiers.isEmpty || command == .trash) { return nil }
        return command
    }

    private mutating func rebuild() throws {
        var result: [ShortcutBinding: ShortcutCommand] = [:]
        for command in ShortcutCommand.allCases {
            if let assigned = overrides[command.rawValue], assigned.count > 1 || (command == .launcher && assigned.isEmpty) {
                throw ShortcutProblem("Choose one shortcut for " + command.rawValue + ".")
            }
            for binding in bindings(command) {
                try binding.validate(for: command)
                guard result[binding] == nil else {
                    throw ShortcutProblem(binding.display + " is already assigned.")
                }
                result[binding] = command
            }
        }
        actions = result
    }

    mutating func assign(_ binding: ShortcutBinding?, to command: ShortcutCommand) throws {
        try change(command, to: binding.map { [$0] } ?? [])
    }
    mutating func reset(_ command: ShortcutCommand) throws { try change(command, to: nil) }
    private mutating func change(_ command: ShortcutCommand, to new: [ShortcutBinding]?) throws {
        for key in new ?? command.defaults {
            try key.validate(for: command)
            if let existing = actions[key], existing != command {
                throw ShortcutProblem(key.display + " is already used by " + existing.rawValue + ".")
            }
        }
        var draft = self
        draft.overrides[command.rawValue] = new
        try draft.rebuild()
        self = draft
    }

    static func read(_ defaults: UserDefaults = .standard) -> Self {
        var settings = Self()
        guard let data = defaults.data(forKey: preferenceKey),
              let saved = try? JSONDecoder().decode([String: [ShortcutBinding]].self, from: data) else { return settings }
        settings.overrides = saved
        // A shortcut assigned in an older version takes precedence over a
        // newly introduced default. Keep the remaining alias when possible.
        let used = Set(saved.values.flatMap { $0 })
        for command in [ShortcutCommand.inspector, .stage, .shelf] where saved[command.rawValue] == nil {
            let free = command.defaults.filter { !used.contains($0) }
            if free.count != command.defaults.count { settings.overrides[command.rawValue] = free }
        }
        do { try settings.rebuild(); return settings } catch { return Self() }
    }
    func save(_ defaults: UserDefaults = .standard) throws {
        if overrides.isEmpty { defaults.removeObject(forKey: Self.preferenceKey) }
        else { defaults.set(try JSONEncoder().encode(overrides), forKey: Self.preferenceKey) }
    }
}

@MainActor enum Shortcuts {
    private(set) static var settings = ShortcutSettings.read()
    static let didChange = Notification.Name("Explorer.shortcutsChanged")

    static func tip(_ title: String, _ command: ShortcutCommand) -> String {
        let bindings = settings.bindings(command).map(\.display)
        return bindings.isEmpty ? title : title + "  " + bindings.joined(separator: " · ")
    }

    static func edit(launcher: LauncherControl) {
        var draft = settings
        var errorMessage: String?
        while let value = ShortcutsDialogue(draft, error: errorMessage).run() {
            do {
                try launcher.changeShortcut(value.launcher)
                try value.save()
                settings = value
                if let menu = NSApp.mainMenu { updateMenu(menu) }
                NotificationCenter.default.post(name: didChange, object: nil)
                return
            } catch {
                try? launcher.changeShortcut(settings.launcher)
                draft = value
                errorMessage = error.localizedDescription
            }
        }
    }

    static func match(_ event: NSEvent, editing: Bool) -> ShortcutCommand? {
        guard let key = ShortcutBinding(event: event) else { return nil }
        return settings.match(key, editing: editing)
    }

    @discardableResult static func apply(_ command: ShortcutCommand, to item: NSMenuItem) -> NSMenuItem {
        let binding = settings.bindings(command).first
        item.keyEquivalent = binding?.equivalent ?? ""
        item.keyEquivalentModifierMask = binding?.modifiers ?? []
        return item
    }

    @discardableResult static func updateMenu(_ menu: NSMenu) -> NSMenu {
        // User-supplied workspace names can coincide with command titles.
        if menu.delegate is Workspaces { return menu }
        let aliases: [String: ShortcutCommand] = [
            "folder": .newFolder, "text document": .newDocument, "move to trash": .trash,
            "dual panes": .split, "preview pane": .preview, "details pane": .inspector,
            "hidden items": .hidden, "copy folder path": .copyPath
        ]
        for item in menu.items {
            if let sub = item.submenu {
                if menu === NSApp.mainMenu || item.title.isEmpty { updateMenu(sub) }
                continue
            }
            guard item is ActionItem else { continue }
            let name = item.title.lowercased()
            if let command = aliases[name] ?? ShortcutCommand.allCases.first(where: { $0.rawValue.lowercased() == name }) {
                apply(command, to: item)
            }
        }
        return menu
    }
}
