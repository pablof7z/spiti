import Foundation
import SpitiPluginKit
import SwiftUI

/// Stable reference bridge registered on `WorkspaceCommandRouter.shared` and `SpitiPluginHost` per scene.
@MainActor
final class WorkspaceSceneCommandBridge: WorkspaceCommandDispatcher, CommandTargetCatalog {
    var dispatchHandler: ((CommandTarget, CommandInvocationInput) async -> CommandDispatchResult)?
    #if targetEnvironment(macCatalyst)
    var openURIFromMacAppHandler: ((WorkspaceURIAddress, OpenDisposition?, Bool) async -> CommandDispatchResult)?
    #endif
    var dismissLauncherHandler: (() -> Void)?
    var catalogHandler: ((CommandTarget) -> ResolvedCommandTargetInfo)?
    var pluginDescriptorsHandler: (() -> [ExecutableCommandDescriptor])?
    var registeredSceneID: String?
    var commandToken: UUID = UUID()
    var pluginToken: UUID = UUID()
    var onOpenPluginPath: ((String, PluginOpenDisposition?) -> Void)?
    var onOpenPluginURL: ((URL) -> Void)?
    var onOpenPluginTarget: ((PluginNavigationTarget, PluginOpenDisposition?, Bool) -> Void)?
    var onUpdatePluginPane: ((UUID, String?, String?) -> Void)?
    var onOwnsPane: ((UUID) -> Bool)?
    var onSelectedLogicalPath: (() -> String?)?
    var onPresentPluginSheet: ((IdentifiedPluginSheet) -> Void)?
    var onDismissPluginSheet: (() -> Void)?

    func makeScenePluginRouter() -> ScenePluginRouter {
        ScenePluginRouter(
            openPath: { [weak self] logicalPath, disposition in
                self?.onOpenPluginPath?(logicalPath, disposition)
            },
            openURL: { [weak self] url in
                self?.onOpenPluginURL?(url)
            },
            openPluginTarget: { [weak self] target, disposition, revealIfOpen in
                self?.onOpenPluginTarget?(target, disposition, revealIfOpen)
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

    #if targetEnvironment(macCatalyst)
    func openURIFromMacApp(_ address: WorkspaceURIAddress, disposition: OpenDisposition?, activate: Bool) async -> CommandDispatchResult {
        guard let openURIFromMacAppHandler else {
            return .unavailable(reason: "Workspace navigation unavailable")
        }
        return await openURIFromMacAppHandler(address, disposition, activate)
    }
    #endif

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

    func activePluginCommandDescriptors() -> [ExecutableCommandDescriptor] {
        pluginDescriptorsHandler?() ?? []
    }
}
