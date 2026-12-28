import Foundation
import SpitiPluginKit
import SwiftUI

/// Stable reference bridge registered on `WorkspaceCommandRouter.shared` and `SpitiPluginHost` per scene.
@MainActor
final class WorkspaceSceneCommandBridge: WorkspaceCommandDispatcher, CommandTargetCatalog {
    var dispatchHandler: ((CommandTarget, CommandInvocationInput) async -> CommandDispatchResult)?
    var dismissLauncherHandler: (() -> Void)?
    var catalogHandler: ((CommandTarget) -> ResolvedCommandTargetInfo)?
    weak var commandPluginHost: SpitiPluginHost?
    var registeredSceneID: String?
    var commandToken: UUID = UUID()
    var pluginToken: UUID = UUID()
    var onOpenPluginPath: ((String, PanePlacement?) -> Void)?
    var onOpenPluginURL: ((URL) -> Void)?
    var onOpenPluginTarget: ((PluginNavigationTarget, PanePlacement?, Bool) -> String?)?
    var onOpenResolvedURI: ((String, PanePlacement, Bool) async -> CommandDispatchResult)?
    var onOpenResolvedFolder: ((SpitiFolderDeepLink, Bool) async -> CommandDispatchResult)?
    var onUpdatePluginPane: ((UUID, String?, String?) -> Void)?
    var onOwnsPane: ((UUID) -> Bool)?
    var onSelectedLogicalPath: (() -> String?)?
    var onPresentPluginSheet: ((IdentifiedPluginSheet) -> Void)?
    var onDismissPluginSheet: (() -> Void)?

    func makeScenePluginRouter() -> ScenePluginRouter {
        ScenePluginRouter(
            openPath: { [weak self] logicalPath, placement in
                self?.onOpenPluginPath?(logicalPath, placement)
            },
            openURL: { [weak self] url in
                self?.onOpenPluginURL?(url)
            },
            openPluginTarget: { [weak self] target, placement, revealIfOpen in
                self?.onOpenPluginTarget?(target, placement, revealIfOpen)
            },
            updatePluginPane: { [weak self] paneID, title, payloadJSON in
                self?.onUpdatePluginPane?(paneID, title, payloadJSON)
            },
            ownsPane: { [weak self] paneID in
                self?.onOwnsPane?(paneID) ?? false
            },
            selectedLogicalPath: { [weak self] in
                self?.onSelectedLogicalPath?()
            },
            presentSheet: { [weak self] sheet in
                self?.onPresentPluginSheet?(sheet)
            },
            dismissSheet: { [weak self] in
                self?.onDismissPluginSheet?()
            }
        )
    }

    func dispatch(_ target: CommandTarget, input: CommandInvocationInput) async -> CommandDispatchResult {
        guard let dispatchHandler else {
            return .unavailable(reason: "Workspace unavailable")
        }
        return await dispatchHandler(target, input)
    }


    func openResolvedURI(
        _ uri: String,
        placement: PanePlacement,
        dismissNavigationOverlays: Bool
    ) async -> CommandDispatchResult {
        if let onOpenResolvedURI {
            return await onOpenResolvedURI(uri, placement, dismissNavigationOverlays)
        }
        var args: [String: CommandValue] = [
            "uri": .string(uri),
            CommandParameterID.disposition: .string(placement.disposition.rawValue),
        ]
        if let splitSize = placement.splitSize {
            args[CommandParameterID.splitSize] = .string(splitSize.wireValue)
        }
        var input = CommandInvocationInput.programmatic(arguments: args)
        input.dismissNavigationOverlays = dismissNavigationOverlays
        return await dispatch(.command(id: CommandID.openURI), input: input)
    }

    func openResolvedFolder(
        _ deepLink: SpitiFolderDeepLink,
        dismissNavigationOverlays: Bool
    ) async -> CommandDispatchResult {
        if let onOpenResolvedFolder {
            return await onOpenResolvedFolder(deepLink, dismissNavigationOverlays)
        }
        guard let file = deepLink.relativePath, !file.isEmpty else {
            return .executed(nil)
        }
        return await openResolvedURI(
            file,
            placement: deepLink.placement ?? PanePlacement(disposition: .currentPane),
            dismissNavigationOverlays: dismissNavigationOverlays
        )
    }

    func dismissLauncherIfOpen() {
        dismissLauncherHandler?()
    }

    func resolveInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo {
        catalogHandler?(target) ?? ResolvedCommandTargetInfo(
            title: KeymapStore.shared.title(for: target),
            subtitle: nil,
            systemImage: "command",
            isStale: false
        )
    }

}
