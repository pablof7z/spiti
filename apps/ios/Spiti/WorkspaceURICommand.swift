import Foundation
import SpitiExtensionPoints
import SwiftUI

/// Validates the wire values for `workspace.open-uri` once at ingress.
struct OpenURIArguments {
    enum Parameter: String {
        case uri
    }

    static func placedPane(_ result: CommandDispatchResult) -> Bool {
        result.returnedValue?.field("pane")?.stringValue != nil
    }

    static func workspaceResult(uri: String, outcome: CommandDispatchResult) -> CommandDispatchResult {
        guard outcome.isExecuted else { return outcome }
        if case .object = outcome.returnedValue {
            return outcome
        }
        return .executed(CommandOutputSchemas.workspaceObjectValue(path: nil, uri: uri, pane: nil))
    }

    static func systemResult(_ outcome: WorkspaceNavigator.SystemURIOpenOutcome) -> CommandDispatchResult {
        switch outcome {
        case .opened(let url):
            return .executed(CommandOutputSchemas.workspaceObjectValue(path: nil, uri: url.absoluteString, pane: nil))
        case .unavailable(let reason): return .unavailable(reason: reason)
        case .failed(let reason): return .failed(reason: reason)
        }
    }

    let uri: String
    let explicitTarget: OpenURITarget?
    let resolvedTarget: OpenURITarget

    var explicitDisposition: Disposition? { explicitTarget?.disposition }
    var liveHandle: LiveTargetHandle? { explicitTarget?.liveHandle }
    var hasPaneOptions: Bool { liveHandle != nil || explicitDisposition?.splitSize != nil }

    static var supportedDispositionKinds: [DispositionKind] {
        #if targetEnvironment(macCatalyst)
        DispositionKind.wireKinds
        #else
        [.currentPane]
        #endif
    }

    struct InvalidValue: LocalizedError {
        let parameter: String
        let expected: String

        var errorDescription: String? { "Invalid \(parameter): expected \(expected)." }
    }

    init(_ arguments: [String: CommandValue]) throws {
        guard let rawURI = arguments[Parameter.uri.rawValue], rawURI != .null,
              let resolvedURI = rawURI.nonEmptyTrimmedString else {
            throw InvalidValue(parameter: Parameter.uri.rawValue, expected: "a path or URI")
        }
        uri = resolvedURI

        if let rawDisp = arguments[CommandParameterID.disposition], rawDisp != .null {
            guard let str = rawDisp.nonEmptyTrimmedString,
                  let parsed = OpenURITarget(str) else {
                throw InvalidValue(
                    parameter: CommandParameterID.disposition,
                    expected: "a canonical disposition or live pane/tab handle"
                )
            }
            explicitTarget = parsed
            resolvedTarget = parsed
        } else {
            explicitTarget = nil
            resolvedTarget = .disposition(.currentPane)
        }
    }
}

extension WorkspaceRootView {
    /// Single scene-side executor for `workspace.open-uri`.
    /// Parses URI and `OpenURITarget` once at ingress; opens existing notes, URLs, plugin panes,
    /// or valid non-existent local paths via `store.prepareNewNoteDraft(atPath:)`.
    func executeOpenURICommand(input: CommandInvocationInput) async -> CommandDispatchResult {
        let arguments: OpenURIArguments
        do {
            arguments = try OpenURIArguments(input.arguments)
        } catch {
            return .failed(reason: error.localizedDescription)
        }
        return await executeOpenURI(
            address: WorkspaceURIAddress(arguments.uri),
            arguments: arguments,
            input: input
        )
    }

    func executeOpenResolvedURI(
        _ uri: String,
        disposition: Disposition,
        dismissNavigationOverlays: Bool
    ) async -> CommandDispatchResult {
        let args: [String: CommandValue] = [
            OpenURIArguments.Parameter.uri.rawValue: .string(uri),
            CommandParameterID.disposition: .string(disposition.wireValue),
        ]
        var input = CommandInvocationInput.programmatic(arguments: args)
        input.dismissNavigationOverlays = dismissNavigationOverlays
        return await executeOpenURICommand(input: input)
    }

    private func executeOpenURI(
        address: WorkspaceURIAddress,
        arguments: OpenURIArguments,
        input: CommandInvocationInput
    ) async -> CommandDispatchResult {
        let requestedDisposition = arguments.explicitDisposition
        var target = arguments.resolvedTarget

        let resolvedSelection: WorkspaceSidebarSelection
        var resolvedPath: String? = nil
        var resolvedURI: String? = nil
        #if !targetEnvironment(macCatalyst)
        guard !arguments.hasPaneOptions else {
            return .unavailable(reason: "Pane targeting and split sizing are available on Mac.")
        }
        var resolvedPluginTarget: ExtensionNavigationTarget?
        #endif
        if let requestedDisposition,
           requestedDisposition != .externalApp,
           !OpenURIArguments.supportedDispositionKinds.contains(requestedDisposition.kind) {
            return .unavailable(reason: "This device opens links in the current workspace.")
        }

        let rawURI = address.rawValue
        let shouldDismissOverlays = input.mode == .interactive || input.dismissNavigationOverlays
        let currentWorkspaceAddress = SpitiWorkspaceAddress.forWorkspaceName(store.groupName)
        if case .workspace(let owned) = address.destination {
            switch WorkspaceNavigator.ownedURIDestination(
                owned,
                currentWorkspaceAddress: currentWorkspaceAddress,
                disposition: requestedDisposition,
                allowsWorkspaceChange: input.pipelineExecution?.isMultiStep != true
            ) {
            case .existingNote(let noteLink):
                if let selection = store.resolveSelection(forDeepLinkPath: noteLink.path) {
                    if arguments.liveHandle == nil {
                        target = .disposition(noteLink.disposition ?? .currentPane)
                    }
                    resolvedSelection = selection
                    let noteTarget = CommandOutputSchemas.selectionTarget(for: selection, store: store)
                    resolvedPath = noteTarget.path
                    resolvedURI = noteLink.itemID == nil ? (noteTarget.uri ?? rawURI) : noteLink.uri.absoluteString
                } else if let createPath = QuickOpenPathFormatting.normalizedCreatePath(from: noteLink.path),
                          let draft = store.prepareNewNoteDraft(atPath: createPath) {
                    if arguments.liveHandle == nil {
                        target = .disposition(noteLink.disposition ?? .currentPane)
                    }
                    resolvedSelection = .newDraft(draft)
                    resolvedPath = CanonicalLogicalPath(noteLink.path).authoredPath
                    resolvedURI = rawURI
                } else {
                    return .unavailable(reason: "That note is unavailable.")
                }
            case .workspace(let route):
                guard arguments.liveHandle == nil else {
                    return .unavailable(reason: "Workspace links select their own workspace.")
                }
                guard let onOpenOwnedURI else {
                    return .unavailable(reason: "Workspace navigation unavailable.")
                }
                if shouldDismissOverlays {
                    await prepareURICommandNavigation()
                }
                let outcome = await onOpenOwnedURI(route, requestedDisposition, input.mode == .interactive)
                return OpenURIArguments.workspaceResult(uri: rawURI, outcome: outcome)
            case .unavailable(let reason):
                return .unavailable(reason: reason)
            }
        } else if let resolved = WorkspaceNavigator.resolveURIURL(address, pluginHost: store.pluginHost) {
            let selection: WorkspaceSidebarSelection? = WorkspaceNavigator.dispatchResolvedURL(
                resolved,
                externally: target == .disposition(.externalApp),
                openBrowser: { url in
                    #if targetEnvironment(macCatalyst)
                    if arguments.explicitTarget == nil {
                        target = .disposition(WorkspaceNavigator.browserDefaultDisposition.defaultDisposition)
                    }
                    #endif
                    return .web(url: url.absoluteString)
                },
                openPluginPane: { pane in
                    let pluginTarget = pane.navigationTarget
                    #if targetEnvironment(macCatalyst)
                    if arguments.liveHandle == nil {
                        target = .disposition(
                            WorkspaceNavigator.pluginDisposition(
                                for: pluginTarget, requested: requestedDisposition, surface: .launcher
                            )
                        )
                    }
                    #else
                    resolvedPluginTarget = pluginTarget
                    #endif
                    return .pluginPane(pluginTarget.descriptor)
                },
                openSystem: { nil }
            )
            guard let selection else {
                let outcome = await WorkspaceNavigator.openSystemTarget(
                    resolved, disposition: requestedDisposition, hasPaneOptions: arguments.hasPaneOptions
                ) { url in
                    await withCheckedContinuation { continuation in
                        openURL(url) { continuation.resume(returning: $0) }
                    }
                }
                if case .opened = outcome, shouldDismissOverlays {
                    await prepareURICommandNavigation()
                }
                return OpenURIArguments.systemResult(outcome)
            }
            resolvedSelection = selection
            resolvedPath = nil
            resolvedURI = resolved.url.absoluteString
        } else if let selection = store.resolveSelection(forDeepLinkPath: rawURI) {
            guard target != .disposition(.externalApp) else {
                return .unavailable(reason: "This workspace path opens inside Spiti+.")
            }
            resolvedSelection = selection
            let noteTarget = CommandOutputSchemas.selectionTarget(for: selection, store: store)
            resolvedPath = noteTarget.path
            resolvedURI = noteTarget.uri ?? rawURI
        } else if case .logicalPath = address.destination,
                  let createPath = QuickOpenPathFormatting.normalizedCreatePath(from: rawURI) {
            guard target != .disposition(.externalApp) else {
                return .unavailable(reason: "This workspace path opens inside Spiti+.")
            }
            guard let draft = store.prepareNewNoteDraft(atPath: createPath) else {
                return .unavailable(reason: "Could not prepare draft for \(rawURI).")
            }
            resolvedSelection = .newDraft(draft)
            resolvedPath = CanonicalLogicalPath(rawURI).authoredPath
            resolvedURI = CommandOutputSchemas.workspaceURI(
                forLogicalPath: CanonicalLogicalPath(rawURI).authoredPath,
                store: store
            ) ?? rawURI
        } else {
            return .failed(reason: "Unsupported or invalid URI: \(rawURI)")
        }

        if shouldDismissOverlays {
            await prepareURICommandNavigation()
        }

        let resolvedPaneTarget: String?
        #if targetEnvironment(macCatalyst)
        if case .disposition(.newWindow) = target {
            guard let openInNewWindow = macOpenInNewWindowHandler else {
                return .unavailable(reason: "Detached windows unavailable.")
            }
            let navPlacement = WorkspaceNavigator.execute(
                selection: resolvedSelection, disposition: .newWindow,
                sourcePaneID: input.sourcePaneID, controller: layoutController,
                availableSize: macSplitContainerSize, openExternalURL: { _ in },
                openInNewWindow: { selection, autoFocus in
                    openInNewWindow(selection, autoFocus, nil)
                }
            )
            return navPlacement.didOpen
                ? .executed(CommandOutputSchemas.workspaceObjectValue(path: resolvedPath, uri: resolvedURI, pane: nil))
                : .unavailable(reason: "Could not open a new workspace window.")
        }
        guard target != .disposition(.externalApp) else {
            return .unavailable(reason: "Opening an external app requires a URI.")
        }
        guard let openedHandle = layoutController.openOrReuseTargetPane(
            selection: resolvedSelection,
            target: target,
            availableSize: macSplitContainerSize,
            sourcePaneID: input.sourcePaneID,
            onPendingPaneCreated: { paneID in
                input.pipelineExecution?.onFailure {
                    layoutController.closePendingPane(id: paneID)
                }
            }
        ) else {
            return .staleTarget(label: arguments.liveHandle?.staleLabel ?? "Pane")
        }
        resolvedPaneTarget = openedHandle
        #else
        guard openURISelection(
            resolvedSelection,
            pluginTarget: resolvedPluginTarget,
            disposition: target.disposition ?? .currentPane
        ) else {
            return .unavailable(reason: "That destination is unavailable on this device.")
        }
        resolvedPaneTarget = nil
        #endif

        return .executed(CommandOutputSchemas.workspaceObjectValue(
            path: resolvedPath,
            uri: resolvedURI,
            pane: resolvedPaneTarget
        ))
    }
}
