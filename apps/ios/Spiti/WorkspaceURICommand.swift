import Foundation
import SpitiPluginKit
import SwiftUI

struct WorkspaceURIAddress {
    enum Destination {
        case workspace(WorkspaceOwnedURI)
        case url(OpenableWorkspaceAddress)
        case logicalPath
    }

    let rawValue: String
    let destination: Destination

    init(_ rawValue: String) {
        self.rawValue = rawValue
        if let uri = URL(string: rawValue).flatMap(WorkspaceOwnedURI.init(url:)) {
            destination = .workspace(uri)
        } else if let url = OpenableWorkspaceAddress.parse(rawValue) {
            destination = .url(url)
        } else {
            destination = .logicalPath
        }
    }
}

/// Validates the wire values for Open URI before navigation can change pane state.
struct OpenURIArguments {
    enum Parameter: String {
        case uri, disposition, target, width
    }

    private enum Output: String {
        case pane, uri
    }

    static let descriptor = ExecutableCommandDescriptor(
        id: CommandID.openURI,
        title: "Open URI",
        subtitle: "Open a URI or prepare a named pane target",
        systemImage: "arrow.up.forward.app",
        parameterSummary: "Open {\(Parameter.uri.rawValue)} in {\(Parameter.disposition.rawValue)}",
        parameters: [
            PluginCommandParameter(
                id: Parameter.uri.rawValue,
                placeholder: "uri",
                kind: .text,
                semanticType: .uri,
                isOptional: true
            ),
            PluginCommandParameter(
                id: Parameter.disposition.rawValue,
                placeholder: "disposition",
                kind: .entity,
                semanticType: .string,
                isOptional: true
            ),
            PluginCommandParameter(
                id: Parameter.target.rawValue,
                placeholder: "pane target",
                kind: .text,
                semanticType: .pane,
                isOptional: true
            ),
            PluginCommandParameter(
                id: Parameter.width.rawValue,
                placeholder: "width (px or fraction)",
                kind: .text,
                semanticType: .string,
                isOptional: true
            ),
        ],
        outputFields: [
            PluginCommandOutputField(id: Output.pane.rawValue, label: "Pane Target", semanticType: .pane),
            PluginCommandOutputField(id: Output.uri.rawValue, label: "URI", semanticType: .uri),
        ],
        dispositionSupport: .allPaneTargets(default: .currentPane),
        scope: "window",
        executionMode: "ui",
        source: "mac_app"
    )

    static func opened(uri: CommandValue, pane: CommandValue = .null) -> CommandDispatchResult {
        .executed(.object([Output.pane.rawValue: pane, Output.uri.rawValue: uri]))
    }

    static func workspaceResult(uri: String, outcome: CommandDispatchResult) -> CommandDispatchResult {
        outcome.isExecuted ? opened(uri: .string(uri)) : outcome
    }

    static func openSystemTarget(
        _ target: ResolvedWorkspaceURL,
        disposition: OpenDisposition? = nil,
        hasPaneOptions: Bool = false,
        using open: (URL) async -> Bool
    ) async -> CommandDispatchResult {
        guard !hasPaneOptions, disposition == nil || disposition == .externalApp else {
            return .unavailable(reason: "This link opens in an external app and cannot be placed in a pane.")
        }
        if let scheme = target.url.scheme, OpenableWorkspaceAddress.isRegisteredAppScheme(scheme) {
            return .failed(reason: "Unsupported \(scheme):// URI: \(target.url.absoluteString)")
        }
        guard await open(target.url) else {
            return .failed(reason: "No handler available for URI: \(target.url.absoluteString)")
        }
        return opened(uri: .string(target.url.absoluteString))
    }

    let uri: String?
    let target: String?
    let disposition: OpenDisposition?
    let width: PaneWidthSpec?

    var hasPaneOptions: Bool { target != nil || width != nil }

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

    init() {
        uri = nil
        target = nil
        disposition = nil
        width = nil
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

        uri = try text(.uri)
        target = try text(.target)
        if let requestedDisposition = try text(.disposition) {
            guard let result = OpenDisposition(wireValue: requestedDisposition) else {
                throw InvalidValue(parameter: Parameter.disposition.rawValue, expected: "a supported open disposition")
            }
            disposition = result
        } else {
            disposition = nil
        }

        if let rawWidth = arguments[Parameter.width.rawValue], rawWidth != .null {
            let input: String?
            switch rawWidth {
            case .string, .int, .unsignedInt, .double:
                input = rawWidth.displayText
            default:
                input = nil
            }
            guard let value = PaneWidthSpec.parse(input) else {
                throw InvalidValue(parameter: Parameter.width.rawValue, expected: "a positive fraction or pixel width")
            }
            width = value
        } else {
            width = nil
        }
    }
}

extension WorkspaceRootView {
    func dispatchOpenURICommand(_ input: CommandInvocationInput, canPrompt: Bool) async -> CommandDispatchResult {
        if canPrompt, input.arguments.isEmpty {
            let command = BuiltInExecutableCommands.openURI
            let composition = LauncherPipelineComposition(
                canonicalCommandID: command.id,
                title: command.title,
                parameterSummary: command.parameterSummary,
                baseParameters: command.parameters,
                outputFields: command.outputFields,
                snapshot: capturePipelineContext(input)
            )
            launcherSession.open(LauncherPresentationState(
                spec: LauncherPresetSpec(tab: .commands, pathScope: nil, query: ""),
                querySelection: .end,
                selectionToken: UUID(),
                composition: composition
            ))
            return .executed(nil)
        }
        if input.mode == .interactive {
            await prepareURICommandNavigation()
        }
        return await executeOpenURICommand(input: input)
    }

    /// Single scene-side executor for `workspace.open-uri`.
    /// Accepts optional `uri`, optional `target` (named pane or prior pane UUID),
    /// optional `disposition` (`current-pane`, `split-right`, `split-below`, `new-tab`, `background-tab`, `new-window`),
    /// and optional `width` (fraction `0..<1` or pixels).
    /// Returns `{"pane": "<resolved-target>", "uri": "<uri-or-null>"}`.
    func executeOpenURICommand(input: CommandInvocationInput) async -> CommandDispatchResult {
        let arguments: OpenURIArguments
        do {
            arguments = try OpenURIArguments(input.arguments)
        } catch {
            return .failed(reason: error.localizedDescription)
        }
        return await executeOpenURI(
            address: arguments.uri.map(WorkspaceURIAddress.init),
            arguments: arguments,
            input: input
        )
    }

    #if targetEnvironment(macCatalyst)
    func openURIFromMacApp(_ address: WorkspaceURIAddress, disposition: OpenDisposition?, activate: Bool) async -> CommandDispatchResult {
        await prepareURICommandNavigation()
        return await executeOpenURI(
            address: address,
            arguments: OpenURIArguments(),
            input: .programmatic(disposition: disposition),
            defaultBrowserDisposition: WorkspaceNavigator.browserDefaultDisposition,
            activate: activate
        )
    }
    #endif

    private func executeOpenURI(
        address: WorkspaceURIAddress?,
        arguments: OpenURIArguments,
        input: CommandInvocationInput,
        defaultBrowserDisposition: OpenDisposition = .currentPane,
        activate: Bool = false
    ) async -> CommandDispatchResult {
        let explicitTarget = arguments.target
        let requestedDisposition = arguments.disposition ?? input.disposition
        var disposition = requestedDisposition ?? .currentPane

        let resolvedSelection: WorkspaceSidebarSelection
        let resolvedURIValue: CommandValue
        #if !targetEnvironment(macCatalyst)
        guard !arguments.hasPaneOptions else {
            return .unavailable(reason: "Named panes and pane sizing are available on Mac.")
        }
        if let requestedDisposition, requestedDisposition != .currentPane, requestedDisposition != .externalApp {
            return .unavailable(reason: "This device opens links in the current workspace.")
        }
        var resolvedPluginTarget: PluginNavigationTarget?
        #endif

        if let address {
            let rawURI = address.rawValue
            if case .workspace(let route) = address.destination {
                guard !arguments.hasPaneOptions else {
                    return .unavailable(reason: "Workspace links select their own workspace.")
                }
                if case .note(let link) = route {
                    let effective = requestedDisposition ?? link.disposition
                    #if !targetEnvironment(macCatalyst)
                    if let effective, effective != .currentPane {
                        return .unavailable(reason: "This device opens links in the current workspace.")
                    }
                    #endif
                    if link.matches(
                        groupID: store.groupID, groupName: store.groupName,
                        matchesLocalWhenUnspecified: true
                    ), link.groupID != nil || link.groupName != nil || store.groupID == nil,
                       effective != .newWindow && effective != .externalApp {
                        let target = link.withDisposition(effective)
                        guard navigateToDeepLink(target, existingOnly: true, sourcePaneID: input.sourcePaneID) else {
                            return .unavailable(reason: "That note is unavailable.")
                        }
                        return OpenURIArguments.opened(uri: .string(rawURI))
                    }
                }
                guard input.pipelineExecution?.isComposite != true else {
                    return .unavailable(reason: "This link changes workspace or window and must be opened on its own.")
                }
                #if targetEnvironment(macCatalyst)
                guard let open = WorkspaceCommandRouter.shared.openOwnedURI else {
                    return .unavailable(reason: "Workspace navigation unavailable.")
                }
                return OpenURIArguments.workspaceResult(
                    uri: rawURI, outcome: await open(route, requestedDisposition, input.mode == .interactive)
                )
                #else
                if case .folder = route {
                    return .unavailable(reason: "Opening a local folder is available on Mac.")
                }
                guard input.mode == .interactive, let onOpenOwnedURI else {
                    return .unavailable(reason: "This link requires opening another workspace interactively.")
                }
                return OpenURIArguments.workspaceResult(
                    uri: rawURI, outcome: await onOpenOwnedURI(route, requestedDisposition)
                )
                #endif
            }
            if let resolved = WorkspaceNavigator.resolveURIURL(address, pluginHost: store.pluginHost) {
                if resolved.destination == .system || disposition == .externalApp {
                    return await OpenURIArguments.openSystemTarget(
                        resolved, disposition: requestedDisposition, hasPaneOptions: arguments.hasPaneOptions
                    ) { url in
                        await withCheckedContinuation { continuation in
                            openURL(url) { continuation.resume(returning: $0) }
                        }
                    }
                }
                switch resolved.destination {
                case .browser:
                    disposition = requestedDisposition ?? defaultBrowserDisposition
                    resolvedSelection = .web(url: resolved.url.absoluteString)
                    resolvedURIValue = .string(resolved.url.absoluteString)
                case .plugin(let pane):
                    let target = pane.navigationTarget
                    #if !targetEnvironment(macCatalyst)
                    resolvedPluginTarget = target
                    #endif
                    resolvedSelection = .pluginPane(target.descriptor)
                    #if targetEnvironment(macCatalyst)
                    disposition = WorkspaceNavigator.pluginDisposition(for: target, requested: requestedDisposition, surface: .launcher)
                    #endif
                    resolvedURIValue = .string(resolved.url.absoluteString)
                case .system:
                    return .unavailable(reason: "The URI could not be opened.")
                }
            } else if let selection = store.resolveSelection(forDeepLinkPath: rawURI, existingOnly: true) {
                guard disposition != .externalApp else {
                    return .unavailable(reason: "This workspace path opens inside Spiti+.")
                }
                resolvedSelection = selection
                resolvedURIValue = .string(rawURI)
            } else {
                return .failed(reason: "Unsupported or invalid URI: \(rawURI)")
            }
        } else {
            #if !targetEnvironment(macCatalyst)
            return .unavailable(reason: "Opening an empty pane is available on Mac.")
            #else
            let title = explicitTarget.map { "Waiting for \($0)…" } ?? "Waiting for command…"
            resolvedSelection = .pendingURI(title: title)
            resolvedURIValue = .null
            #endif
        }

        let resolvedPaneTarget: CommandValue
        #if targetEnvironment(macCatalyst)
        if disposition == .newWindow {
            guard !arguments.hasPaneOptions else {
                return .unavailable(reason: "Opening a new window does not support a named pane or pane width.")
            }
            guard address != nil, let openInNewWindow = macOpenInNewWindowHandler else {
                return .failed(reason: "Opening a window requires a URI.")
            }
            let placed = WorkspaceNavigator.execute(
                selection: resolvedSelection, disposition: disposition,
                sourcePaneID: input.sourcePaneID, controller: layoutController,
                availableSize: macSplitContainerSize, openExternalURL: { _ in },
                openInNewWindow: { selection, autoFocus in
                    openInNewWindow(selection, autoFocus, nil)
                }
            )
            return placed ? OpenURIArguments.opened(uri: resolvedURIValue)
                : .unavailable(reason: "Could not open a new workspace window.")
        }
        guard disposition != .externalApp else {
            return .unavailable(reason: "Opening an external app requires a URI.")
        }
        guard let target = layoutController.openOrReuseTargetPane(
            selection: resolvedSelection,
            explicitTargetName: explicitTarget,
            disposition: disposition,
            widthSpec: arguments.width,
            rootContainerWidth: macSplitContainerSize.width,
            availableSize: macSplitContainerSize,
            sourcePaneID: input.sourcePaneID,
            onPendingPaneCreated: { paneID in
                input.pipelineExecution?.onFailure {
                    layoutController.closePendingPane(id: paneID)
                }
            }
        ) else { return .staleTarget(label: explicitTarget ?? "Pane") }
        if activate { MacMenuBarBridge.shared.activateApp() }
        resolvedPaneTarget = .string(target)
        #else
        guard openURISelection(resolvedSelection, pluginTarget: resolvedPluginTarget, disposition: disposition) else {
            return .unavailable(reason: "That destination is unavailable on this device.")
        }
        resolvedPaneTarget = .null
        #endif

        return OpenURIArguments.opened(uri: resolvedURIValue, pane: resolvedPaneTarget)
    }
}

#if targetEnvironment(macCatalyst)
extension WorkspaceNavigator {
    static func openURIFromMacApp(
        _ address: WorkspaceURIAddress,
        disposition: OpenDisposition?,
        hasWindow: Bool,
        windowlessPluginHost: () async -> SpitiPluginHost?,
        openOwnedURI: (WorkspaceOwnedURI) async -> CommandDispatchResult,
        openSystemURL: (URL) async -> Bool,
        openInWorkspace: (WorkspaceURIAddress) async -> CommandDispatchResult
    ) async -> CommandDispatchResult {
        switch address.destination {
        case .workspace(let route):
            return OpenURIArguments.workspaceResult(uri: address.rawValue, outcome: await openOwnedURI(route))
        case .url(let addressType):
            // A windowless external link can use the system without creating a workspace window.
            // A plugin pane is always resolved in the host of the receiving window.
            if !hasWindow, case .external = addressType {
                guard let resolved = resolveURIURL(address, pluginHost: await windowlessPluginHost()) else {
                    return .failed(reason: "Invalid URI: \(address.rawValue)")
                }
                if resolved.destination == .system {
                    return await OpenURIArguments.openSystemTarget(resolved, disposition: disposition, using: openSystemURL)
                }
            }
            return await openInWorkspace(address)
        case .logicalPath:
            return .failed(reason: "Invalid URI: \(address.rawValue)")
        }
    }
}
#endif
