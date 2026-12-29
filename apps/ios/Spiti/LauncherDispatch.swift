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

    /// Builds a canonical `workspace.open-uri` dispatch request with an optional `Disposition`.
    static func openURI(
        _ uri: String,
        disposition: Disposition?,
        snapshot: CommandPipelineRunner.SnapshotContext?
    ) -> LauncherDispatchRequest {
        var args: [String: CommandValue] = [OpenURIArguments.Parameter.uri.rawValue: .string(uri)]
        if let disposition {
            args[CommandParameterID.disposition] = .string(disposition.wireValue)
        }
        return .command(
            target: .command(id: CommandID.openURI),
            arguments: args,
            snapshot: snapshot
        )
    }

    /// Resolves effective disposition and command override context for an activated launcher item.
    @MainActor
    static func resolveActivation(
        for item: LauncherItem,
        presentation: LauncherPresentationState,
        modifiers: NavigationModifiers,
        modifierMap: NavigationModifierMap,
        catalog: ParameterizedCommandCatalog
    ) -> (disposition: Disposition?, capabilities: OpenTargetCapabilities?, modifierOverride: DispositionKind?) {
        guard let itemCapabilities = item.openTargetCapabilities(catalog: catalog) else {
            return (nil, nil, nil)
        }
        let modifierOverride = WorkspaceNavigationPolicy.modifierDisposition(
            for: itemCapabilities,
            surface: .launcher,
            modifiers: modifiers,
            modifierMap: modifierMap
        )
        let disposition: Disposition
        if let preferred = presentation.effectiveDisposition(modifierOverride: modifierOverride),
           itemCapabilities.supports(preferred.kind) {
            disposition = preferred
        } else {
            disposition = WorkspaceNavigationPolicy.resolve(
                capabilities: itemCapabilities,
                surface: .launcher,
                modifiers: modifiers,
                modifierMap: modifierMap
            )
        }
        return (disposition, itemCapabilities, modifierOverride)
    }

    /// Builds a `.command` dispatch request with typed-title and disposition arguments applied.
    @MainActor
    static func commandRequest(
        target: CommandTarget,
        typedTitle: String?,
        presentation: LauncherPresentationState,
        capabilities: OpenTargetCapabilities?,
        modifierOverride: DispositionKind?,
        catalog: ParameterizedCommandCatalog
    ) -> LauncherDispatchRequest {
        var args: [String: CommandValue] = [:]
        if let typedTitle, !typedTitle.isEmpty,
           let cmdID = target.canonicalCommandID,
           let textParamID = catalog.command(id: cmdID)?.launcherTextParameterID {
            args[textParamID] = .string(typedTitle)
        }
        if let capabilities,
           let preferred = presentation.effectiveDisposition(modifierOverride: modifierOverride),
           capabilities.supports(preferred.kind) {
            args[CommandParameterID.disposition] = .string(preferred.wireValue)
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
