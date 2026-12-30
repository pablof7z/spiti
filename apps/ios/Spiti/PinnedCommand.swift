import Foundation
import NotesPeer
import SpitiPluginKit

/// A command pinned to a workspace path inside shared `.settings.json` under `"pinned_commands"`.
/// Uses uniform `command_id` + `arguments` (including optional single-token `"disposition"`).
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
              let disp = Disposition(wireValue: rawDisp) else {
            return nil
        }
        return disp.shortLabel()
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

    init(settingsObject map: [String: SettingsJSONValue], codingPath: [CodingKey] = []) throws {
        let id: String
        if let rawID = map[CodingKeys.id.rawValue] {
            switch rawID {
            case .string(let value):
                id = value
            case .null:
                id = ""
            default:
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: codingPath,
                        debugDescription: "PathPinnedCommand 'id' must be a string"
                    )
                )
            }
        } else {
            id = ""
        }

        guard case .string(let commandIDValue) = map[CodingKeys.commandID.rawValue] else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "PathPinnedCommand requires a string 'command_id'"
                )
            )
        }
        let rawCommandID = commandIDValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawCommandID.isEmpty else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "PathPinnedCommand requires a non-empty 'command_id'"
                )
            )
        }

        var rawArgs: [String: String] = [:]
        if let argsValue = map[CodingKeys.arguments.rawValue] {
            switch argsValue {
            case .object(let argMap):
                for (key, value) in argMap {
                    guard case .string(let str) = value else {
                        throw DecodingError.dataCorrupted(
                            DecodingError.Context(
                                codingPath: codingPath,
                                debugDescription: "PathPinnedCommand argument '\(key)' must be a string"
                            )
                        )
                    }
                    rawArgs[key] = str
                }
            case .null:
                break
            default:
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: codingPath,
                        debugDescription: "PathPinnedCommand 'arguments' must be an object"
                    )
                )
            }
        }

        if let rawDisp = rawArgs[CommandParameterID.disposition],
           Disposition(wireValue: rawDisp) == nil {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "Invalid canonical Disposition '\(rawDisp)' in pinned command arguments"
                )
            )
        }

        let label: String?
        if let labelValue = map[CodingKeys.label.rawValue] {
            switch labelValue {
            case .string(let value): label = value
            case .null: label = nil
            default:
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: codingPath,
                        debugDescription: "PathPinnedCommand 'label' must be a string"
                    )
                )
            }
        } else {
            label = nil
        }

        let icon: String?
        if let iconValue = map[CodingKeys.icon.rawValue] {
            switch iconValue {
            case .string(let value): icon = value
            case .null: icon = nil
            default:
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: codingPath,
                        debugDescription: "PathPinnedCommand 'icon' must be a string"
                    )
                )
            }
        } else {
            icon = nil
        }

        let order: Int
        if let orderValue = map[CodingKeys.order.rawValue] {
            switch orderValue {
            case .number(let num):
                guard let exact = Int(exactly: num) else {
                    throw DecodingError.dataCorrupted(
                        DecodingError.Context(
                            codingPath: codingPath,
                            debugDescription: "PathPinnedCommand 'order' must be an integer"
                        )
                    )
                }
                order = exact
            case .null:
                order = 0
            default:
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: codingPath,
                        debugDescription: "PathPinnedCommand 'order' must be an integer"
                    )
                )
            }
        } else {
            order = 0
        }

        self.init(
            id: id,
            commandID: rawCommandID,
            arguments: rawArgs,
            label: label,
            icon: icon,
            order: order
        )
    }

    func toSettingsObject() -> [String: SettingsJSONValue] {
        var map: [String: SettingsJSONValue] = [
            CodingKeys.commandID.rawValue: .string(commandID),
        ]
        if !arguments.isEmpty {
            map[CodingKeys.arguments.rawValue] = .object(arguments.mapValues(SettingsJSONValue.string))
        }
        if let label {
            map[CodingKeys.label.rawValue] = .string(label)
        }
        if let icon {
            map[CodingKeys.icon.rawValue] = .string(icon)
        }
        if order != 0 {
            map[CodingKeys.order.rawValue] = .number(Double(order))
        }
        return map
    }

    init(from decoder: Decoder) throws {
        let value = try SettingsJSONValue(from: decoder)
        guard case .object(let map) = value else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Expected JSON object for PathPinnedCommand"
                )
            )
        }
        try self.init(settingsObject: map, codingPath: decoder.codingPath)
    }

    func encode(to encoder: Encoder) throws {
        try SettingsJSONValue.object(toSettingsObject()).encode(to: encoder)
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

    let source: CommandPinCell?

    init(pin: PathPinnedCommand, definedAtScopePath: CanonicalLogicalPath, source: CommandPinCell? = nil) {
        self.pin = pin
        self.definedAtScopePath = definedAtScopePath
        self.source = source
    }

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
            var parsed: [PathPinnedCommand] = []
            parsed.reserveCapacity(map.count)
            for (key, value) in map {
                guard case .object(let objectMap) = value,
                      var pin = try? PathPinnedCommand(settingsObject: objectMap)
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
                map[normalized.id] = .object(normalized.toSettingsObject())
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

extension CommandPinCell {
    var scope: CanonicalLogicalPath {
        let directory = (settingsPath as NSString).deletingLastPathComponent
        return CanonicalLogicalPath([directory, child ?? ""].joined(separator: "/"))
    }

    static func directory(at scope: String) -> Self {
        let directory = scope.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return Self(
            settingsPath: directory.isEmpty ? ".settings.json" : "\(directory)/.settings.json",
            child: nil
        )
    }
}

struct CommandPinSnapshot {
    let source: CommandPinCell
    let value: CommandPinValue
}

extension WorkspaceStore {
    func commandPinSnapshot(for target: SettingsPathTarget) throws -> CommandPinSnapshot {
        let directory = CommandPinCell.directory(at: target.scopePath)
        let directValue = try notes.readCommandPinCell(cell: directory)
        guard directValue.ids == nil,
              let (parent, child) = LayeredSettingsResolver.parentAndStem(of: target.scopePath) else {
            return CommandPinSnapshot(source: directory, value: directValue)
        }
        var parentCell = CommandPinCell.directory(at: parent)
        parentCell.child = child
        let parentValue = try notes.readCommandPinCell(cell: parentCell)
        if parentValue.ids != nil || !target.isDirectory {
            return CommandPinSnapshot(source: parentCell, value: parentValue)
        }
        return CommandPinSnapshot(source: directory, value: directValue)
    }

    func writeCommandPins(_ ids: [String]?, against snapshot: CommandPinSnapshot) throws -> CommandPinSnapshot {
        let value = try notes.writeCommandPinCell(
            cell: snapshot.source, expectedRevision: snapshot.value.revision, ids: ids
        )
        pinnedCommandsRevisionTick += 1
        sidebarRevisionTick += 1
        return CommandPinSnapshot(source: snapshot.source, value: value)
    }
}
