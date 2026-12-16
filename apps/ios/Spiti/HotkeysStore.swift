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

enum HotkeyOverride: Codable, Equatable, Sendable {
    case custom(HotkeyBinding)
    case unbound

    private enum CodingKeys: String, CodingKey {
        case state
        case binding
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let state = try container.decode(String.self, forKey: .state)
        switch state {
        case "unbound":
            self = .unbound
        case "custom":
            let binding = try container.decode(HotkeyBinding.self, forKey: .binding)
            self = .custom(binding)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .state,
                in: container,
                debugDescription: "Unknown HotkeyOverride state '\(state)'"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .unbound:
            try container.encode("unbound", forKey: .state)
        case .custom(let binding):
            try container.encode("custom", forKey: .state)
            try container.encode(binding, forKey: .binding)
        }
    }
}

enum HotkeyCategory: String, CaseIterable, Identifiable, Sendable {
    case general
    case search
    case navigation
    case tabs
    case splitPanes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .search: return "Search & Quick Open"
        case .navigation: return "Navigation"
        case .tabs: return "Tabs"
        case .splitPanes: return "Split Panes"
        }
    }

    var isMacOnly: Bool {
        switch self {
        case .tabs, .splitPanes: return true
        case .general, .search, .navigation: return false
        }
    }
}

enum HotkeyScope: Equatable, Sendable {
    /// Active across the main app / menu bar.
    case global
    /// Active only while the Quick Open sheet/palette is open.
    case quickOpen
}

enum HotkeyAction: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    // General
    case newNote
    case saveNote = "saveNote"
    case settings
    case close

    // Search & Quick Open
    case quickOpen
    case searchWorkspace
    case findInAllNotes
    case quickOpenTogglePin

    // Navigation
    case commandPalette
    case back
    case forward
    case toggleSidebar
    case toggleProperties
    case toggleHiddenPaths
    case goHome
    case goAgent
    case goSearch
    case calendarToday

    // Tabs (Mac)
    case newTab
    case newBrowserTab
    case previousTab
    case nextTab
    case selectTab1
    case selectTab2
    case selectTab3
    case selectTab4
    case selectTab5
    case selectTab6
    case selectTab7
    case selectTab8
    case selectTab9

    // Split Panes (Mac)
    case splitVertically
    case splitHorizontally
    case focusPaneLeft
    case focusPaneRight
    case focusPaneUp
    case focusPaneDown

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newNote: return "New Note"
        case .saveNote: return "Save Note"
        case .settings: return "Settings"
        case .close: return "Close"
        case .quickOpen: return "Quick Open"
        case .searchWorkspace: return "Search Workspace"
        case .findInAllNotes: return "Find in All Notes"
        case .quickOpenTogglePin: return "Pin Result in Quick Open"
        case .commandPalette: return "Command Palette"
        case .back: return "Back"
        case .forward: return "Forward"
        case .toggleSidebar: return "Toggle Sidebar"
        case .toggleProperties: return "Toggle Properties"
        case .toggleHiddenPaths: return "Show Hidden Paths"
        case .goHome: return "Home"
        case .goAgent: return "Agent"
        case .goSearch: return "Search"
        case .calendarToday: return "Jump to Today"
        case .newTab: return "New Tab"
        case .newBrowserTab: return "New Browser Tab"
        case .previousTab: return "Previous Tab"
        case .nextTab: return "Next Tab"
        case .selectTab1: return "Tab 1"
        case .selectTab2: return "Tab 2"
        case .selectTab3: return "Tab 3"
        case .selectTab4: return "Tab 4"
        case .selectTab5: return "Tab 5"
        case .selectTab6: return "Tab 6"
        case .selectTab7: return "Tab 7"
        case .selectTab8: return "Tab 8"
        case .selectTab9: return "Tab 9"
        case .splitVertically: return "Split Vertically"
        case .splitHorizontally: return "Split Horizontally"
        case .focusPaneLeft: return "Focus Pane Left"
        case .focusPaneRight: return "Focus Pane Right"
        case .focusPaneUp: return "Focus Pane Up"
        case .focusPaneDown: return "Focus Pane Down"
        }
    }

    var subtitle: String? {
        switch self {
        case .close: return "Pane, tab, or window"
        case .calendarToday: return "Calendar view"
        default: return nil
        }
    }

    var category: HotkeyCategory {
        switch self {
        case .newNote, .saveNote, .settings, .close:
            return .general
        case .quickOpen, .searchWorkspace, .findInAllNotes, .quickOpenTogglePin:
            return .search
        case .commandPalette, .back, .forward, .toggleSidebar, .toggleProperties, .toggleHiddenPaths, .goHome, .goAgent, .goSearch, .calendarToday:
            return .navigation
        case .newTab, .newBrowserTab, .previousTab, .nextTab,
             .selectTab1, .selectTab2, .selectTab3, .selectTab4, .selectTab5,
             .selectTab6, .selectTab7, .selectTab8, .selectTab9:
            return .tabs
        case .splitVertically, .splitHorizontally,
             .focusPaneLeft, .focusPaneRight, .focusPaneUp, .focusPaneDown:
            return .splitPanes
        }
    }

    var scope: HotkeyScope {
        switch self {
        case .quickOpenTogglePin: return .quickOpen
        default: return .global
        }
    }

    var isMacOnly: Bool {
        switch self {
        case .close, .toggleSidebar, .toggleProperties,
             .newTab, .newBrowserTab, .previousTab, .nextTab,
             .selectTab1, .selectTab2, .selectTab3, .selectTab4, .selectTab5,
             .selectTab6, .selectTab7, .selectTab8, .selectTab9,
             .splitVertically, .splitHorizontally,
             .focusPaneLeft, .focusPaneRight, .focusPaneUp, .focusPaneDown:
            return true
        default:
            return false
        }
    }

    var isNumberedTabAction: Bool {
        tabIndex != nil
    }

    var tabIndex: Int? {
        switch self {
        case .selectTab1: return 0
        case .selectTab2: return 1
        case .selectTab3: return 2
        case .selectTab4: return 3
        case .selectTab5: return 4
        case .selectTab6: return 5
        case .selectTab7: return 6
        case .selectTab8: return 7
        case .selectTab9: return 8
        default: return nil
        }
    }

    static func selectTab(index: Int) -> HotkeyAction? {
        switch index {
        case 0: return .selectTab1
        case 1: return .selectTab2
        case 2: return .selectTab3
        case 3: return .selectTab4
        case 4: return .selectTab5
        case 5: return .selectTab6
        case 6: return .selectTab7
        case 7: return .selectTab8
        case 8: return .selectTab9
        default: return nil
        }
    }

    static let numberedTabActions: [HotkeyAction] = [
        .selectTab1, .selectTab2, .selectTab3, .selectTab4, .selectTab5,
        .selectTab6, .selectTab7, .selectTab8, .selectTab9,
    ]

    func defaultBinding(isMac: Bool = DevicePlatform.isMac) -> HotkeyBinding? {
        switch self {
        case .newNote:
            return HotkeyBinding(key: .character("n"), modifiers: .command)
        case .saveNote:
            return HotkeyBinding(key: .character("s"), modifiers: .command)
        case .settings:
            return HotkeyBinding(key: .character(","), modifiers: .command)
        case .close:
            return isMac ? HotkeyBinding(key: .character("w"), modifiers: .command) : nil
        case .quickOpen:
            return HotkeyBinding(key: .character("o"), modifiers: .command)
        case .searchWorkspace:
            return HotkeyBinding(key: .character("k"), modifiers: .command)
        case .findInAllNotes:
            return HotkeyBinding(key: .character("f"), modifiers: [.command, .shift])
        case .quickOpenTogglePin:
            return HotkeyBinding(key: .character("p"), modifiers: .command)
        case .commandPalette:
            return HotkeyBinding(key: .character("p"), modifiers: .command)
        case .back:
            return HotkeyBinding(key: .character("["), modifiers: .command)
        case .forward:
            return HotkeyBinding(key: .character("]"), modifiers: .command)
        case .toggleSidebar:
            return isMac ? HotkeyBinding(key: .character("b"), modifiers: [.command, .shift]) : nil
        case .toggleProperties:
            return isMac ? HotkeyBinding(key: .character("i"), modifiers: [.command, .option]) : nil
        case .toggleHiddenPaths:
            return HotkeyBinding(key: .character("."), modifiers: [.command, .shift])
        case .goHome:
            return isMac ? nil : HotkeyBinding(key: .character("1"), modifiers: .command)
        case .goAgent:
            return isMac ? nil : HotkeyBinding(key: .character("2"), modifiers: .command)
        case .goSearch:
            return isMac ? nil : HotkeyBinding(key: .character("3"), modifiers: .command)
        case .calendarToday:
            return isMac
                ? HotkeyBinding(key: .character("t"), modifiers: [.command, .shift])
                : HotkeyBinding(key: .character("t"), modifiers: .command)
        case .newTab:
            return isMac ? HotkeyBinding(key: .character("t"), modifiers: .command) : nil
        case .newBrowserTab:
            return isMac ? HotkeyBinding(key: .character("t"), modifiers: [.command, .option]) : nil
        case .previousTab:
            return isMac ? HotkeyBinding(key: .character("["), modifiers: [.command, .shift]) : nil
        case .nextTab:
            return isMac ? HotkeyBinding(key: .character("]"), modifiers: [.command, .shift]) : nil
        case .selectTab1: return isMac ? HotkeyBinding(key: .character("1"), modifiers: .command) : nil
        case .selectTab2: return isMac ? HotkeyBinding(key: .character("2"), modifiers: .command) : nil
        case .selectTab3: return isMac ? HotkeyBinding(key: .character("3"), modifiers: .command) : nil
        case .selectTab4: return isMac ? HotkeyBinding(key: .character("4"), modifiers: .command) : nil
        case .selectTab5: return isMac ? HotkeyBinding(key: .character("5"), modifiers: .command) : nil
        case .selectTab6: return isMac ? HotkeyBinding(key: .character("6"), modifiers: .command) : nil
        case .selectTab7: return isMac ? HotkeyBinding(key: .character("7"), modifiers: .command) : nil
        case .selectTab8: return isMac ? HotkeyBinding(key: .character("8"), modifiers: .command) : nil
        case .selectTab9: return isMac ? HotkeyBinding(key: .character("9"), modifiers: .command) : nil
        case .splitVertically:
            return isMac ? HotkeyBinding(key: .character("d"), modifiers: .command) : nil
        case .splitHorizontally:
            return isMac ? HotkeyBinding(key: .character("d"), modifiers: [.command, .shift]) : nil
        case .focusPaneLeft:
            return isMac ? HotkeyBinding(key: .leftArrow, modifiers: [.command, .option]) : nil
        case .focusPaneRight:
            return isMac ? HotkeyBinding(key: .rightArrow, modifiers: [.command, .option]) : nil
        case .focusPaneUp:
            return isMac ? HotkeyBinding(key: .upArrow, modifiers: [.command, .option]) : nil
        case .focusPaneDown:
            return isMac ? HotkeyBinding(key: .downArrow, modifiers: [.command, .option]) : nil
        }
    }
}

extension Notification.Name {
    static let spitiHotkeysDidChange = Notification.Name("spiti.hotkeysDidChange")
}

@MainActor
final class HotkeysStore: ObservableObject {
    static let shared = HotkeysStore()
    static let storageKey = "spiti.hotkeys.overrides.v1"

    private let defaults: UserDefaults
    private let isMac: Bool

    @Published private(set) var overrides: [HotkeyAction: HotkeyOverride] = [:]
    /// True while the user is actively recording a hotkey in Settings.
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
        self.overrides = Self.loadOverrides(from: defaults)
    }

    var availableCategories: [HotkeyCategory] {
        HotkeyCategory.allCases.filter { isMac || !$0.isMacOnly }
    }

    func actions(in category: HotkeyCategory) -> [HotkeyAction] {
        HotkeyAction.allCases.filter { action in
            action.category == category && (isMac || !action.isMacOnly)
        }
    }

    func primaryActions(in category: HotkeyCategory) -> [HotkeyAction] {
        actions(in: category).filter { !$0.isNumberedTabAction }
    }

    func binding(for action: HotkeyAction) -> HotkeyBinding? {
        if let override = overrides[action] {
            switch override {
            case .custom(let binding): return binding
            case .unbound: return nil
            }
        }
        return action.defaultBinding(isMac: isMac)
    }

    /// Returns the active SwiftUI `KeyboardShortcut`, or `nil` when unbound or while recording.
    func activeShortcut(for action: HotkeyAction) -> KeyboardShortcut? {
        guard !isRecording else { return nil }
        return binding(for: action)?.swiftUIShortcut
    }

    func displayString(for action: HotkeyAction) -> String? {
        binding(for: action)?.displayString
    }

    func isCustomized(_ action: HotkeyAction) -> Bool {
        overrides[action] != nil
    }

    var hasCustomizations: Bool {
        !overrides.isEmpty
    }

    var customizedCount: Int {
        overrides.count
    }

    func hasCustomizedNumberedTabs() -> Bool {
        HotkeyAction.numberedTabActions.contains { overrides[$0] != nil }
    }

    /// Finds an existing action in the same scope that currently uses `binding`.
    func conflictingAction(for binding: HotkeyBinding, excluding action: HotkeyAction) -> HotkeyAction? {
        for candidate in HotkeyAction.allCases {
            guard candidate != action else { continue }
            guard isMac || !candidate.isMacOnly else { continue }
            guard candidate.scope == action.scope else { continue }
            if self.binding(for: candidate) == binding {
                return candidate
            }
        }
        return nil
    }

    func setBinding(_ binding: HotkeyBinding?, for action: HotkeyAction) {
        let defaultValue = action.defaultBinding(isMac: isMac)
        if binding == defaultValue {
            overrides.removeValue(forKey: action)
        } else if let binding {
            overrides[action] = .custom(binding)
        } else {
            overrides[action] = .unbound
        }
        persistAndNotify()
    }

    /// Assigns `binding` to `action` and unbinds any conflicting action in the same scope.
    func replaceBinding(_ binding: HotkeyBinding, for action: HotkeyAction) {
        if let conflict = conflictingAction(for: binding, excluding: action) {
            setBinding(nil, for: conflict)
        }
        setBinding(binding, for: action)
    }

    func reset(_ action: HotkeyAction) {
        guard overrides.removeValue(forKey: action) != nil else { return }
        persistAndNotify()
    }

    func resetAll() {
        guard !overrides.isEmpty else { return }
        overrides.removeAll()
        persistAndNotify()
    }

    private func persistAndNotify() {
        Self.saveOverrides(overrides, to: defaults)
        notifyMenuSystemChanged()
    }

    private func notifyMenuSystemChanged() {
        NotificationCenter.default.post(name: .spitiHotkeysDidChange, object: self)
        #if targetEnvironment(macCatalyst)
        UIMenuSystem.main.setNeedsRebuild()
        #endif
    }

    private static func loadOverrides(from defaults: UserDefaults) -> [HotkeyAction: HotkeyOverride] {
        guard let data = defaults.data(forKey: storageKey),
              let raw = try? JSONDecoder().decode([String: HotkeyOverride].self, from: data)
        else {
            return [:]
        }
        var decoded: [HotkeyAction: HotkeyOverride] = [:]
        for (key, value) in raw {
            if let action = HotkeyAction(rawValue: key) {
                decoded[action] = value
            }
        }
        return decoded
    }

    private static func saveOverrides(_ overrides: [HotkeyAction: HotkeyOverride], to defaults: UserDefaults) {
        if overrides.isEmpty {
            defaults.removeObject(forKey: storageKey)
            return
        }
        var raw: [String: HotkeyOverride] = [:]
        for (action, value) in overrides {
            raw[action.rawValue] = value
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(raw) {
            defaults.set(data, forKey: storageKey)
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
