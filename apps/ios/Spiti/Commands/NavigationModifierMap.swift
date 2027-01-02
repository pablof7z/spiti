import Foundation
import SpitiExtensionPoints
import UIKit
import SpitiCore

typealias NavigationModifiers = HotkeyModifiers

extension HotkeyModifiers {
    init(uiKeyModifierFlags flags: UIKeyModifierFlags) {
        self.init(uiFlags: flags)
    }
}

extension DispositionKind {
    /// Configurable modifier-to-disposition actions for opening navigation targets on Mac.
    static let configurableModifierDispositions: [DispositionKind] = [
        .backgroundTab,
        .newTab,
        .splitRight,
        .splitDown,
        .newWindow,
    ]

    var defaultNavigationModifiers: NavigationModifiers? {
        switch self {
        case .backgroundTab: return [.command]
        case .newTab: return [.command, .shift]
        case .splitRight: return [.shift]
        case .splitDown: return nil
        case .newWindow: return [.command, .option]
        default: return nil
        }
    }

    var modifierSettingsTitle: String {
        shortLabel()
    }
}

/// Bijective table mapping navigation modifier chords directly to `DispositionKind`s.
/// Enforces non-empty chords and 1:1 uniqueness across disposition kinds.
struct NavigationModifierMap: Equatable, Hashable, Sendable {
    private var bindings: [DispositionKind: NavigationModifiers]

    init(bindings: [DispositionKind: NavigationModifiers] = [:]) {
        self.bindings = [:]
        for disposition in DispositionKind.configurableModifierDispositions {
            if let mods = bindings[disposition] {
                set(mods, for: disposition)
            }
        }
    }

    static let defaults: NavigationModifierMap = {
        var map = NavigationModifierMap()
        for disposition in DispositionKind.configurableModifierDispositions {
            if let mods = disposition.defaultNavigationModifiers {
                map.set(mods, for: disposition)
            }
        }
        return map
    }()

    func modifiers(for disposition: DispositionKind) -> NavigationModifiers? {
        bindings[disposition]
    }

    func disposition(for modifiers: NavigationModifiers) -> DispositionKind? {
        guard !modifiers.isEmpty else { return nil }
        return DispositionKind.configurableModifierDispositions.first { bindings[$0] == modifiers }
    }

    mutating func set(_ modifiers: NavigationModifiers?, for disposition: DispositionKind) {
        guard let modifiers, !modifiers.isEmpty else {
            bindings.removeValue(forKey: disposition)
            return
        }
        for (existingDisposition, existingModifiers) in bindings
            where existingDisposition != disposition && existingModifiers == modifiers {
            bindings.removeValue(forKey: existingDisposition)
        }
        bindings[disposition] = modifiers
    }
}

extension NavigationModifierMap: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode([String: NavigationModifiers].self)
        var map = NavigationModifierMap()
        for disposition in DispositionKind.configurableModifierDispositions {
            if let mods = raw[disposition.wireValue] {
                map.set(mods, for: disposition)
            }
        }
        self = map
    }

    func encode(to encoder: Encoder) throws {
        var raw: [String: NavigationModifiers] = [:]
        for disposition in DispositionKind.configurableModifierDispositions {
            if let mods = bindings[disposition], !mods.isEmpty {
                raw[disposition.wireValue] = mods
            }
        }
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }
}

enum NavigationSurface: Equatable, Hashable, Sendable {
    case sidebar
    case pinned
    case note
    case webPane
    case kanban
    case view
    case search
    case launcher
    case breadcrumb
    case pinnedCommand
}
