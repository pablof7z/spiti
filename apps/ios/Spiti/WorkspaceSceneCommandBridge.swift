import Foundation
import SpitiExtensionPoints
import SwiftUI
import SpitiCore

/// Stable reference bridge registered on `WorkspaceCommandRouter.shared` and `SpitiExtensionHost` per scene.
@MainActor
final class WorkspaceSceneCommandBridge: WorkspaceCommandDispatcher, CommandTargetCatalog {
    var dispatchHandler: ((CommandTarget, CommandInvocationInput) async -> CommandDispatchResult)?
    weak var launcherSession: LauncherSessionController?
    var catalogHandler: ((CommandTarget) -> ResolvedCommandTargetInfo)?
    weak var commandPluginHost: SpitiExtensionHost?
    var registeredSceneID: String?
    var commandToken: UUID = UUID()
    var pluginToken: UUID = UUID()
    var onOpenPluginPath: ((String, Disposition?) -> Void)?
    var onOpenPluginURL: ((URL) -> Void)?
    var onOpenSystemURL: ((URL) -> Void)?
    var onOpenPluginTarget: ((ExtensionNavigationTarget, Disposition?, Bool) -> String?)?
    var onOpenResolvedURI: ((String, Disposition, Bool) async -> CommandDispatchResult)?
    var onOpenResolvedFolder: ((SpitiFolderDeepLink, Bool) async -> CommandDispatchResult)?
    var onUpdatePluginPane: ((UUID, String?) -> Void)?
    var onUpdatePluginPanePayload: ((UUID, String) -> Void)?
    var onClosePluginPane: ((UUID) -> Void)?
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
            openSystemURL: { [weak self] url in
                (self?.onOpenSystemURL ?? self?.onOpenPluginURL)?(url)
            },
            openPluginTarget: { [weak self] target, placement, revealIfOpen in
                self?.onOpenPluginTarget?(target, placement, revealIfOpen)
            },
            updatePluginPane: { [weak self] paneID, title in
                self?.onUpdatePluginPane?(paneID, title)
            },
            updatePluginPanePayload: { [weak self] paneID, payloadJSON in
                self?.onUpdatePluginPanePayload?(paneID, payloadJSON)
            },
            closePluginPane: { [weak self] paneID in
                self?.onClosePluginPane?(paneID)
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
        disposition: Disposition,
        dismissNavigationOverlays: Bool
    ) async -> CommandDispatchResult {
        if let onOpenResolvedURI {
            return await onOpenResolvedURI(uri, disposition, dismissNavigationOverlays)
        }
        let args: [String: CommandValue] = [
            "uri": .string(uri),
            CommandParameterID.disposition: .string(disposition.wireValue),
        ]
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
            disposition: deepLink.disposition ?? .currentPane,
            dismissNavigationOverlays: dismissNavigationOverlays
        )
    }

    func commandCompletionDismissal() -> (@MainActor () -> Void)? {
        launcherSession?.completionDismissal()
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
