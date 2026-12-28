import Foundation
import SpitiPluginKit

/// A command pinned to a workspace path inside shared `.settings.json` under `"pinned_commands"`.
/// Uses uniform `command_id` + `arguments` (including optional `"disposition"` and `"split-size"`).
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
    var commandID: String
    var arguments: [String: String]
    var label: String?
    var icon: String?
    var order: Int

    var commandTarget: CommandTarget {
        CommandTarget.command(
            id: commandID,
            boundArguments: arguments.mapValues(CommandValue.string)
        )
    }

    var placementSummary: String? {
        guard let rawDisp = arguments[CommandParameterID.disposition],
              let disp = OpenDisposition(wireValue: rawDisp) else {
            return nil
        }
        let splitSize = arguments[CommandParameterID.splitSize].flatMap(SplitPaneSize.parse)
        return disp.shortLabel(splitSize: splitSize)
    }

    init(
        id: String,
        commandID: String,
        arguments: [String: String] = [:],
        label: String? = nil,
        icon: String? = nil,
        order: Int = 0
    ) {
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.commandID = CommandID.normalize(commandID)
        self.arguments = arguments.reduce(into: [String: String]()) { acc, pair in
            let k = pair.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let v = pair.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty, !v.isEmpty {
                acc[k] = v
            }
        }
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
        case label
        case icon
        case order
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        let rawCommandID = try container.decode(String.self, forKey: .commandID)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawCommandID.isEmpty else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: container.codingPath,
                    debugDescription: "PathPinnedCommand requires a non-empty 'command_id'"
                )
            )
        }
        let rawArgs = try container.decodeIfPresent([String: String].self, forKey: .arguments) ?? [:]
        if let rawDisp = rawArgs[CommandParameterID.disposition],
           OpenDisposition(wireValue: rawDisp) == nil {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: container.codingPath,
                    debugDescription: "Invalid canonical OpenDisposition '\(rawDisp)' in pinned command arguments"
                )
            )
        }
        if let rawSplitSize = rawArgs[CommandParameterID.splitSize],
           SplitPaneSize.parse(rawSplitSize) == nil {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: container.codingPath,
                    debugDescription: "Invalid SplitPaneSize '\(rawSplitSize)' in pinned command arguments"
                )
            )
        }
        let label = try container.decodeIfPresent(String.self, forKey: .label)
        let icon = try container.decodeIfPresent(String.self, forKey: .icon)
        let order = try container.decodeIfPresent(Int.self, forKey: .order) ?? 0

        self.init(
            id: id,
            commandID: rawCommandID,
            arguments: rawArgs,
            label: label,
            icon: icon,
            order: order
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(commandID, forKey: .commandID)
        if !arguments.isEmpty {
            try container.encode(arguments, forKey: .arguments)
        }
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
    var target: CommandTarget { pin.commandTarget }
}

/// A personal global pin stored in `LauncherPinStore`.
struct PinnedLauncherEntry: Codable, Equatable, Hashable, Sendable {
    var target: CommandTarget

    init(target: CommandTarget) {
        self.target = target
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
                    let seed = normalized.label ?? normalized.commandTarget.storageID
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

    static func resolveInherited(
        in scope: CanonicalLogicalPath,
        shared: [String: SettingsNode]
    ) -> [ResolvedPinnedCommand] {
        resolve(in: scope, shared: shared).filter {
            $0.definedAtScopePath != scope
        }
    }
}
