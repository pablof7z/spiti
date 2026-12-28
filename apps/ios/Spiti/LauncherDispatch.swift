import Foundation
import SpitiPluginKit

/// Unified dispatch request emitted by `LauncherView.onDispatch`.
enum LauncherDispatchRequest: Sendable {
    case command(
        target: CommandTarget,
        arguments: [String: CommandValue],
        snapshot: CommandPipelineRunner.SnapshotContext?
    )
    case pipeline(
        steps: [CommandPipelineStep],
        snapshot: CommandPipelineRunner.SnapshotContext?,
        validate: Bool
    )
    case urlAction(LauncherURLAction, placement: PanePlacement?)

    /// Builds a canonical `workspace.open-uri` dispatch request with optional placement arguments.
    static func openURI(
        _ uri: String,
        placement: PanePlacement?,
        snapshot: CommandPipelineRunner.SnapshotContext?
    ) -> LauncherDispatchRequest {
        var args: [String: CommandValue] = [OpenURIArguments.Parameter.uri.rawValue: .string(uri)]
        if let placement {
            args[CommandParameterID.disposition] = .string(placement.disposition.wireValue)
            if let splitSize = placement.splitSize {
                args[CommandParameterID.splitSize] = .string(splitSize.wireValue)
            }
        }
        return .command(
            target: .command(id: CommandID.openURI),
            arguments: args,
            snapshot: snapshot
        )
    }

    /// Resolves effective placement and command override context for an activated launcher item.
    @MainActor
    static func resolveActivation(
        for item: LauncherItem,
        presentation: LauncherPresentationState,
        modifiers: NavigationModifiers,
        modifierMap: NavigationModifierMap,
        catalog: ParameterizedCommandCatalog
    ) -> (placement: PanePlacement?, capabilities: OpenTargetCapabilities?, modifierOverride: OpenDisposition?) {
        guard let itemCapabilities = item.openTargetCapabilities(catalog: catalog) else {
            return (nil, nil, nil)
        }
        let modifierOverride = WorkspaceNavigationPolicy.modifierDisposition(
            for: itemCapabilities,
            surface: .launcher,
            modifiers: modifiers,
            modifierMap: modifierMap
        )
        let placement: PanePlacement
        if let preferred = presentation.effectivePlacement(modifierOverride: modifierOverride),
           itemCapabilities.supports(preferred.disposition) {
            placement = preferred
        } else {
            placement = WorkspaceNavigationPolicy.resolve(
                capabilities: itemCapabilities,
                surface: .launcher,
                modifiers: modifiers,
                modifierMap: modifierMap
            )
        }
        return (placement, itemCapabilities, modifierOverride)
    }

    /// Builds a `.command` dispatch request with typed-title and placement arguments applied.
    @MainActor
    static func commandRequest(
        target: CommandTarget,
        typedTitle: String?,
        presentation: LauncherPresentationState,
        capabilities: OpenTargetCapabilities?,
        modifierOverride: OpenDisposition?
    ) -> LauncherDispatchRequest {
        var args: [String: CommandValue] = [:]
        if let typedTitle, !typedTitle.isEmpty,
           let cmdID = target.canonicalCommandID,
           let textParamID = BuiltInExecutableCommands.definition(for: cmdID)?.launcherTextParameterID {
            args[textParamID] = .string(typedTitle)
        }
        if let capabilities,
           let preferred = presentation.effectivePlacement(modifierOverride: modifierOverride),
           capabilities.supports(preferred.disposition) {
            args[CommandParameterID.disposition] = .string(preferred.disposition.wireValue)
            if let splitSize = preferred.splitSize {
                args[CommandParameterID.splitSize] = .string(splitSize.wireValue)
            }
        }
        return .command(target: target, arguments: args, snapshot: presentation.invocationSnapshot)
    }

    /// Resolves a folder item's canonical logical target and open-URI argument.
    static func resolveFolderDestination(
        path: String,
        catalog: LogicalPathCatalog
    ) -> (historyTarget: CommandTarget, uri: String, clearsModifiers: Bool) {
        let dir = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let logical = dir.isEmpty ? WorkspacePath.rootLogicalPath : "/\(dir)"
        if let existing = catalog.resolveStoragePath(forLogical: logical) {
            let canonical = catalog.canonicalLogicalPath(forStorage: existing)
            return (.openPath(canonical), canonical.authoredPath, false)
        }
        if dir.isEmpty {
            return (.openPath(.root), "/", false)
        }
        return (.openPath(CanonicalLogicalPath(dir)), "\(dir).md", true)
    }
}

extension LauncherDispatchOutcome {
    /// Single error-surfacing boundary for `handleLauncherDispatch`.
    /// When the Command Palette was already dismissed before the command failed,
    /// `LauncherView.urlFeedback` is no longer visible, so surface the message as a toast.
    @MainActor
    func deliver(isLauncherOpen: Bool, showToast: (String) -> Void) -> LauncherDispatchOutcome {
        if case .failed(let message) = self, !isLauncherOpen, !message.isEmpty {
            showToast(message)
        }
        return self
    }
}
