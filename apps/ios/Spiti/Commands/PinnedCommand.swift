import Foundation
import SpitiDesignSystem
import NotesPeer
import SpitiExtensionPoints
import SpitiCore

struct ResolvedPinnedCommand: Equatable, Hashable, Identifiable, Sendable {
    let pinID: String
    let commandID: String
    let target: CommandTarget
    let definedAtScopePath: CanonicalLogicalPath

    var id: String { "\(definedAtScopePath.rawValue)::\(pinID.lowercased())" }

    init(commandID: String, definedAtScopePath: CanonicalLogicalPath) {
        pinID = commandID
        self.commandID = commandID
        target = .command(id: commandID)
        self.definedAtScopePath = definedAtScopePath
    }
}

/// A personal global pin stored in `LauncherPinStore`.
struct PinnedLauncherEntry: Codable, Equatable, Hashable, Sendable {
    var target: CommandTarget

    init(target: CommandTarget) {
        self.target = target
    }
}

extension SettingsNode {
    var pinnedCommands: [String]? {
        get {
            guard case .array(let items) = raw["pinned_commands"] else { return nil }
            var ids: [String] = []
            ids.reserveCapacity(items.count)
            for item in items {
                guard case .string(let value) = item else { continue }
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, !ids.contains(trimmed) {
                    ids.append(trimmed)
                }
            }
            return ids
        }
        set {
            if let newValue {
                var seen = Set<String>()
                let normalized = newValue
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && seen.insert($0).inserted }
                raw["pinned_commands"] = .array(normalized.map(SettingsJSONValue.string))
            } else {
                raw.removeValue(forKey: "pinned_commands")
            }
        }
    }
}

extension LayeredSettingsResolver {
    static func updatedSharedDirectoryNodeForPinnedCommands(
        _ ids: [String]?,
        target: SettingsPathTarget,
        shared: [String: SettingsNode]
    ) -> (directoryPath: String, node: SettingsNode?) {
        let normalized = normalizePath(target.scopePath)
        let existingDirKey = shared.keys.first { normalizePath($0).lowercased() == normalized.lowercased() }
        let writeToOwnDirectory = target.isDirectory || normalized == "/" || existingDirKey != nil

        if writeToOwnDirectory {
            let dirPath = existingDirKey ?? normalized
            var node = existingDirKey.flatMap { shared[$0] } ?? SettingsNode()
            node.pinnedCommands = ids
            return (dirPath, node.isEmpty ? nil : node)
        }

        guard let (parentDir, stem) = parentAndStem(of: normalized) else {
            let dirPath = existingDirKey ?? "/"
            var node = existingDirKey.flatMap { shared[$0] } ?? SettingsNode()
            node.pinnedCommands = ids
            return (dirPath, node.isEmpty ? nil : node)
        }
        let existingParentKey = shared.keys.first { normalizePath($0).lowercased() == parentDir.lowercased() }
        let dirPath = existingParentKey ?? parentDir
        var parentNode = existingParentKey.flatMap { shared[$0] } ?? SettingsNode()
        var childNode = parentNode.child(named: stem) ?? SettingsNode()
        childNode.pinnedCommands = ids
        parentNode.setChild(childNode.isEmpty ? nil : childNode, named: stem)
        return (dirPath, parentNode.isEmpty ? nil : parentNode)
    }
}

enum PinnedCommandResolver {
    static func explicitIDs(at scope: CanonicalLogicalPath, in shared: [String: SettingsNode]) -> [String]? {
        LayeredSettingsResolver.explicitSharedValue(keyPath: \.pinnedCommands, at: scope, in: shared)
    }

    static func resolve(in scope: CanonicalLogicalPath, shared: [String: SettingsNode]) -> [ResolvedPinnedCommand] {
        var seen: Set<String> = []
        var result: [ResolvedPinnedCommand] = []
        for ancestor in scope.ancestors.reversed() {
            guard let ids = explicitIDs(at: ancestor, in: shared) else { continue }
            for commandID in ids where seen.insert(commandID).inserted {
                result.append(ResolvedPinnedCommand(commandID: commandID, definedAtScopePath: ancestor))
            }
        }
        return result
    }
}

extension WorkspaceStore {
    func explicitPinnedCommandIDs(for target: SettingsPathTarget) -> [String]? {
        PinnedCommandResolver.explicitIDs(at: CanonicalLogicalPath(target.scopePath), in: sharedPathSettings)
    }

    func setSharedPathPinnedCommands(_ ids: [String]?, for target: SettingsPathTarget) throws {
        let update = LayeredSettingsResolver.updatedSharedDirectoryNodeForPinnedCommands(
            ids,
            target: target,
            shared: sharedPathSettings
        )
        try PathSettingsBridge.save(
            path: update.directoryPath,
            node: update.node,
            to: notes
        )
        try reload()
        pinnedCommandsRevisionTick += 1
        if groupID != nil {
            notes.nudgeSync()
        }
    }
}
