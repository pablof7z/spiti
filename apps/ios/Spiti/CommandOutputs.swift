import Foundation
import SpitiPluginKit

/// Non-`@Published` bidirectional opaque handle table keyed by stable domain identifiers.
/// Keeps transient command handles out of SwiftUI view state while ensuring handles are
/// deterministic per live object and pruned when the underlying object closes.
@MainActor
final class OpaqueHandleTable<Key: Hashable> {
    let prefix: String
    private var keyToToken: [Key: UUID] = [:]
    private var tokenToKey: [UUID: Key] = [:]

    init(prefix: String) {
        self.prefix = prefix
    }

    func handle(for key: Key) -> String {
        let token: UUID
        if let existing = keyToToken[key] {
            token = existing
        } else {
            let fresh = UUID()
            keyToToken[key] = fresh
            tokenToKey[fresh] = key
            token = fresh
        }
        return Self.format(prefix: prefix, token: token)
    }

    func existingHandle(for key: Key) -> String? {
        keyToToken[key].map { Self.format(prefix: prefix, token: $0) }
    }

    func key(forHandle raw: String) -> Key? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixWithColon = "\(prefix):"
        guard trimmed.lowercased().hasPrefix(prefixWithColon.lowercased()) else { return nil }
        let suffix = String(trimmed.dropFirst(prefixWithColon.count))
        guard let uuid = UUID(uuidString: suffix) else { return nil }
        return tokenToKey[uuid]
    }

    func remove(key: Key) {
        guard let token = keyToToken.removeValue(forKey: key) else { return }
        tokenToKey.removeValue(forKey: token)
    }

    func remove<S: Sequence>(keys: S) where S.Element == Key {
        for key in keys {
            remove(key: key)
        }
    }

    func removeAll() {
        keyToToken.removeAll()
        tokenToKey.removeAll()
    }

    private static func format(prefix: String, token: UUID) -> String {
        "\(prefix):\(token.uuidString.lowercased())"
    }
}

/// Typed placement result returned by workspace navigation entry points so callers
/// know whether navigation succeeded and which live pane received the destination.
enum NavigationPlacement: Equatable, Sendable {
    case placed(paneID: UUID)
    case openedWithoutPane
    case failed

    var didOpen: Bool {
        self != .failed
    }

    var paneID: UUID? {
        if case .placed(let id) = self { return id }
        return nil
    }
}

/// Sendable creation outcome returned by interactive contact/view creation sheets.
struct CreatedNoteResult: Equatable, Sendable {
    let storagePath: String
    let placement: NavigationPlacement
}

/// Canonical typed output field schemas and payload builders shared by built-in commands.
enum CommandOutputSchemas {
    static let workspaceObject: [PluginCommandOutputField] = [
        PluginCommandOutputField(id: "path", label: "Path", semanticType: .path, mayBeMissing: true),
        PluginCommandOutputField(id: "uri", label: "URI", semanticType: .uri, mayBeMissing: true),
        PluginCommandOutputField(id: "pane", label: "Pane", semanticType: .pane, mayBeMissing: true),
    ]

    static let pane: [PluginCommandOutputField] = [
        PluginCommandOutputField(id: "pane", label: "Pane", semanticType: .pane),
        PluginCommandOutputField(id: "path", label: "Path", semanticType: .path, mayBeMissing: true),
        PluginCommandOutputField(id: "uri", label: "URI", semanticType: .uri, mayBeMissing: true),
    ]

    static let newTab: [PluginCommandOutputField] = [
        PluginCommandOutputField(id: "tab", label: "Tab", semanticType: .tab, mayBeMissing: true),
        PluginCommandOutputField(id: "pane", label: "Pane", semanticType: .pane, mayBeMissing: true),
    ]

    static let tab: [PluginCommandOutputField] = [
        PluginCommandOutputField(id: "tab", label: "Tab", semanticType: .tab, mayBeMissing: true),
        PluginCommandOutputField(id: "pane", label: "Pane", semanticType: .pane, mayBeMissing: true),
        PluginCommandOutputField(id: "path", label: "Path", semanticType: .path, mayBeMissing: true),
        PluginCommandOutputField(id: "uri", label: "URI", semanticType: .uri, mayBeMissing: true),
    ]

    static let window: [PluginCommandOutputField] = [
        PluginCommandOutputField(id: "window", label: "Window", semanticType: .window, mayBeMissing: true),
    ]

    static let folderWindow: [PluginCommandOutputField] = [
        PluginCommandOutputField(id: "window", label: "Window", semanticType: .window, mayBeMissing: true),
        PluginCommandOutputField(id: "uri", label: "URI", semanticType: .uri, mayBeMissing: true),
        PluginCommandOutputField(id: "folder", label: "Folder", semanticType: .string, mayBeMissing: true),
    ]

    static let layout: [PluginCommandOutputField] = [
        PluginCommandOutputField(id: "layout", label: "Layout", semanticType: .layout),
        PluginCommandOutputField(id: "name", label: "Name", semanticType: .string, mayBeMissing: true),
    ]

    static let attachment: [PluginCommandOutputField] = [
        PluginCommandOutputField(id: "attachment", label: "Attachment", semanticType: .attachment),
        PluginCommandOutputField(id: "attachments", label: "Attachments", semanticType: .attachmentList, mayBeMissing: true),
        PluginCommandOutputField(id: "path", label: "Path", semanticType: .path),
        PluginCommandOutputField(id: "uri", label: "URI", semanticType: .uri, mayBeMissing: true),
    ]

    static let pairingURI: [PluginCommandOutputField] = [
        PluginCommandOutputField(id: "uri", label: "Pairing URI", semanticType: .uri, mayBeMissing: true),
    ]

    static func workspaceObjectValue(path: String?, uri: String?, pane: String?) -> CommandValue {
        .object([
            "path": path.map(CommandValue.string) ?? .null,
            "uri": uri.map(CommandValue.string) ?? .null,
            "pane": pane.map(CommandValue.string) ?? .null,
        ])
    }

    static func paneValue(pane: String, path: String?, uri: String?) -> CommandValue {
        .object([
            "pane": .string(pane),
            "path": path.map(CommandValue.string) ?? .null,
            "uri": uri.map(CommandValue.string) ?? .null,
        ])
    }

    static func newTabValue(tab: String?, pane: String?) -> CommandValue {
        .object([
            "tab": tab.map(CommandValue.string) ?? .null,
            "pane": pane.map(CommandValue.string) ?? .null,
        ])
    }

    static func tabValue(tab: String?, pane: String?, path: String?, uri: String?) -> CommandValue {
        .object([
            "tab": tab.map(CommandValue.string) ?? .null,
            "pane": pane.map(CommandValue.string) ?? .null,
            "path": path.map(CommandValue.string) ?? .null,
            "uri": uri.map(CommandValue.string) ?? .null,
        ])
    }

    static func windowValue(window: String?) -> CommandValue {
        .object([
            "window": window.map(CommandValue.string) ?? .null,
        ])
    }

    static func folderWindowValue(window: String?, uri: String?, folder: String?) -> CommandValue {
        .object([
            "window": window.map(CommandValue.string) ?? .null,
            "uri": uri.map(CommandValue.string) ?? .null,
            "folder": folder.map(CommandValue.string) ?? .null,
        ])
    }

    static func layoutValue(layout: String, name: String?) -> CommandValue {
        .object([
            "layout": .string(layout),
            "name": name.map(CommandValue.string) ?? .null,
        ])
    }

    static func attachmentValue(
        attachments: [String],
        hostLogicalPath: String,
        hostURI: String?
    ) -> CommandValue? {
        guard let first = attachments.first else { return nil }
        return .object([
            "attachment": .string(first),
            "attachments": .array(attachments.map(CommandValue.string)),
            "path": .string(hostLogicalPath),
            "uri": hostURI.map(CommandValue.string) ?? .null,
        ])
    }

    static func pairingURIValue(uri: String?) -> CommandValue {
        .object([
            "uri": uri.map(CommandValue.string) ?? .null,
        ])
    }

    @MainActor
    static func workspaceURI(forLogicalPath logicalPath: String, store: WorkspaceStore) -> String {
        let canonical = CanonicalLogicalPath(logicalPath).rawValue
        return CommandPalettePathFormatter.uri(
            for: canonical,
            in: .empty,
            groupName: store.groupName
        )
    }

    @MainActor
    static func noteLogicalPathAndURI(
        forStoragePath storagePath: String,
        store: WorkspaceStore
    ) -> (path: String, uri: String) {
        let logicalPath: String
        if store.pluginHost.isKnownVirtualOrUnavailablePath(storagePath) {
            logicalPath = CanonicalLogicalPath(storagePath).rawValue
        } else {
            logicalPath = CanonicalLogicalPath(store.pathCatalog.logicalPath(forStorage: storagePath)).rawValue
        }
        return (logicalPath, workspaceURI(forLogicalPath: logicalPath, store: store))
    }

    @MainActor
    static func selectionTarget(
        for selection: WorkspaceSidebarSelection,
        store: WorkspaceStore
    ) -> (path: String?, uri: String?) {
        switch selection {
        case .note(let storagePath):
            let resolved = noteLogicalPathAndURI(forStoragePath: storagePath, store: store)
            return (resolved.path, resolved.uri)
        case .web(let urlString):
            let resolvedURL = WorkspacePath.webURL(from: urlString)?.absoluteString ?? urlString
            return (nil, resolvedURL)
        case .empty, .newDraft, .search, .pluginPane, .pendingURI, .whatsNew, .pendingUpdates:
            return (nil, nil)
        }
    }
}

/// Unified admission check enforcing whether a command requires interactive UI.
@MainActor
enum CommandAdmission {
    static func modeUnavailableReason(
        requiresInteractiveUI: Bool,
        title: String,
        mode: CommandInvocationMode
    ) -> String? {
        guard mode == .programmatic, requiresInteractiveUI else { return nil }
        return "\(title) requires interactive UI and cannot run programmatically"
    }

    static func modeUnavailableReason(
        for descriptor: ExecutableCommandDescriptor,
        mode: CommandInvocationMode
    ) -> String? {
        modeUnavailableReason(
            requiresInteractiveUI: descriptor.requiresInteractiveUI,
            title: descriptor.title,
            mode: mode
        )
    }

    static func modeUnavailableReason(
        forCommandID rawID: String,
        mode: CommandInvocationMode,
        pluginHost: SpitiPluginHost?
    ) -> String? {
        guard mode == .programmatic else { return nil }
        let id = CommandID.normalize(rawID)
        if let builtIn = CommandRegistry.builtInsByID[id] {
            return modeUnavailableReason(
                requiresInteractiveUI: builtIn.requiresInteractiveUI,
                title: builtIn.title,
                mode: mode
            )
        }
        if let pluginHost,
           let plugin = pluginHost.launcherCommands().first(where: { $0.canonicalCommandID == id }) {
            return modeUnavailableReason(
                requiresInteractiveUI: plugin.command.requiresInteractiveUI,
                title: plugin.displayTitle,
                mode: mode
            )
        }
        if let pipeline = CompositeCommandRegistry.shared.pipeline(commandID: id) {
            return modeUnavailableReason(forPipeline: pipeline, mode: mode, pluginHost: pluginHost)
        }
        return nil
    }

    static func modeUnavailableReason(
        for target: CommandTarget,
        mode: CommandInvocationMode,
        pluginHost: SpitiPluginHost?
    ) -> String? {
        guard mode == .programmatic else { return nil }
        switch target {
        case .command(let id):
            return modeUnavailableReason(forCommandID: id, mode: mode, pluginHost: pluginHost)
        case .parameterizedCommand(let id, _):
            return modeUnavailableReason(forCommandID: id, mode: mode, pluginHost: pluginHost)
        case .scopedCommand(let id, _):
            return modeUnavailableReason(forCommandID: id, mode: mode, pluginHost: pluginHost)
        case .pipeline(let id):
            guard let pipeline = CompositeCommandRegistry.shared.pipeline(id: id) else { return nil }
            return modeUnavailableReason(forPipeline: pipeline, mode: mode, pluginHost: pluginHost)
        case .path, .launcherPreset:
            return nil
        }
    }

    static func modeUnavailableReason(
        forPipeline pipeline: CommandPipeline,
        mode: CommandInvocationMode,
        pluginHost: SpitiPluginHost?
    ) -> String? {
        guard mode == .programmatic else { return nil }
        for step in pipeline.steps {
            if let reason = modeUnavailableReason(forCommandID: step.commandID, mode: mode, pluginHost: pluginHost) {
                return reason
            }
        }
        return nil
    }
}
