import Foundation
import SwiftUI
import UIKit

/// Canonical key representation for configurable Spiti+ keyboard shortcuts.
enum HotkeyKey: Equatable, Hashable, Sendable {
    case character(String)
    case leftArrow
    case rightArrow
    case upArrow
    case downArrow
    case returnKey
    case tab
    case space
    case delete
    case forwardDelete
    case home
    case end
    case pageUp
    case pageDown
    case function(Int) // 1...12

    init?(storageValue: String) {
        let trimmed = storageValue.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed {
        case "leftArrow": self = .leftArrow
        case "rightArrow": self = .rightArrow
        case "upArrow": self = .upArrow
        case "downArrow": self = .downArrow
        case "return": self = .returnKey
        case "tab": self = .tab
        case "space": self = .space
        case "delete": self = .delete
        case "forwardDelete": self = .forwardDelete
        case "home": self = .home
        case "end": self = .end
        case "pageUp": self = .pageUp
        case "pageDown": self = .pageDown
        default:
            if trimmed.hasPrefix("f"),
               let number = Int(trimmed.dropFirst()),
               (1...12).contains(number) {
                self = .function(number)
                return
            }
            guard trimmed.count == 1,
                  let scalar = trimmed.unicodeScalars.first,
                  !CharacterSet.controlCharacters.contains(scalar)
            else {
                return nil
            }
            self = .character(trimmed.lowercased())
        }
    }

    var storageValue: String {
        switch self {
        case .character(let ch): return ch.lowercased()
        case .leftArrow: return "leftArrow"
        case .rightArrow: return "rightArrow"
        case .upArrow: return "upArrow"
        case .downArrow: return "downArrow"
        case .returnKey: return "return"
        case .tab: return "tab"
        case .space: return "space"
        case .delete: return "delete"
        case .forwardDelete: return "forwardDelete"
        case .home: return "home"
        case .end: return "end"
        case .pageUp: return "pageUp"
        case .pageDown: return "pageDown"
        case .function(let n): return "f\(n)"
        }
    }

    var isFunctionKey: Bool {
        if case .function = self { return true }
        return false
    }

    var displaySymbol: String {
        switch self {
        case .character(let ch): return ch.uppercased()
        case .leftArrow: return "←"
        case .rightArrow: return "→"
        case .upArrow: return "↑"
        case .downArrow: return "↓"
        case .returnKey: return "↩"
        case .tab: return "⇥"
        case .space: return "Space"
        case .delete: return "⌫"
        case .forwardDelete: return "⌦"
        case .home: return "↖"
        case .end: return "↘"
        case .pageUp: return "⇞"
        case .pageDown: return "⇟"
        case .function(let n): return "F\(n)"
        }
    }

    var accessibilityName: String {
        switch self {
        case .character(let ch):
            switch ch {
            case ",": return "Comma"
            case ".": return "Period"
            case "[": return "Left Bracket"
            case "]": return "Right Bracket"
            case "/": return "Slash"
            case "\\": return "Backslash"
            case ";": return "Semicolon"
            case "'": return "Apostrophe"
            case "-": return "Minus"
            case "=": return "Equals"
            case "`": return "Grave"
            default: return ch.uppercased()
            }
        case .leftArrow: return "Left Arrow"
        case .rightArrow: return "Right Arrow"
        case .upArrow: return "Up Arrow"
        case .downArrow: return "Down Arrow"
        case .returnKey: return "Return"
        case .tab: return "Tab"
        case .space: return "Space"
        case .delete: return "Delete"
        case .forwardDelete: return "Forward Delete"
        case .home: return "Home"
        case .end: return "End"
        case .pageUp: return "Page Up"
        case .pageDown: return "Page Down"
        case .function(let n): return "F\(n)"
        }
    }

    var keyEquivalent: KeyEquivalent? {
        switch self {
        case .character(let ch):
            guard let first = ch.first else { return nil }
            return KeyEquivalent(first)
        case .leftArrow: return .leftArrow
        case .rightArrow: return .rightArrow
        case .upArrow: return .upArrow
        case .downArrow: return .downArrow
        case .returnKey: return .return
        case .tab: return .tab
        case .space: return .space
        case .delete: return .delete
        case .forwardDelete: return .deleteForward
        case .home: return .home
        case .end: return .end
        case .pageUp: return .pageUp
        case .pageDown: return .pageDown
        case .function(let n):
            guard (1...12).contains(n),
                  let scalar = UnicodeScalar(0xF704 + (n - 1))
            else { return nil }
            return KeyEquivalent(Character(scalar))
        }
    }

    var uiKeyCommandInput: String {
        switch self {
        case .character(let ch): return ch
        case .leftArrow: return UIKeyCommand.inputLeftArrow
        case .rightArrow: return UIKeyCommand.inputRightArrow
        case .upArrow: return UIKeyCommand.inputUpArrow
        case .downArrow: return UIKeyCommand.inputDownArrow
        case .returnKey: return "\r"
        case .tab: return "\t"
        case .space: return " "
        case .delete: return "\u{8}"
        case .forwardDelete: return UIKeyCommand.inputDelete
        case .home: return UIKeyCommand.inputHome
        case .end: return UIKeyCommand.inputEnd
        case .pageUp: return UIKeyCommand.inputPageUp
        case .pageDown: return UIKeyCommand.inputPageDown
        case .function(let n):
            switch n {
            case 1: return UIKeyCommand.f1
            case 2: return UIKeyCommand.f2
            case 3: return UIKeyCommand.f3
            case 4: return UIKeyCommand.f4
            case 5: return UIKeyCommand.f5
            case 6: return UIKeyCommand.f6
            case 7: return UIKeyCommand.f7
            case 8: return UIKeyCommand.f8
            case 9: return UIKeyCommand.f9
            case 10: return UIKeyCommand.f10
            case 11: return UIKeyCommand.f11
            case 12: return UIKeyCommand.f12
            default: return ""
            }
        }
    }

    static func from(uiKey: UIKey) -> HotkeyKey? {
        switch uiKey.keyCode {
        case .keyboardLeftArrow: return .leftArrow
        case .keyboardRightArrow: return .rightArrow
        case .keyboardUpArrow: return .upArrow
        case .keyboardDownArrow: return .downArrow
        case .keyboardReturnOrEnter, .keypadEnter: return .returnKey
        case .keyboardTab: return .tab
        case .keyboardSpacebar: return .space
        case .keyboardDeleteOrBackspace: return .delete
        case .keyboardDeleteForward: return .forwardDelete
        case .keyboardHome: return .home
        case .keyboardEnd: return .end
        case .keyboardPageUp: return .pageUp
        case .keyboardPageDown: return .pageDown
        case .keyboardF1: return .function(1)
        case .keyboardF2: return .function(2)
        case .keyboardF3: return .function(3)
        case .keyboardF4: return .function(4)
        case .keyboardF5: return .function(5)
        case .keyboardF6: return .function(6)
        case .keyboardF7: return .function(7)
        case .keyboardF8: return .function(8)
        case .keyboardF9: return .function(9)
        case .keyboardF10: return .function(10)
        case .keyboardF11: return .function(11)
        case .keyboardF12: return .function(12)
        case .keyboardLeftControl, .keyboardRightControl,
             .keyboardLeftShift, .keyboardRightShift,
             .keyboardLeftAlt, .keyboardRightAlt,
             .keyboardLeftGUI, .keyboardRightGUI,
             .keyboardCapsLock, .keyboardEscape:
            return nil
        default:
            let raw = uiKey.charactersIgnoringModifiers.lowercased()
            guard raw.count == 1,
                  let scalar = raw.unicodeScalars.first,
                  !CharacterSet.controlCharacters.contains(scalar),
                  !CharacterSet.whitespacesAndNewlines.contains(scalar)
            else {
                return nil
            }
            return .character(raw)
        }
    }
}

extension HotkeyKey: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = HotkeyKey(storageValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported hotkey key '\(raw)'"
            )
        }
        self = parsed
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(storageValue)
    }
}

struct HotkeyModifiers: OptionSet, Hashable, Sendable {
    let rawValue: Int

    static let control = HotkeyModifiers(rawValue: 1 << 0)
    static let option  = HotkeyModifiers(rawValue: 1 << 1)
    static let shift   = HotkeyModifiers(rawValue: 1 << 2)
    static let command = HotkeyModifiers(rawValue: 1 << 3)

    var hasPrimaryModifier: Bool {
        contains(.command) || contains(.control) || contains(.option)
    }

    var eventModifiers: EventModifiers {
        var result: EventModifiers = []
        if contains(.control) { result.insert(.control) }
        if contains(.option) { result.insert(.option) }
        if contains(.shift) { result.insert(.shift) }
        if contains(.command) { result.insert(.command) }
        return result
    }

    var uiKeyModifierFlags: UIKeyModifierFlags {
        var result: UIKeyModifierFlags = []
        if contains(.control) { result.insert(.control) }
        if contains(.option) { result.insert(.alternate) }
        if contains(.shift) { result.insert(.shift) }
        if contains(.command) { result.insert(.command) }
        return result
    }

    init(rawValue: Int) {
        self.rawValue = rawValue
    }

    init(uiFlags: UIKeyModifierFlags) {
        var result: HotkeyModifiers = []
        if uiFlags.contains(.control) { result.insert(.control) }
        if uiFlags.contains(.alternate) { result.insert(.option) }
        if uiFlags.contains(.shift) { result.insert(.shift) }
        if uiFlags.contains(.command) { result.insert(.command) }
        self = result
    }

    var displaySymbols: String {
        var out = ""
        if contains(.control) { out += "⌃" }
        if contains(.option) { out += "⌥" }
        if contains(.shift) { out += "⇧" }
        if contains(.command) { out += "⌘" }
        return out
    }

    var accessibilityNames: [String] {
        var out: [String] = []
        if contains(.control) { out.append("Control") }
        if contains(.option) { out.append("Option") }
        if contains(.shift) { out.append("Shift") }
        if contains(.command) { out.append("Command") }
        return out
    }
}

extension HotkeyModifiers: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let names = try container.decode([String].self)
        var flags: HotkeyModifiers = []
        for name in names {
            switch name.lowercased() {
            case "control", "ctrl": flags.insert(.control)
            case "option", "alt": flags.insert(.option)
            case "shift": flags.insert(.shift)
            case "command", "cmd": flags.insert(.command)
            default: break
            }
        }
        self = flags
    }

    func encode(to encoder: Encoder) throws {
        var names: [String] = []
        if contains(.control) { names.append("control") }
        if contains(.option) { names.append("option") }
        if contains(.shift) { names.append("shift") }
        if contains(.command) { names.append("command") }
        var container = encoder.singleValueContainer()
        try container.encode(names)
    }
}

struct HotkeyBinding: Codable, Equatable, Hashable, Sendable {
    let key: HotkeyKey
    let modifiers: HotkeyModifiers

    var isValidForAssignment: Bool {
        modifiers.hasPrimaryModifier || key.isFunctionKey
    }

    var swiftUIShortcut: KeyboardShortcut? {
        guard let equiv = key.keyEquivalent else { return nil }
        return KeyboardShortcut(equiv, modifiers: modifiers.eventModifiers)
    }

    var displayString: String {
        modifiers.displaySymbols + key.displaySymbol
    }

    var accessibilityLabel: String {
        (modifiers.accessibilityNames + [key.accessibilityName]).joined(separator: " ")
    }

    static func from(uiKey: UIKey) -> HotkeyBinding? {
        guard let key = HotkeyKey.from(uiKey: uiKey) else { return nil }
        let modifiers = HotkeyModifiers(uiFlags: uiKey.modifierFlags)
        let candidate = HotkeyBinding(key: key, modifiers: modifiers)
        return candidate.isValidForAssignment ? candidate : nil
    }
}

// MARK: - Keymap Override, Categories, Scope & Host Ownership

enum KeymapOverride: Codable, Equatable, Sendable {
    case custom(binding: HotkeyBinding, lastKnownTitle: String?)
    case unbound

    var binding: HotkeyBinding? {
        switch self {
        case .custom(let binding, _): return binding
        case .unbound: return nil
        }
    }

    var lastKnownTitle: String? {
        switch self {
        case .custom(_, let title): return title
        case .unbound: return nil
        }
    }
}

enum KeymapScope: String, Codable, Equatable, Hashable, Sendable {
    /// Active across the main app / menu bar.
    case global
    /// Active only while the Launcher sheet/palette is open.
    case launcher
}

/// Declares where a built-in command's shortcut is registered so `KeymapStore.customShortcutEntries`
/// never double-registers menu-owned, view-local, or launcher-scoped commands.
enum ShortcutHost: Equatable, Sendable {
    case menuBar
    case viewLocal
    case launcher
    case dynamicShortcutsMenu
}

struct BuiltInCommandDefinition: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let scope: KeymapScope
    let host: ShortcutHost
    let isMacOnly: Bool
    let macDefault: HotkeyBinding?
    let iPadDefault: HotkeyBinding?

    var target: CommandTarget {
        .command(id: id)
    }

    func defaultBinding(isMac: Bool) -> HotkeyBinding? {
        isMac ? macDefault : iPadDefault
    }
}

/// Single declarative table of launcher navigation keys, consumed by:
/// 1. `KeyCommandTextField.keyCommands`
/// 2. `KeymapStore.conflictingTarget(for:in:excluding:)` in `.launcher` scope
/// 3. `KeymapStore.activeBinding(for:isLauncherOpen:)` global suppression while Launcher is open
struct LauncherReservedKeys {
    enum Action: Equatable, Hashable, Sendable {
        case selectTab(LauncherTab)
        case moveUp
        case moveDown
        case shiftSubmit
        case dispositionSubmit(NavigationModifierAction)
    }

    struct Entry: Equatable, Sendable {
        let binding: HotkeyBinding
        let action: Action
        let title: String
    }

    static func entries(
        isMac: Bool,
        modifierMap: NavigationModifierMap = .defaults
    ) -> [Entry] {
        var list: [Entry] = [
            Entry(binding: HotkeyBinding(key: .character("1"), modifiers: .command), action: .selectTab(.pinned), title: "Launcher: Pinned Tab"),
            Entry(binding: HotkeyBinding(key: .character("2"), modifiers: .command), action: .selectTab(.recent), title: "Launcher: Recent Tab"),
            Entry(binding: HotkeyBinding(key: .character("3"), modifiers: .command), action: .selectTab(.commands), title: "Launcher: Commands Tab"),
            Entry(binding: HotkeyBinding(key: .character("4"), modifiers: .command), action: .selectTab(.paths), title: "Launcher: Paths Tab"),
            Entry(binding: HotkeyBinding(key: .character("p"), modifiers: .control), action: .moveUp, title: "Launcher: Previous Result"),
            Entry(binding: HotkeyBinding(key: .character("n"), modifiers: .control), action: .moveDown, title: "Launcher: Next Result"),
        ]
        if !isMac || modifierMap.action(for: .shift) == nil {
            list.append(Entry(
                binding: HotkeyBinding(key: .returnKey, modifiers: .shift),
                action: .shiftSubmit,
                title: "Launcher: Alternate Submit"
            ))
        }
        if isMac {
            for action in NavigationModifierAction.allCases {
                guard let mods = modifierMap.modifiers(for: action), !mods.isEmpty else { continue }
                list.append(Entry(
                    binding: HotkeyBinding(key: .returnKey, modifiers: mods),
                    action: .dispositionSubmit(action),
                    title: "Launcher: Open \(action.feedforwardSuffix)"
                ))
            }
        }
        return list
    }

    static func bindingSet(
        isMac: Bool,
        modifierMap: NavigationModifierMap = .defaults
    ) -> Set<HotkeyBinding> {
        Set(entries(isMac: isMac, modifierMap: modifierMap).map(\.binding))
    }

    static func reservedEntry(
        for binding: HotkeyBinding,
        isMac: Bool,
        modifierMap: NavigationModifierMap = .defaults
    ) -> Entry? {
        entries(isMac: isMac, modifierMap: modifierMap).first(where: { $0.binding == binding })
    }
}

/// Authoritative registry of built-in Spiti+ commands with default bindings and shortcut hosts.
enum CommandRegistry {
    static let builtIns: [BuiltInCommandDefinition] = [
        // General
        BuiltInCommandDefinition(
            id: CommandID.newNote, title: "New Note", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("n"), modifiers: .command),
            iPadDefault: HotkeyBinding(key: .character("n"), modifiers: .command)
        ),
        BuiltInCommandDefinition(
            id: CommandID.newTemplate, title: "New Template", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: nil, iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.newWindow, title: "New Window", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("n"), modifiers: [.command, .shift]),
            iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.openFolder, title: "Open Folder…", subtitle: "Open any local directory as a workspace",
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("o"), modifiers: [.command, .shift]),
            iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.saveNote, title: "Save Note", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("s"), modifiers: .command),
            iPadDefault: HotkeyBinding(key: .character("s"), modifiers: .command)
        ),
        BuiltInCommandDefinition(
            id: CommandID.insertInlineView, title: "Insert Inline View", subtitle: "Embed a live View in the current note",
            scope: .global, host: .viewLocal, isMacOnly: false,
            macDefault: nil, iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.insertKanbanColumn, title: "Insert Kanban Column", subtitle: "Embed a Kanban board column in the current note",
            scope: .global, host: .viewLocal, isMacOnly: false,
            macDefault: nil,
            iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.settings, title: "Settings", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character(","), modifiers: .command),
            iPadDefault: HotkeyBinding(key: .character(","), modifiers: .command)
        ),
        BuiltInCommandDefinition(
            id: CommandID.resetAllHotkeys, title: "Reset All Hotkeys", subtitle: "Restore all keyboard shortcuts to defaults",
            scope: .global, host: .dynamicShortcutsMenu, isMacOnly: false,
            macDefault: nil,
            iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.addDevice, title: "Add a Device", subtitle: "Create a pairing link for another device",
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: nil,
            iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.close, title: "Close", subtitle: "Pane, tab, or window",
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("w"), modifiers: .command),
            iPadDefault: nil
        ),

        // Search & Launcher
        BuiltInCommandDefinition(
            id: CommandID.launcher, title: "Launcher", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("p"), modifiers: .command),
            iPadDefault: HotkeyBinding(key: .character("p"), modifiers: .command)
        ),
        BuiltInCommandDefinition(
            id: CommandID.searchWorkspace, title: "Search Workspace", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("k"), modifiers: .command),
            iPadDefault: HotkeyBinding(key: .character("k"), modifiers: .command)
        ),
        BuiltInCommandDefinition(
            id: CommandID.findInAllNotes, title: "Find in All Notes", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("f"), modifiers: [.command, .shift]),
            iPadDefault: HotkeyBinding(key: .character("f"), modifiers: [.command, .shift])
        ),
        BuiltInCommandDefinition(
            id: CommandID.launcherTogglePin, title: "Pin Result in Launcher", subtitle: nil,
            scope: .launcher, host: .launcher, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("p"), modifiers: .option),
            iPadDefault: HotkeyBinding(key: .character("p"), modifiers: .option)
        ),
        BuiltInCommandDefinition(
            id: CommandID.launcherRecordHotkey, title: "Record Hotkey in Launcher", subtitle: "Assign shortcut to highlighted item",
            scope: .launcher, host: .launcher, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("k"), modifiers: [.command, .shift]),
            iPadDefault: HotkeyBinding(key: .character("k"), modifiers: [.command, .shift])
        ),
        BuiltInCommandDefinition(
            id: CommandID.launcherSavePreset, title: "Save Current Launcher View as Command…", subtitle: "Save tab, scope, and query as a reusable command",
            scope: .launcher, host: .launcher, isMacOnly: false,
            macDefault: nil,
            iPadDefault: nil
        ),

        // Navigation
        BuiltInCommandDefinition(
            id: CommandID.back, title: "Back", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("["), modifiers: .command),
            iPadDefault: HotkeyBinding(key: .character("["), modifiers: .command)
        ),
        BuiltInCommandDefinition(
            id: CommandID.forward, title: "Forward", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("]"), modifiers: .command),
            iPadDefault: HotkeyBinding(key: .character("]"), modifiers: .command)
        ),
        BuiltInCommandDefinition(
            id: CommandID.focusLocationBar, title: "Focus Location Bar", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("l"), modifiers: .command),
            iPadDefault: HotkeyBinding(key: .character("l"), modifiers: .command)
        ),
        BuiltInCommandDefinition(
            id: CommandID.toggleSidebar, title: "Toggle Sidebar", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("b"), modifiers: [.command, .shift]),
            iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.toggleProperties, title: "Toggle Properties", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("i"), modifiers: [.command, .option]),
            iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.toggleHiddenPaths, title: "Show Hidden Paths", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("."), modifiers: [.command, .shift]),
            iPadDefault: HotkeyBinding(key: .character("."), modifiers: [.command, .shift])
        ),
        BuiltInCommandDefinition(
            id: CommandID.goHome, title: "Home", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: nil,
            iPadDefault: HotkeyBinding(key: .character("1"), modifiers: .command)
        ),
        BuiltInCommandDefinition(
            id: CommandID.goSearch, title: "Search", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: nil,
            iPadDefault: HotkeyBinding(key: .character("3"), modifiers: .command)
        ),
        BuiltInCommandDefinition(
            id: CommandID.calendarToday, title: "Jump to Today", subtitle: "Calendar view",
            scope: .global, host: .viewLocal, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("t"), modifiers: [.command, .shift]),
            iPadDefault: HotkeyBinding(key: .character("t"), modifiers: .command)
        ),
        BuiltInCommandDefinition(
            id: CommandID.layoutNew, title: "Layout: New Layout…", subtitle: "Create a live workspace layout",
            scope: .global, host: .dynamicShortcutsMenu, isMacOnly: false,
            macDefault: nil, iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.layoutEditCurrent, title: "Layout: Edit Current Layout…", subtitle: "Rename, change icon, or edit workspace roots",
            scope: .global, host: .dynamicShortcutsMenu, isMacOnly: false,
            macDefault: nil, iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.layoutDeleteCurrent, title: "Layout: Delete Current Layout…", subtitle: "Remove the active custom layout",
            scope: .global, host: .dynamicShortcutsMenu, isMacOnly: false,
            macDefault: nil, iPadDefault: nil
        ),

        // Tabs (Mac)
        BuiltInCommandDefinition(
            id: CommandID.newTab, title: "New Tab", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("t"), modifiers: .command),
            iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.newBrowserTab, title: "New Browser Tab", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("t"), modifiers: [.command, .option]),
            iPadDefault: HotkeyBinding(key: .character("t"), modifiers: [.command, .option])
        ),
        BuiltInCommandDefinition(
            id: CommandID.previousTab, title: "Previous Tab", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("["), modifiers: [.command, .shift]),
            iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.nextTab, title: "Next Tab", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("]"), modifiers: [.command, .shift]),
            iPadDefault: nil
        ),
    ] + (0..<9).map { index in
        BuiltInCommandDefinition(
            id: CommandID.numberedTabIDs[index],
            title: "Tab \(index + 1)",
            subtitle: nil,
            scope: .global,
            host: .menuBar,
            isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("\(index + 1)"), modifiers: .command),
            iPadDefault: nil
        )
    } + [
        // Split Panes (Mac)
        BuiltInCommandDefinition(
            id: CommandID.splitVertically, title: "Split Vertically", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("d"), modifiers: .command),
            iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.splitHorizontally, title: "Split Horizontally", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .character("d"), modifiers: [.command, .shift]),
            iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.focusPaneLeft, title: "Focus Pane Left", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .leftArrow, modifiers: [.command, .option]),
            iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.focusPaneRight, title: "Focus Pane Right", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .rightArrow, modifiers: [.command, .option]),
            iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.focusPaneUp, title: "Focus Pane Up", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .upArrow, modifiers: [.command, .option]),
            iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.focusPaneDown, title: "Focus Pane Down", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: HotkeyBinding(key: .downArrow, modifiers: [.command, .option]),
            iPadDefault: nil
        ),

        // Editor
        BuiltInCommandDefinition(
            id: CommandID.editorToggleBold, title: "Editor: Toggle Bold", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("b"), modifiers: .command),
            iPadDefault: HotkeyBinding(key: .character("b"), modifiers: .command)
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorToggleBullet, title: "Editor: Toggle Bullet List", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("8"), modifiers: [.command, .shift]),
            iPadDefault: HotkeyBinding(key: .character("8"), modifiers: [.command, .shift])
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorToggleChecklist, title: "Editor: Toggle Checklist", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("l"), modifiers: [.command, .shift]),
            iPadDefault: HotkeyBinding(key: .character("l"), modifiers: [.command, .shift])
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorHeading1, title: "Editor: Heading 1", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("1"), modifiers: [.command, .option]),
            iPadDefault: HotkeyBinding(key: .character("1"), modifiers: [.command, .option])
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorHeading2, title: "Editor: Heading 2", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("2"), modifiers: [.command, .option]),
            iPadDefault: HotkeyBinding(key: .character("2"), modifiers: [.command, .option])
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorHeading3, title: "Editor: Heading 3", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("3"), modifiers: [.command, .option]),
            iPadDefault: HotkeyBinding(key: .character("3"), modifiers: [.command, .option])
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorBody, title: "Editor: Body", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: HotkeyBinding(key: .character("0"), modifiers: [.command, .option]),
            iPadDefault: HotkeyBinding(key: .character("0"), modifiers: [.command, .option])
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorCreatePage, title: "Editor: Create Page from Selection", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: nil, iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorAttachPhoto, title: "Editor: Attach Photo", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: nil, iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorTakePhoto, title: "Editor: Take Photo", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: nil, iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorRecordVoiceNote, title: "Editor: Record Voice Note", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: nil, iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorChooseFile, title: "Editor: Choose File", subtitle: nil,
            scope: .global, host: .menuBar, isMacOnly: false,
            macDefault: nil, iPadDefault: nil
        ),
        BuiltInCommandDefinition(
            id: CommandID.editorToggleToolbar, title: "Editor: Toggle Toolbar", subtitle: "Show or hide the Mac editor toolbar",
            scope: .global, host: .menuBar, isMacOnly: true,
            macDefault: nil, iPadDefault: nil
        ),
    ]

    static let builtInsByID: [String: BuiltInCommandDefinition] = {
        var map: [String: BuiltInCommandDefinition] = [:]
        for def in builtIns {
            map[def.id] = def
        }
        return map
    }()

    static func definition(for target: CommandTarget) -> BuiltInCommandDefinition? {
        guard case .command(let id) = target else { return nil }
        return builtInsByID[id]
    }

    static func scope(for target: CommandTarget) -> KeymapScope {
        definition(for: target)?.scope ?? .global
    }

    static func host(for target: CommandTarget) -> ShortcutHost {
        definition(for: target)?.host ?? .dynamicShortcutsMenu
    }
}

/// Entry rendered in `CommandMenu("Shortcuts")` for user-bound non-menu targets.
struct DynamicLayoutCommand: Identifiable, Equatable, Sendable {
    let layoutID: WorkspaceLayoutID
    let title: String

    var id: String { CommandID.switchLayout(id: layoutID) }
    var target: CommandTarget { .command(id: id) }
}

struct CustomShortcutEntry: Identifiable, Equatable, Sendable {
    let target: CommandTarget
    let binding: HotkeyBinding
    let lastKnownTitle: String?

    var id: String { target.storageID }
}

/// Conflict outcome when checking a candidate keybinding.
enum KeymapConflict: Equatable, Sendable {
    case target(CommandTarget, title: String)
    case launcherReserved(title: String)

    var title: String {
        switch self {
        case .target(_, let title): return title
        case .launcherReserved(let title): return title
        }
    }

    var canReplace: Bool {
        if case .target = self { return true }
        return false
    }
}

/// Single atomic owner for all keyboard shortcut overrides and saved `LauncherPreset`s.
@MainActor
final class KeymapStore: ObservableObject {
    static let shared = KeymapStore()
    static let storageKey = "spiti.keymap.v2"
    static let navigationModifiersStorageKey = "spiti.navigationModifierMap.v1"

    private struct PersistedPayload: Codable {
        struct OverrideRecord: Codable {
            let target: CommandTarget
            let override: KeymapOverride
        }
        var overrides: [OverrideRecord]
        var presets: [LauncherPreset]
    }

    private let defaults: UserDefaults
    let isMac: Bool

    @Published private(set) var overrides: [CommandTarget: KeymapOverride] = [:]
    @Published private(set) var presets: [LauncherPreset] = []
    @Published private(set) var dynamicLayoutCommands: [DynamicLayoutCommand] = []
    @Published private(set) var navigationModifiers: NavigationModifierMap = .defaults

    /// True while the user is actively recording a hotkey in Settings or Launcher.
    /// While true, app-level menu shortcuts are temporarily suspended so any
    /// key combination can be captured cleanly without triggering commands.
    @Published var isRecording: Bool = false {
        didSet {
            if oldValue != isRecording {
                notifyMenuSystemChanged()
            }
        }
    }

    init(defaults: UserDefaults = .standard, isMac: Bool = DevicePlatform.isMac) {
        self.defaults = defaults
        self.isMac = isMac
        let loaded = Self.load(from: defaults)
        self.overrides = loaded.overrides
        self.presets = loaded.presets
        self.navigationModifiers = Self.loadNavigationModifiers(from: defaults)
    }

    // MARK: - Binding Lookup & Suppression

    func binding(for target: CommandTarget) -> HotkeyBinding? {
        if let override = overrides[target] {
            return override.binding
        }
        return CommandRegistry.definition(for: target)?.defaultBinding(isMac: isMac)
    }

    func binding(forCommandID id: String) -> HotkeyBinding? {
        binding(for: .command(id: id))
    }

    /// Active launcher-scoped bindings (`launcher.toggle-pin`, `launcher.record-hotkey`, etc.).
    func activeLauncherScopedBindings() -> [(commandID: String, binding: HotkeyBinding)] {
        CommandRegistry.builtIns
            .filter { $0.scope == .launcher && (isMac || !$0.isMacOnly) }
            .compactMap { def in
                guard let b = binding(for: def.target) else { return nil }
                return (def.id, b)
            }
    }

    /// Returns the active `HotkeyBinding` for menu/toolbar registration, or `nil` when unbound,
    /// while recording, or when `isLauncherOpen == true` and the binding collides with
    /// `LauncherReservedKeys(isMac:) ∪ activeBindings(in: .launcher)`.
    func activeBinding(for target: CommandTarget, isLauncherOpen: Bool = false) -> HotkeyBinding? {
        guard !isRecording else { return nil }
        guard let bound = binding(for: target) else { return nil }
        if isLauncherOpen && CommandRegistry.scope(for: target) == .global {
            if LauncherReservedKeys.bindingSet(isMac: isMac, modifierMap: navigationModifiers).contains(bound) {
                return nil
            }
            if activeLauncherScopedBindings().contains(where: { $0.binding == bound }) {
                return nil
            }
        }
        return bound
    }

    func activeShortcut(for target: CommandTarget, isLauncherOpen: Bool = false) -> KeyboardShortcut? {
        activeBinding(for: target, isLauncherOpen: isLauncherOpen)?.swiftUIShortcut
    }

    func activeShortcut(forCommandID id: String, isLauncherOpen: Bool = false) -> KeyboardShortcut? {
        activeShortcut(for: .command(id: id), isLauncherOpen: isLauncherOpen)
    }

    func displayString(for target: CommandTarget) -> String? {
        binding(for: target)?.displayString
    }

    func displayString(forCommandID id: String) -> String? {
        binding(for: .command(id: id))?.displayString
    }

    func isCustomized(_ target: CommandTarget) -> Bool {
        overrides[target] != nil
    }

    var hasCustomizedNavigationModifiers: Bool {
        navigationModifiers != .defaults
    }

    var hasCustomizations: Bool {
        !overrides.isEmpty || hasCustomizedNavigationModifiers
    }

    /// User-bound targets that are not already hosted in `File`/`Edit`/`Go`, view-local toolbars, or Launcher.
    var customShortcutEntries: [CustomShortcutEntry] {
        var entries: [CustomShortcutEntry] = []
        for (target, override) in overrides {
            guard CommandRegistry.host(for: target) == .dynamicShortcutsMenu,
                  let binding = override.binding else { continue }
            entries.append(CustomShortcutEntry(
                target: target,
                binding: binding,
                lastKnownTitle: override.lastKnownTitle
            ))
        }
        return entries.sorted { $0.target.storageID < $1.target.storageID }
    }

    // MARK: - Conflict Detection

    /// Checks built-in defaults (post-override), all custom bindings, and `LauncherReservedKeys`
    /// in `.launcher` scope.
    func conflict(
        for candidate: HotkeyBinding,
        assigningTo target: CommandTarget
    ) -> KeymapConflict? {
        let scope = CommandRegistry.scope(for: target)

        if scope == .launcher,
           let reserved = LauncherReservedKeys.reservedEntry(
               for: candidate,
               isMac: isMac,
               modifierMap: navigationModifiers
           ) {
            return .launcherReserved(title: reserved.title)
        }

        // 1. Check built-in commands in the same scope
        for def in CommandRegistry.builtIns {
            guard def.target != target else { continue }
            guard isMac || !def.isMacOnly else { continue }
            guard def.scope == scope else { continue }
            if binding(for: def.target) == candidate {
                return .target(def.target, title: def.title)
            }
        }

        // 2. Check custom overrides in the same scope
        for (existingTarget, override) in overrides {
            guard existingTarget != target else { continue }
            guard CommandRegistry.definition(for: existingTarget) == nil else { continue }
            guard CommandRegistry.scope(for: existingTarget) == scope else { continue }
            if override.binding == candidate {
                let label = title(for: existingTarget)
                return .target(existingTarget, title: label)
            }
        }

        return nil
    }

    func title(for target: CommandTarget) -> String {
        if let def = CommandRegistry.definition(for: target) {
            return def.title
        }
        if let layoutCmd = dynamicLayoutCommands.first(where: { $0.target == target }) {
            return layoutCmd.title
        }
        if case .launcherPreset(let id) = target,
           let preset = preset(id: id) {
            return preset.title
        }
        if let cached = overrides[target]?.lastKnownTitle, !cached.isEmpty {
            return cached
        }
        switch target {
        case .command(let id):
            return id
        case .parameterizedCommand(let id, let args):
            let summary = args.sorted { $0.key < $1.key }.map(\.value).joined(separator: " ")
            return summary.isEmpty ? id : "\(id) (\(summary))"
        case .path(let path):
            return path.rawValue
        case .scopedCommand(let commandID, let scopePath):
            return "\(commandID) on \(scopePath.rawValue)"
        case .quickAction(_, let actionID, let anchor):
            return "\(actionID) on \(anchor.rawValue)"
        case .template:
            return "New from Template"
        case .launcherPreset:
            return "Deleted Launcher Command"
        }
    }

    // MARK: - Binding Mutations

    func setBinding(_ binding: HotkeyBinding?, for target: CommandTarget, title: String? = nil) {
        let defaultValue = CommandRegistry.definition(for: target)?.defaultBinding(isMac: isMac)
        if let def = CommandRegistry.definition(for: target) {
            if binding == defaultValue {
                overrides.removeValue(forKey: target)
            } else if let binding {
                overrides[target] = .custom(binding: binding, lastKnownTitle: title ?? def.title)
            } else {
                overrides[target] = .unbound
            }
        } else {
            if let binding {
                let resolvedTitle = title ?? overrides[target]?.lastKnownTitle
                overrides[target] = .custom(binding: binding, lastKnownTitle: resolvedTitle)
            } else {
                overrides.removeValue(forKey: target)
            }
        }
        persistAndNotify()
    }

    func replaceBinding(_ binding: HotkeyBinding, for target: CommandTarget, title: String? = nil) {
        if case .target(let conflicting, _) = conflict(for: binding, assigningTo: target) {
            setBinding(nil, for: conflicting)
        }
        setBinding(binding, for: target, title: title)
    }

    func reset(_ target: CommandTarget) {
        guard overrides.removeValue(forKey: target) != nil else { return }
        persistAndNotify()
    }

    func pruneOverride(for target: CommandTarget) {
        guard overrides.removeValue(forKey: target) != nil else { return }
        persistAndNotify()
    }

    func prunePathOverrides(for paths: [CanonicalLogicalPath]) {
        let prunedPaths = Set(paths.filter { !$0.isRoot })
        guard !prunedPaths.isEmpty else { return }

        let keysToRemove = overrides.keys.filter { target in
            switch target {
            case .path(let path):
                return prunedPaths.contains(path)
            case .scopedCommand(_, let scopePath):
                return prunedPaths.contains(scopePath)
            case .quickAction(let definedAt, _, let anchor):
                return prunedPaths.contains(definedAt) || prunedPaths.contains(anchor)
            case .template(let path, let scope):
                return prunedPaths.contains(path) || (scope.map { prunedPaths.contains($0) } ?? false)
            case .command, .parameterizedCommand, .launcherPreset:
                return false
            }
        }
        guard !keysToRemove.isEmpty else { return }
        for key in keysToRemove {
            overrides.removeValue(forKey: key)
        }
        persistAndNotify()
    }

    func rekeyPathOverrides(mapping: [CanonicalLogicalPath: CanonicalLogicalPath]) {
        guard !mapping.isEmpty else { return }

        // Longest-ancestor-first ordering so nested folders rewrite before outer ancestors.
        let orderedAncestors = mapping
            .filter { !$0.key.isRoot && $0.key != $0.value }
            .sorted { $0.key.ancestors.count > $1.key.ancestors.count }
        guard !orderedAncestors.isEmpty else { return }

        func mappedPath(for path: CanonicalLogicalPath) -> CanonicalLogicalPath {
            if let exact = mapping[path] {
                return exact
            }
            for (oldAncestor, newAncestor) in orderedAncestors {
                if let rewritten = path.replacingAncestor(oldAncestor, with: newAncestor) {
                    return rewritten
                }
            }
            return path
        }

        var unmovedEntries: [(CommandTarget, KeymapOverride)] = []
        var movedEntries: [(CommandTarget, CommandTarget, KeymapOverride)] = []
        var changed = false

        for (target, override) in overrides {
            let updatedTarget: CommandTarget
            switch target {
            case .path(let path):
                let next = mappedPath(for: path)
                updatedTarget = next == path ? target : .path(next)
            case .scopedCommand(let commandID, let scopePath):
                let next = mappedPath(for: scopePath)
                updatedTarget = next == scopePath ? target : .scopedCommand(commandID: commandID, scopePath: next)
            case .quickAction(let definedAt, let actionID, let anchor):
                let nextDefinedAt = mappedPath(for: definedAt)
                let nextAnchor = mappedPath(for: anchor)
                if nextDefinedAt != definedAt || nextAnchor != anchor {
                    updatedTarget = .quickAction(
                        definedAtScopePath: nextDefinedAt,
                        actionID: actionID,
                        anchorScopePath: nextAnchor
                    )
                } else {
                    updatedTarget = target
                }
            case .template(let path, let scope):
                let nextPath = mappedPath(for: path)
                let nextScope = scope.map(mappedPath(for:))
                if nextPath != path || nextScope != scope {
                    updatedTarget = .template(path: nextPath, scope: nextScope)
                } else {
                    updatedTarget = target
                }
            case .command, .parameterizedCommand, .launcherPreset:
                updatedTarget = target
            }

            if updatedTarget == target {
                unmovedEntries.append((target, override))
            } else {
                movedEntries.append((target, updatedTarget, override))
                changed = true
            }
        }

        // Preserve unmoved overrides deterministically before applying moved entries.
        var nextOverrides: [CommandTarget: KeymapOverride] = [:]
        nextOverrides.reserveCapacity(overrides.count)
        for (target, override) in unmovedEntries {
            nextOverrides[target] = override
        }
        for (_, updatedTarget, override) in movedEntries.sorted(by: { $0.0.storageID < $1.0.storageID }) {
            if nextOverrides[updatedTarget] == nil {
                nextOverrides[updatedTarget] = override
            }
        }

        var nextPresets = presets
        for idx in nextPresets.indices {
            if let scopePath = nextPresets[idx].spec.scopePath {
                let next = mappedPath(for: scopePath)
                if next != scopePath {
                    nextPresets[idx].spec.scopePath = next
                    changed = true
                }
            }
        }

        guard changed else { return }
        overrides = nextOverrides
        presets = nextPresets
        persistAndNotify()
    }

    func syncDynamicLayoutCommands(_ layouts: [WorkspaceLayoutDefinition]) {
        let next = layouts.map { layout in
            DynamicLayoutCommand(
                layoutID: layout.id,
                title: "Layout: Switch to \(layout.name)"
            )
        }
        if dynamicLayoutCommands != next {
            dynamicLayoutCommands = next
        }
        var didUpdateOverride = false
        for cmd in next {
            if case .custom(let binding, let oldTitle) = overrides[cmd.target],
               oldTitle != cmd.title {
                overrides[cmd.target] = .custom(binding: binding, lastKnownTitle: cmd.title)
                didUpdateOverride = true
            }
        }
        if didUpdateOverride {
            persistAndNotify()
        }
    }

    func setNavigationModifiers(_ modifiers: NavigationModifiers?, for action: NavigationModifierAction) {
        var next = navigationModifiers
        next.set(modifiers, for: action)
        guard next != navigationModifiers else { return }
        navigationModifiers = next
        Self.saveNavigationModifiers(next, to: defaults)
        notifyMenuSystemChanged()
    }

    func resetNavigationModifiers() {
        guard navigationModifiers != .defaults else { return }
        navigationModifiers = .defaults
        Self.saveNavigationModifiers(.defaults, to: defaults)
        notifyMenuSystemChanged()
    }

    func resetAll() {
        let hadOverrides = !overrides.isEmpty
        let hadNavModifiers = navigationModifiers != .defaults
        guard hadOverrides || hadNavModifiers else { return }
        if hadOverrides {
            overrides.removeAll()
        }
        if hadNavModifiers {
            navigationModifiers = .defaults
            Self.saveNavigationModifiers(.defaults, to: defaults)
        }
        persistAndNotify()
    }

    // MARK: - Launcher Presets (Atomic Ownership)

    func preset(id: UUID) -> LauncherPreset? {
        presets.first(where: { $0.id == id })
    }

    func savePreset(_ preset: LauncherPreset) {
        guard !preset.title.isEmpty else { return }
        if let index = presets.firstIndex(where: { $0.id == preset.id }) {
            presets[index] = preset
        } else {
            presets.insert(preset, at: 0)
        }
        if case .custom(let binding, _) = overrides[.launcherPreset(id: preset.id)] {
            overrides[.launcherPreset(id: preset.id)] = .custom(binding: binding, lastKnownTitle: preset.title)
        }
        persistAndNotify()
    }

    /// Atomically removes the preset and any shortcut override bound to it.
    func deletePreset(id: UUID) {
        let removedPreset = presets.contains(where: { $0.id == id })
        presets.removeAll(where: { $0.id == id })
        let removedOverride = overrides.removeValue(forKey: .launcherPreset(id: id)) != nil
        if removedPreset || removedOverride {
            persistAndNotify()
        }
    }

    // MARK: - Persistence & Menu System Rebuild

    func notifyMenuSystemChanged() {
        UIMenuSystem.main.setNeedsRebuild()
    }

    private func persistAndNotify() {
        Self.save(overrides: overrides, presets: presets, to: defaults)
        notifyMenuSystemChanged()
    }

    private static func load(from defaults: UserDefaults) -> (overrides: [CommandTarget: KeymapOverride], presets: [LauncherPreset]) {
        guard let data = defaults.data(forKey: storageKey),
              let payload = try? JSONDecoder().decode(PersistedPayload.self, from: data)
        else {
            return ([:], [])
        }
        var map: [CommandTarget: KeymapOverride] = [:]
        map.reserveCapacity(payload.overrides.count)
        for record in payload.overrides {
            map[record.target] = record.override
        }
        return (map, payload.presets)
    }

    private static func save(
        overrides: [CommandTarget: KeymapOverride],
        presets: [LauncherPreset],
        to defaults: UserDefaults
    ) {
        if overrides.isEmpty && presets.isEmpty {
            defaults.removeObject(forKey: storageKey)
            return
        }
        let records = overrides
            .map { PersistedPayload.OverrideRecord(target: $0.key, override: $0.value) }
            .sorted { $0.target.storageID < $1.target.storageID }
        let payload = PersistedPayload(overrides: records, presets: presets)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(payload) {
            defaults.set(data, forKey: storageKey)
        }
    }

    private static func loadNavigationModifiers(from defaults: UserDefaults) -> NavigationModifierMap {
        guard let data = defaults.data(forKey: navigationModifiersStorageKey),
              let decoded = try? JSONDecoder().decode(NavigationModifierMap.self, from: data)
        else {
            return .defaults
        }
        return decoded
    }

    private static func saveNavigationModifiers(_ map: NavigationModifierMap, to defaults: UserDefaults) {
        if map == .defaults {
            defaults.removeObject(forKey: navigationModifiersStorageKey)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(map) {
            defaults.set(data, forKey: navigationModifiersStorageKey)
        }
    }
}

private struct OptionalHotkeyShortcutModifier: ViewModifier {
    let shortcut: KeyboardShortcut?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let shortcut {
            content.keyboardShortcut(shortcut)
        } else {
            content
        }
    }
}

extension View {
    func hotkeyShortcut(_ shortcut: KeyboardShortcut?) -> some View {
        modifier(OptionalHotkeyShortcutModifier(shortcut: shortcut))
    }
}
