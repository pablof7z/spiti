import Foundation
import NotesPeer
import SpitiPluginKit

struct ResolvedPinnedCommand: Equatable, Hashable, Identifiable, Sendable {
    let pinID: String
    let commandID: String
    let target: CommandTarget
    let definedAtScopePath: CanonicalLogicalPath
    var source: CommandPinCell? = nil
    var label: String? = nil
    var icon: String? = nil

    var id: String { "\(definedAtScopePath.rawValue)::\(pinID.lowercased())" }

    init(commandID: String, source: CommandPinCell) {
        pinID = commandID
        self.commandID = commandID
        target = .command(id: commandID)
        definedAtScopePath = source.scope
        self.source = source
    }

    fileprivate init(preactivation pin: PreactivationPin, scope: CanonicalLogicalPath) {
        pinID = pin.id
        commandID = pin.commandID
        target = .command(id: pin.commandID, boundArguments: pin.arguments.mapValues(CommandValue.string))
        definedAtScopePath = scope
        label = pin.label
        icon = pin.icon
    }

    var placementSummary: String? {
        guard case .parameterizedCommand(_, let arguments) = target,
              let value = arguments[CommandParameterID.disposition]?.nonEmptyTrimmedString else { return nil }
        return Disposition(wireValue: value)?.shortLabel()
    }
}

/// A personal global pin stored in `LauncherPinStore`.
struct PinnedLauncherEntry: Codable, Equatable, Hashable, Sendable {
    var target: CommandTarget

    init(target: CommandTarget) {
        self.target = target
    }
}

// Display the existing linked-workspace pin map while typed replication is pending.
fileprivate struct PreactivationPin {
    let id: String
    let commandID: String
    let arguments: [String: String]
    let label: String?
    let icon: String?
    let order: Int

    init?(key: String, value: SettingsJSONValue) {
        guard case .object(let map) = value, case .string(let commandID) = map["command_id"],
              !CommandID.normalize(commandID).isEmpty else { return nil }
        func text(_ field: String) -> String? {
            guard case .string(let value) = map[field] else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        var arguments: [String: String] = [:]
        switch map["arguments"] {
        case nil, .null:
            break
        case .object(let bindings):
            for (name, value) in bindings {
                guard case .string(let string) = value else { return nil }
                arguments[name] = string
            }
        default:
            return nil
        }
        if let disposition = arguments[CommandParameterID.disposition], Disposition(wireValue: disposition) == nil {
            return nil
        }

        id = text("id") ?? key
        self.commandID = CommandID.normalize(commandID)
        self.arguments = arguments
        label = text("label")
        icon = text("icon")
        switch map["order"] {
        case nil, .null:
            order = 0
        case .number(let value):
            guard let exact = Int(exactly: value) else { return nil }
            order = exact
        default:
            return nil
        }
        guard !id.isEmpty else { return nil }
    }
}

extension SettingsNode {
    fileprivate var preactivationPins: [PreactivationPin]? {
        guard case .object(let map) = raw["pinned_commands"] else { return nil }
        return map.compactMap { PreactivationPin(key: $0.key, value: $0.value) }.sorted { lhs, rhs in
            if lhs.order != rhs.order { return lhs.order < rhs.order }
            let order = (lhs.label ?? lhs.id).localizedCaseInsensitiveCompare(rhs.label ?? rhs.id)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.id.localizedCaseInsensitiveCompare(rhs.id) == .orderedAscending
        }
    }
}

enum PreactivationPinResolver {
    static func defined(at scope: CanonicalLogicalPath, in shared: [String: SettingsNode]) -> [ResolvedPinnedCommand] {
        let pins = LayeredSettingsResolver.explicitSharedValue(keyPath: \.preactivationPins, at: scope, in: shared) ?? []
        return pins.map { ResolvedPinnedCommand(preactivation: $0, scope: scope) }
    }

    static func resolve(in scope: CanonicalLogicalPath, shared: [String: SettingsNode]) -> [ResolvedPinnedCommand] {
        var seenIDs: Set<String> = []
        return scope.ancestors.reversed().flatMap { defined(at: $0, in: shared) }
            .filter { seenIDs.insert($0.pinID.lowercased()).inserted }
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
