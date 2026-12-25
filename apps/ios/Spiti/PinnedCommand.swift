import Foundation
import SpitiPluginKit

/// Cross-platform wire enum for open dispositions persisted in shared `.settings.json`
/// (`pinned_commands`), personal pins (`LauncherPinStore`), and hotkey overrides (`KeymapStore`).
/// Excludes non-persistable / platform-only dispositions (`.externalApp`, `.split(.left)`, `.split(.up)`).
enum PinnedOpenDisposition: String, Codable, CaseIterable, Equatable, Hashable, Identifiable, Sendable {
    case currentPane = "current_pane"
    case splitRight = "split_right"
    case splitBelow = "split_below"
    case newTab = "new_tab"
    case backgroundTab = "background_tab"
    case newWindow = "new_window"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .currentPane: return "Current Pane"
        case .splitRight: return "Split Right"
        case .splitBelow: return "Split Below"
        case .newTab: return "New Tab"
        case .backgroundTab: return "Background Tab"
        case .newWindow: return "New Window"
        }
    }

    var systemImage: String {
        switch self {
        case .currentPane: return "arrow.right.circle"
        case .splitRight: return "rectangle.split.2x1"
        case .splitBelow: return "rectangle.split.1x2"
        case .newTab: return "plus.square.on.square"
        case .backgroundTab: return "square.stack"
        case .newWindow: return "macwindow.badge.plus"
        }
    }

    var openDisposition: OpenDisposition {
        switch self {
        case .currentPane: return .currentPane
        case .splitRight: return .split(.right)
        case .splitBelow: return .split(.down)
        case .newTab: return .newTab
        case .backgroundTab: return .backgroundTab
        case .newWindow: return .newWindow
        }
    }

    var pluginOpenDisposition: PluginOpenDisposition {
        switch self {
        case .currentPane: return .currentPane
        case .splitRight: return .splitRight
        case .splitBelow: return .splitBelow
        case .newTab: return .newTab
        case .backgroundTab: return .backgroundTab
        case .newWindow: return .newWindow
        }
    }

    init?(openDisposition: OpenDisposition) {
        switch openDisposition {
        case .currentPane: self = .currentPane
        case .split(.right, _): self = .splitRight
        case .split(.down, _): self = .splitBelow
        case .newTab: self = .newTab
        case .backgroundTab: self = .backgroundTab
        case .newWindow: self = .newWindow
        case .split(.left, _), .split(.up, _), .externalApp:
            return nil
        }
    }
}

/// Cross-platform wire target for commands persisted in group-synced `.settings.json` (`pinned_commands`).
/// Device-local `.launcherPreset(UUID)` and ephemeral `.scopedCommand` are intentionally unrepresentable.
enum SharedPinnedCommandTarget: Equatable, Hashable, Sendable {
    case command(id: String, arguments: [String: String])
    case path(CanonicalLogicalPath)

    var commandTarget: CommandTarget {
        switch self {
        case .command(let id, let arguments):
            return CommandTarget.command(id: id, boundArguments: arguments.mapValues(CommandValue.string))
        case .path(let logicalPath):
            return .path(logicalPath)
        }
    }

    init?(commandTarget: CommandTarget) {
        switch commandTarget {
        case .command(let id):
            let normalized = CommandID.normalize(id)
            guard !normalized.isEmpty else { return nil }
            self = .command(id: normalized, arguments: [:])
        case .parameterizedCommand(let id, let boundArguments):
            let normalized = CommandID.normalize(id)
            guard !normalized.isEmpty else { return nil }
            let strings = boundArguments.compactMapValues(\.stringValue)
            guard strings.count == boundArguments.count else { return nil }
            self = .command(id: normalized, arguments: strings)
        case .path(let logicalPath):
            self = .path(logicalPath)
        case .scopedCommand, .launcherPreset, .pipeline:
            return nil
        }
    }
}

/// A command pinned to a workspace path inside shared `.settings.json` under `"pinned_commands"`.
struct PathPinnedCommand: Codable, Equatable, Hashable, Identifiable, Sendable {
    static let curatedIcons: [String] = [
        "pin.fill",
        "plus.circle",
        "ant",
        "doc.badge.plus",
        "checklist",
        "lightbulb",
        "wrench.and.screwdriver",
        "bolt",
        "flag",
        "calendar.badge.plus",
        "bookmark",
        "tag",
        "sparkles",
        "tray.and.arrow.down",
        "hammer",
        "note.text.badge.plus",
        "person.badge.plus",
    ]

    var id: String
    var target: SharedPinnedCommandTarget
    var disposition: PinnedOpenDisposition?
    var label: String?
    var icon: String?
    var order: Int

    init(
        id: String,
        target: SharedPinnedCommandTarget,
        disposition: PinnedOpenDisposition? = nil,
        label: String? = nil,
        icon: String? = nil,
        order: Int = 0
    ) {
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.target = target
        self.disposition = disposition
        let trimmedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.label = (trimmedLabel?.isEmpty == false) ? trimmedLabel : nil
        let trimmedIcon = icon?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.icon = (trimmedIcon?.isEmpty == false) ? trimmedIcon : nil
        self.order = order
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case commandID = "command_id"
        case arguments
        case path
        case disposition
        case label
        case icon
        case order
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        let disposition = try container.decodeIfPresent(PinnedOpenDisposition.self, forKey: .disposition)
        let label = try container.decodeIfPresent(String.self, forKey: .label)
        let icon = try container.decodeIfPresent(String.self, forKey: .icon)
        let order = try container.decodeIfPresent(Int.self, forKey: .order) ?? 0

        let target: SharedPinnedCommandTarget
        if let rawCommandID = try container.decodeIfPresent(String.self, forKey: .commandID),
           !rawCommandID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let rawArgs = try container.decodeIfPresent([String: String].self, forKey: .arguments) ?? [:]
            let cleanedArgs = rawArgs.reduce(into: [String: String]()) { acc, pair in
                let k = pair.key.trimmingCharacters(in: .whitespacesAndNewlines)
                let v = pair.value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !k.isEmpty, !v.isEmpty {
                    acc[k] = v
                }
            }
            target = .command(id: CommandID.normalize(rawCommandID), arguments: cleanedArgs)
        } else if let rawPath = try container.decodeIfPresent(String.self, forKey: .path),
                  !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            target = .path(CanonicalLogicalPath(rawPath))
        } else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: container.codingPath,
                    debugDescription: "PathPinnedCommand requires either 'command_id' or 'path'"
                )
            )
        }

        self.init(
            id: id,
            target: target,
            disposition: disposition,
            label: label,
            icon: icon,
            order: order
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch target {
        case .command(let commandID, let arguments):
            try container.encode(commandID, forKey: .commandID)
            if !arguments.isEmpty {
                try container.encode(arguments, forKey: .arguments)
            }
        case .path(let logicalPath):
            try container.encode(logicalPath.authoredPath, forKey: .path)
        }
        try container.encodeIfPresent(disposition, forKey: .disposition)
        try container.encodeIfPresent(label, forKey: .label)
        try container.encodeIfPresent(icon, forKey: .icon)
        if order != 0 {
            try container.encode(order, forKey: .order)
        }
    }

    static func makeID(from seed: String, existingIDs: Set<String>) -> String {
        let base = WorkspacePath.slugify(seed)
        let root = base.isEmpty ? "pin" : base
        let lowerExisting = Set(existingIDs.map { $0.lowercased() })
        if !lowerExisting.contains(root.lowercased()) {
            return root
        }
        var suffix = 2
        while lowerExisting.contains("\(root)-\(suffix)".lowercased()) {
            suffix += 1
        }
        return "\(root)-\(suffix)"
    }
}

/// A path-pinned command resolved for a specific workspace path via ancestor-merge.
struct ResolvedPinnedCommand: Equatable, Hashable, Identifiable, Sendable {
    let pin: PathPinnedCommand
    let definedAtScopePath: CanonicalLogicalPath

    var id: String { "\(definedAtScopePath.rawValue)::\(pin.id.lowercased())" }
    var target: CommandTarget { pin.target.commandTarget }
}

/// A personal global pin stored in `LauncherPinStore` (carries optional default `PinnedOpenDisposition`).
struct PinnedLauncherEntry: Codable, Equatable, Hashable, Sendable {
    var target: CommandTarget
    var disposition: PinnedOpenDisposition?

    init(target: CommandTarget, disposition: PinnedOpenDisposition? = nil) {
        self.target = target
        self.disposition = disposition
    }
}

// MARK: - SettingsNode Persistence (CRDT-Safe Object Map)

extension SettingsNode {
    static let pinnedCommandsKey = "pinned_commands"

    var pinnedCommands: [PathPinnedCommand]? {
        get {
            guard case .object(let map) = raw[Self.pinnedCommandsKey] else { return nil }
            let decoder = JSONDecoder()
            var parsed: [PathPinnedCommand] = []
            parsed.reserveCapacity(map.count)
            for (key, value) in map {
                guard case .object = value,
                      let data = try? JSONEncoder().encode(value),
                      var pin = try? decoder.decode(PathPinnedCommand.self, from: data)
                else {
                    continue
                }
                if pin.id.isEmpty {
                    pin.id = key
                }
                guard !pin.id.isEmpty else { continue }
                parsed.append(pin)
            }
            return Self.sortedPinnedCommands(parsed)
        }
        set {
            guard let pins = newValue, !pins.isEmpty else {
                raw.removeValue(forKey: Self.pinnedCommandsKey)
                return
            }
            let encoder = JSONEncoder()
            let decoder = JSONDecoder()
            var map: [String: SettingsJSONValue] = [:]
            var usedIDs: Set<String> = []
            for (index, item) in pins.enumerated() {
                var normalized = item
                if normalized.id.isEmpty || usedIDs.contains(normalized.id.lowercased()) {
                    let seed = normalized.label ?? normalized.target.commandTarget.storageID
                    normalized.id = PathPinnedCommand.makeID(from: seed, existingIDs: usedIDs)
                }
                usedIDs.insert(normalized.id.lowercased())
                normalized.order = index
                if let data = try? encoder.encode(normalized),
                   let jsonValue = try? decoder.decode(SettingsJSONValue.self, from: data) {
                    map[normalized.id] = jsonValue
                }
            }
            if map.isEmpty {
                raw.removeValue(forKey: Self.pinnedCommandsKey)
            } else {
                raw[Self.pinnedCommandsKey] = .object(map)
            }
        }
    }

    fileprivate static func sortedPinnedCommands(_ pins: [PathPinnedCommand]) -> [PathPinnedCommand] {
        pins.sorted { lhs, rhs in
            if lhs.order != rhs.order {
                return lhs.order < rhs.order
            }
            let lhsLabel = lhs.label ?? lhs.id
            let rhsLabel = rhs.label ?? rhs.id
            let cmp = lhsLabel.localizedCaseInsensitiveCompare(rhsLabel)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.id.localizedCaseInsensitiveCompare(rhs.id) == .orderedAscending
        }
    }
}

// MARK: - LayeredSettingsResolver Extensions for Pinned Commands

extension LayeredSettingsResolver {
    static func explicitSharedPinnedCommands(
        at normalizedPath: String,
        in shared: [String: SettingsNode]
    ) -> [PathPinnedCommand] {
        explicitSharedValue(keyPath: \.pinnedCommands, at: normalizedPath, in: shared) ?? []
    }

    static func explicitSharedPinnedCommands(
        at scope: CanonicalLogicalPath,
        in shared: [String: SettingsNode]
    ) -> [PathPinnedCommand] {
        explicitSharedValue(keyPath: \.pinnedCommands, at: scope, in: shared) ?? []
    }

    static func updatedSharedDirectoryNodesForPinnedCommands(
        _ pins: [PathPinnedCommand],
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> [(directoryPath: String, node: SettingsNode?)] {
        let nextValue: [PathPinnedCommand]? = pins.isEmpty ? nil : pins
        return updatedSharedDirectoryNodes(
            target: target,
            shared: shared,
            mutate: { $0.pinnedCommands = nextValue },
            clearChild: { $0.pinnedCommands = nil },
            isSetInNode: { $0.pinnedCommands != nil }
        )
    }
}

// MARK: - Path Pinned Commands Resolver (Ancestor-Merge by ID)

enum PathPinnedCommandResolver {
    /// Resolves all pinned commands applicable to `scope` by walking `scope.ancestors`
    /// deepest-first and merging by `pin.id` (deepest definition wins on matching `id`).
    static func resolve(
        in scope: CanonicalLogicalPath,
        shared: [String: SettingsNode]
    ) -> [ResolvedPinnedCommand] {
        let chain = scope.ancestors
        guard !chain.isEmpty else { return [] }
        var results: [ResolvedPinnedCommand] = []
        var seenIDs: Set<String> = []

        for ancestor in chain.reversed() {
            let defined = LayeredSettingsResolver.explicitSharedPinnedCommands(
                at: ancestor,
                in: shared
            )
            for pin in defined {
                let idKey = pin.id.lowercased()
                guard seenIDs.insert(idKey).inserted else { continue }
                results.append(ResolvedPinnedCommand(
                    pin: pin,
                    definedAtScopePath: ancestor
                ))
            }
        }
        return results
    }

    /// Returns pinned commands inherited from ancestor paths (excluding those defined directly at `scope`).
    static func resolveInherited(
        in scope: CanonicalLogicalPath,
        shared: [String: SettingsNode]
    ) -> [ResolvedPinnedCommand] {
        resolve(in: scope, shared: shared).filter {
            $0.definedAtScopePath != scope
        }
    }
}
