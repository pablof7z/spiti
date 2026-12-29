import Foundation
import SpitiPluginKit
import SwiftUI

/// Validates the wire values for `workspace.open-uri` once at ingress using `ParameterTypeRegistry`.
struct OpenURIArguments {
    enum Parameter: String {
        case uri, target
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
    let target: String?
    let explicitPlacement: PanePlacement?
    let resolvedPlacement: PanePlacement

    var hasPaneOptions: Bool { target != nil || explicitPlacement?.splitSize != nil }

    static var supportedDispositions: [OpenDisposition] {
        #if targetEnvironment(macCatalyst)
        OpenDisposition.wireDispositions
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
        func text(_ parameter: Parameter) throws -> String? {
            let key = parameter.rawValue
            guard let argument = arguments[key], argument != .null else { return nil }
            guard let value = argument.nonEmptyTrimmedString else {
                throw InvalidValue(parameter: key, expected: "nonempty text")
            }
            return value
        }

        guard let resolvedURI = try text(.uri) else {
            throw InvalidValue(parameter: Parameter.uri.rawValue, expected: "a path or URI")
        }
        uri = resolvedURI
        target = try text(.target)

        // Validate optional canonical `disposition` and `split-size` via ParameterTypeRegistry.
        let explicitDisp: OpenDisposition?
        if let rawDisp = arguments[CommandParameterID.disposition], rawDisp != .null {
            guard let str = rawDisp.nonEmptyTrimmedString,
                  let parsed = OpenDisposition(wireValue: str) else {
                throw InvalidValue(parameter: CommandParameterID.disposition, expected: "a canonical disposition")
            }
            explicitDisp = parsed
        } else {
            explicitDisp = nil
        }

        let explicitSize: SplitPaneSize?
        if let rawSize = arguments[CommandParameterID.splitSize], rawSize != .null {
            guard let str = rawSize.nonEmptyTrimmedString,
                  let parsed = SplitPaneSize.parse(str) else {
                throw InvalidValue(parameter: CommandParameterID.splitSize, expected: "a positive percentage, fraction, or pixel size")
            }
            explicitSize = parsed
        } else {
            explicitSize = nil
        }

        if let explicitDisp {
            let p = PanePlacement(disposition: explicitDisp, splitSize: explicitSize)
            explicitPlacement = p
            resolvedPlacement = p
        } else {
            explicitPlacement = nil
            resolvedPlacement = PanePlacement(disposition: .currentPane)
        }
    }
}

extension WorkspaceRootView {
    /// Single scene-side executor for `workspace.open-uri`.
    /// Parses URI and `PanePlacement` once at ingress; opens existing notes, URLs, plugin panes,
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
        placement: PanePlacement,
        dismissNavigationOverlays: Bool
    ) async -> CommandDispatchResult {
        var args: [String: CommandValue] = [
            OpenURIArguments.Parameter.uri.rawValue: .string(uri),
            CommandParameterID.disposition: .string(placement.disposition.wireValue),
        ]
        if let splitSize = placement.splitSize {
            args[CommandParameterID.splitSize] = .string(splitSize.wireValue)
        }
        var input = CommandInvocationInput.programmatic(arguments: args)
        input.dismissNavigationOverlays = dismissNavigationOverlays
        return await executeOpenURICommand(input: input)
    }

    private func executeOpenURI(
        address: WorkspaceURIAddress,
        arguments: OpenURIArguments,
        input: CommandInvocationInput
    ) async -> CommandDispatchResult {
        let explicitTarget = arguments.target
        let requestedPlacement = arguments.explicitPlacement
        var placement = arguments.resolvedPlacement

        let resolvedSelection: WorkspaceSidebarSelection
        var resolvedPath: String? = nil
        var resolvedURI: String? = nil
        #if !targetEnvironment(macCatalyst)
        guard !arguments.hasPaneOptions else {
            return .unavailable(reason: "Named panes and pane sizing are available on Mac.")
        }
        var resolvedPluginTarget: PluginNavigationTarget?
        #endif
        if let requestedPlacement,
           requestedPlacement.disposition != .externalApp,
           !OpenURIArguments.supportedDispositions.contains(requestedPlacement.disposition) {
            return .unavailable(reason: "This device opens links in the current workspace.")
        }

        let rawURI = address.rawValue
        let shouldDismissOverlays = input.mode == .interactive || input.dismissNavigationOverlays
        let currentWorkspaceAddress = store.groupID.map(SpitiWorkspaceAddress.forGroupID) ?? .defaultLocal
        if case .workspace(let owned) = address.destination {
            switch WorkspaceNavigator.ownedURIDestination(
                owned,
                currentWorkspaceAddress: currentWorkspaceAddress,
                placement: requestedPlacement,
                allowsWorkspaceChange: input.pipelineExecution?.isMultiStep != true
            ) {
            case .existingNote(let target):
                if let selection = store.resolveSelection(forDeepLinkPath: target.path) {
                    placement = target.placement ?? PanePlacement(disposition: .currentPane)
                    resolvedSelection = selection
                    let noteTarget = CommandOutputSchemas.selectionTarget(for: selection, store: store)
                    resolvedPath = noteTarget.path
                    resolvedURI = noteTarget.uri ?? rawURI
                } else if let createPath = QuickOpenPathFormatting.normalizedCreatePath(from: target.path),
                          let draft = store.prepareNewNoteDraft(atPath: createPath) {
                    placement = target.placement ?? PanePlacement(disposition: .currentPane)
                    resolvedSelection = .newDraft(draft)
                    resolvedPath = CanonicalLogicalPath(target.path).authoredPath
                    resolvedURI = rawURI
                } else {
                    return .unavailable(reason: "That note is unavailable.")
                }
            case .workspace(let route):
                guard !arguments.hasPaneOptions else {
                    return .unavailable(reason: "Workspace links select their own workspace.")
                }
                guard let onOpenOwnedURI else {
                    return .unavailable(reason: "Workspace navigation unavailable.")
                }
                if shouldDismissOverlays {
                    await prepareURICommandNavigation()
                }
                let outcome = await onOpenOwnedURI(route, requestedPlacement, input.mode == .interactive)
                return OpenURIArguments.workspaceResult(uri: rawURI, outcome: outcome)
            case .unavailable(let reason):
                return .unavailable(reason: reason)
            }
        } else if let resolved = WorkspaceNavigator.resolveURIURL(address, pluginHost: store.pluginHost) {
            let selection: WorkspaceSidebarSelection? = WorkspaceNavigator.dispatchResolvedURL(
                resolved,
                externally: placement.disposition == .externalApp,
                openBrowser: { url in
                    #if targetEnvironment(macCatalyst)
                    if requestedPlacement == nil {
                        placement = PanePlacement(disposition: WorkspaceNavigator.browserDefaultDisposition)
                    }
                    #endif
                    return .web(url: url.absoluteString)
                },
                openPluginPane: { pane in
                    let target = pane.navigationTarget
                    #if targetEnvironment(macCatalyst)
                    placement = WorkspaceNavigator.pluginPlacement(
                        for: target, requested: requestedPlacement, surface: .launcher
                    )
                    #else
                    resolvedPluginTarget = target
                    #endif
                    return .pluginPane(target.descriptor)
                },
                openSystem: { nil }
            )
            guard let selection else {
                let outcome = await WorkspaceNavigator.openSystemTarget(
                    resolved, placement: requestedPlacement, hasPaneOptions: arguments.hasPaneOptions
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
            guard placement.disposition != .externalApp else {
                return .unavailable(reason: "This workspace path opens inside Spiti+.")
            }
            resolvedSelection = selection
            let noteTarget = CommandOutputSchemas.selectionTarget(for: selection, store: store)
            resolvedPath = noteTarget.path
            resolvedURI = noteTarget.uri ?? rawURI
        } else if case .logicalPath = address.destination,
                  let createPath = QuickOpenPathFormatting.normalizedCreatePath(from: rawURI) {
            guard placement.disposition != .externalApp else {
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
        if placement.disposition == .newWindow {
            guard !arguments.hasPaneOptions else {
                return .unavailable(reason: "Opening a new window does not support a named pane or pane width.")
            }
            guard let openInNewWindow = macOpenInNewWindowHandler else {
                return .unavailable(reason: "Detached windows unavailable.")
            }
            let navPlacement = WorkspaceNavigator.execute(
                selection: resolvedSelection, placement: placement,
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
        guard placement.disposition != .externalApp else {
            return .unavailable(reason: "Opening an external app requires a URI.")
        }
        guard let target = layoutController.openOrReuseTargetPane(
            selection: resolvedSelection,
            explicitTargetName: explicitTarget,
            placement: placement,
            rootContainerWidth: macSplitContainerSize.width,
            availableSize: macSplitContainerSize,
            sourcePaneID: input.sourcePaneID,
            onPendingPaneCreated: { paneID in
                input.pipelineExecution?.onFailure {
                    layoutController.closePendingPane(id: paneID)
                }
            }
        ) else { return .staleTarget(label: PaneCommandTarget(explicitTarget)?.name ?? "Pane") }
        resolvedPaneTarget = target
        #else
        guard openURISelection(resolvedSelection, pluginTarget: resolvedPluginTarget, placement: placement) else {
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
