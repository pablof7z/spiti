import Foundation
import SpitiPluginKit
import SwiftUI

/// Validates the wire values for Open before navigation can change pane state.
struct OpenURIArguments {
    enum Parameter: String {
        case uri, disposition, target, width
    }

    private enum Output: String {
        case pane, uri
    }

    static let descriptor = ExecutableCommandDescriptor(
        id: CommandID.openURI,
        title: "Open",
        subtitle: "Open a path, URI, or current pane",
        systemImage: "arrow.up.forward.app",
        parameterSummary: "Open {\(Parameter.uri.rawValue)} in {\(Parameter.disposition.rawValue)}",
        parameters: [
            PluginCommandParameter(
                id: Parameter.uri.rawValue,
                placeholder: "path or URI",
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
            PluginCommandOutputField(id: Output.pane.rawValue, label: "Pane Target", semanticType: .pane, mayBeMissing: true),
            PluginCommandOutputField(id: Output.uri.rawValue, label: "URI", semanticType: .uri, mayBeMissing: true),
        ],
        dispositionSupport: .navigable(default: .currentPane, supported: Set(supportedDispositions)),
        scope: "window",
        executionMode: "ui",
        source: "mac_app"
    )

    static func opened(uri: CommandValue, pane: CommandValue = .null) -> CommandDispatchResult {
        .executed(.object([Output.pane.rawValue: pane, Output.uri.rawValue: uri]))
    }

    static func placedPane(_ result: CommandDispatchResult) -> Bool {
        result.returnedValue?.field(Output.pane.rawValue)?.stringValue != nil
    }

    static func workspaceResult(uri: String, outcome: CommandDispatchResult) -> CommandDispatchResult {
        outcome.isExecuted ? opened(uri: .string(uri)) : outcome
    }

    static func systemResult(_ outcome: WorkspaceNavigator.SystemURIOpenOutcome) -> CommandDispatchResult {
        switch outcome {
        case .opened(let url): return opened(uri: .string(url.absoluteString))
        case .unavailable(let reason): return .unavailable(reason: reason)
        case .failed(let reason): return .failed(reason: reason)
        }
    }

    let uri: String?
    let target: String?
    let disposition: OpenDisposition?
    let width: SplitPaneSize?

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
            guard let value = SplitPaneSize.parse(input) else {
                throw InvalidValue(parameter: Parameter.width.rawValue, expected: "a positive fraction or pixel width")
            }
            width = value
        } else {
            width = nil
        }
    }
}

extension WorkspaceRootView {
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

    private func executeOpenURI(
        address: WorkspaceURIAddress?,
        arguments: OpenURIArguments,
        input: CommandInvocationInput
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
        var resolvedPluginTarget: PluginNavigationTarget?
        #endif
        if let requestedDisposition, requestedDisposition != .externalApp,
           !OpenURIArguments.supportedDispositions.contains(requestedDisposition.baseDisposition) {
            return .unavailable(reason: "This device opens links in the current workspace.")
        }

        if let address {
            let rawURI = address.rawValue
            if case .workspace(let owned) = address.destination {
                switch WorkspaceNavigator.ownedURIDestination(
                    owned,
                    groupID: store.groupID, groupName: store.groupName,
                    disposition: requestedDisposition,
                    allowsWorkspaceChange: input.pipelineExecution?.isMultiStep != true
                ) {
                case .existingNote(let target):
                    guard let selection = store.resolveSelection(forDeepLinkPath: target.path, existingOnly: true) else {
                        return .unavailable(reason: "That note is unavailable.")
                    }
                    disposition = target.disposition ?? .currentPane
                    resolvedSelection = selection
                    resolvedURIValue = .string(rawURI)
                case .workspace(let route):
                    guard !arguments.hasPaneOptions else {
                        return .unavailable(reason: "Workspace links select their own workspace.")
                    }
                    guard let onOpenOwnedURI else {
                        return .unavailable(reason: "Workspace navigation unavailable.")
                    }
                    let outcome = await onOpenOwnedURI(route, requestedDisposition, input.mode == .interactive)
                    return OpenURIArguments.workspaceResult(uri: rawURI, outcome: outcome)
                case .unavailable(let reason):
                    return .unavailable(reason: reason)
                }
            } else if let resolved = WorkspaceNavigator.resolveURIURL(address, pluginHost: store.pluginHost) {
                let selection: WorkspaceSidebarSelection? = WorkspaceNavigator.dispatchResolvedURL(
                    resolved,
                    externally: disposition == .externalApp,
                    openBrowser: { url in .web(url: url.absoluteString) },
                    openPluginPane: { pane in
                        let target = pane.navigationTarget
                        #if targetEnvironment(macCatalyst)
                        disposition = WorkspaceNavigator.pluginDisposition(
                            for: target, requested: requestedDisposition, surface: .launcher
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
                        resolved, disposition: requestedDisposition, hasPaneOptions: arguments.hasPaneOptions
                    ) { url in
                        await withCheckedContinuation { continuation in
                            openURL(url) { continuation.resume(returning: $0) }
                        }
                    }
                    return OpenURIArguments.systemResult(outcome)
                }
                resolvedSelection = selection
                resolvedURIValue = .string(resolved.url.absoluteString)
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
            let title = PaneCommandTarget(explicitTarget)?.name.map { "Waiting for \($0)…" } ?? "Waiting for command…"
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
            guard let openInNewWindow = macOpenInNewWindowHandler else {
                return .unavailable(reason: "Detached windows unavailable.")
            }
            if address == nil {
                let pane = input.sourcePaneID.flatMap { id in
                    layoutController.tabs.lazy.compactMap { $0.root.pane(id: id) }.first
                } ?? layoutController.activePane
                let isDetachable: Bool
                if case .newDraft = pane.selection {
                    isDetachable = true
                } else {
                    isDetachable = pane.selection.persistedSelection != .empty
                }
                guard isDetachable else {
                    return .failed(reason: "Opening a window requires a URI or detachable pane.")
                }
                openInNewWindow(pane.selection, false, pane.webTitle)
                return OpenURIArguments.opened(uri: .null)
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
        ) else { return .staleTarget(label: PaneCommandTarget(explicitTarget)?.name ?? "Pane") }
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
