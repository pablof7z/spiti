import Foundation
import SpitiExtensionPoints
import SpitiCore

/// Canonical typed output field schemas and payload builders shared by built-in commands.
enum CommandOutputSchemas {
    static let workspaceObject: [CommandOutputField] = [
        CommandOutputField(id: "path", label: "Path", semanticType: .path, mayBeMissing: true),
        CommandOutputField(id: "uri", label: "URI", semanticType: .uri, mayBeMissing: true),
        CommandOutputField(id: "pane", label: "Pane", semanticType: .pane, mayBeMissing: true),
    ]

    static let pane: [CommandOutputField] = [
        CommandOutputField(id: "pane", label: "Pane", semanticType: .pane),
        CommandOutputField(id: "path", label: "Path", semanticType: .path, mayBeMissing: true),
        CommandOutputField(id: "uri", label: "URI", semanticType: .uri, mayBeMissing: true),
    ]

    static let newTab: [CommandOutputField] = [
        CommandOutputField(id: "tab", label: "Tab", semanticType: .tab, mayBeMissing: true),
        CommandOutputField(id: "pane", label: "Pane", semanticType: .pane, mayBeMissing: true),
    ]

    static let tab: [CommandOutputField] = [
        CommandOutputField(id: "tab", label: "Tab", semanticType: .tab, mayBeMissing: true),
        CommandOutputField(id: "pane", label: "Pane", semanticType: .pane, mayBeMissing: true),
        CommandOutputField(id: "path", label: "Path", semanticType: .path, mayBeMissing: true),
        CommandOutputField(id: "uri", label: "URI", semanticType: .uri, mayBeMissing: true),
    ]

    static let window: [CommandOutputField] = [
        CommandOutputField(id: "window", label: "Window", semanticType: .window, mayBeMissing: true),
    ]

    static let folderWindow: [CommandOutputField] = [
        CommandOutputField(id: "window", label: "Window", semanticType: .window, mayBeMissing: true),
        CommandOutputField(id: "uri", label: "URI", semanticType: .uri, mayBeMissing: true),
        CommandOutputField(id: "folder", label: "Folder", semanticType: .string, mayBeMissing: true),
    ]

    static let layout: [CommandOutputField] = [
        CommandOutputField(id: "layout", label: "Layout", semanticType: .layout),
        CommandOutputField(id: "name", label: "Name", semanticType: .string, mayBeMissing: true),
    ]

    static let attachment: [CommandOutputField] = [
        CommandOutputField(id: "attachment", label: "Attachment", semanticType: .attachment),
        CommandOutputField(id: "attachments", label: "Attachments", semanticType: .attachmentList, mayBeMissing: true),
        CommandOutputField(id: "path", label: "Path", semanticType: .path),
        CommandOutputField(id: "uri", label: "URI", semanticType: .uri, mayBeMissing: true),
    ]

    static let pairingURI: [CommandOutputField] = [
        CommandOutputField(id: "uri", label: "Pairing URI", semanticType: .uri, mayBeMissing: true),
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
    static func workspaceURI(forLogicalPath logicalPath: String, store: WorkspaceStore) -> String? {
        let canonical = CanonicalLogicalPath(logicalPath).rawValue
        return CommandPalettePathFormatter.uri(
            for: canonical,
            in: .empty,
            workspaceName: store.groupName
        )
    }

    @MainActor
    static func noteLogicalPathAndURI(
        forStoragePath storagePath: String,
        store: WorkspaceStore
    ) -> (path: String, uri: String?) {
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
        case .empty, .newDraft, .pendingSubNote, .search, .pluginPane, .pendingURI:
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
        pluginHost: SpitiExtensionHost?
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
        return nil
    }

    static func modeUnavailableReason(
        for target: CommandTarget,
        mode: CommandInvocationMode,
        pluginHost: SpitiExtensionHost?
    ) -> String? {
        guard mode == .programmatic else { return nil }
        switch target {
        case .command(let id):
            return modeUnavailableReason(forCommandID: id, mode: mode, pluginHost: pluginHost)
        case .parameterizedCommand(let id, _):
            return modeUnavailableReason(forCommandID: id, mode: mode, pluginHost: pluginHost)
        case .pipeline:
            return nil
        }
    }

    static func modeUnavailableReason(
        forPipeline pipeline: CommandPipeline,
        mode: CommandInvocationMode,
        pluginHost: SpitiExtensionHost?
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
