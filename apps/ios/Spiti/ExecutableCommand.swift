import Foundation
import SpitiPluginKit

/// Single authoritative descriptor for any parameterized or value-returning command
/// (built-in, UI plugin, or daemon headless command).
///
/// Consumed uniformly by Omnibar composition & `|` piping, `CommandPipelineSettingsView`,
/// `MacHooksSettingsView`, and `WorkspaceCommandRouter.listCommandDescriptors()`.
struct ExecutableCommandDescriptor: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let systemImage: String
    let parameterSummary: String?
    let parameters: [PluginCommandParameter]
    let outputFields: [PluginCommandOutputField]
    let dispositionSupport: PluginDispositionSupport?
    let scope: String
    let executionMode: String
    let source: String

    var producesOutput: Bool {
        !outputFields.isEmpty
    }

    var inputSchema: [String: CommandValue] {
        var schema: [String: CommandValue] = [:]
        for param in parameters {
            schema[param.id] = .string(param.semanticType.rawValue)
        }
        return schema
    }

    /// True if any parameter accepts a non-`.string` semantic type emitted by `upstreamFields`.
    func matchingAutoBindings(
        from upstreamFields: [PipelineUpstreamField]
    ) -> [String: CommandStepArgument] {
        var bindings: [String: CommandStepArgument] = [:]
        for param in parameters where param.semanticType.isTypedForPipeAutoBinding {
            // Prefer the most recent upstream step that produces a matching semantic type.
            if let match = upstreamFields.last(where: { $0.field.semanticType == param.semanticType }) {
                bindings[param.id] = .output(stepIndex: match.stepIndex, field: match.field.id)
            }
        }
        return bindings
    }
}

/// Authoritative catalog of built-in parameterized commands (single source of truth).
enum BuiltInExecutableCommands {
    static let openURIDispositionOptions: [(id: String, title: String, subtitle: String)] = [
        ("current-pane", "Current Pane", "Navigate the active pane"),
        ("split-right", "Split Right", "Open in a vertical split to the right"),
        ("split-below", "Split Below", "Open in a horizontal split below"),
        ("new-tab", "New Tab", "Open in a new foreground tab"),
        ("background-tab", "Background Tab", "Open in a new background tab"),
        ("new-window", "New Window", "Open in a new window"),
    ]

    static let openURI = ExecutableCommandDescriptor(
        id: CommandID.openURI,
        title: "Open URI",
        subtitle: "Open a URI or prepare a named pane target",
        systemImage: "arrow.up.forward.app",
        parameterSummary: "Open {uri} in {disposition}",
        parameters: [
            PluginCommandParameter(
                id: "uri",
                placeholder: "uri",
                kind: .text,
                semanticType: .uri,
                isOptional: true
            ),
            PluginCommandParameter(
                id: "disposition",
                placeholder: "disposition",
                kind: .entity,
                semanticType: .string,
                isOptional: true
            ),
            PluginCommandParameter(
                id: "target",
                placeholder: "pane target",
                kind: .text,
                semanticType: .pane,
                isOptional: true
            ),
            PluginCommandParameter(
                id: "width",
                placeholder: "width (px or 0.15-0.85)",
                kind: .text,
                semanticType: .string,
                isOptional: true
            ),
        ],
        outputFields: [
            PluginCommandOutputField(id: "pane", label: "Pane Target", semanticType: .pane),
            PluginCommandOutputField(id: "uri", label: "URI", semanticType: .uri),
        ],
        dispositionSupport: .allPaneTargets(default: .currentPane),
        scope: "window",
        executionMode: "ui",
        source: "mac_app"
    )

    static let all: [ExecutableCommandDescriptor] = [
        openURI,
    ]

    static func descriptor(for id: String) -> ExecutableCommandDescriptor? {
        let normalized = CommandID.normalize(id)
        return all.first { $0.id == normalized }
    }

    static func completeArgument(
        commandID: String,
        parameterID: String,
        query: String
    ) -> [PluginCommandCompletion] {
        guard CommandID.normalize(commandID) == CommandID.openURI,
              parameterID == "disposition" else {
            return []
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return openURIDispositionOptions
            .filter { q.isEmpty || $0.title.lowercased().contains(q) || $0.id.contains(q) }
            .map { opt in
                PluginCommandCompletion(
                    id: opt.id,
                    title: opt.title,
                    subtitle: opt.subtitle,
                    systemImage: "rectangle.split.2x1",
                    section: "Open Disposition"
                )
            }
    }

    static func displayTitle(
        commandID: String,
        parameterID: String,
        value: CommandValue
    ) -> String? {
        guard CommandID.normalize(commandID) == CommandID.openURI,
              parameterID == "disposition",
              let raw = value.stringValue else {
            return nil
        }
        return openURIDispositionOptions.first { $0.id == raw.lowercased() }?.title ?? raw
    }

    static func parseDisposition(_ raw: String?) -> OpenDisposition? {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else {
            return nil
        }
        switch normalized {
        case "current-pane", "current": return .currentPane
        case "split-right", "right": return .split(.right)
        case "split-below", "below", "down": return .split(.down)
        case "new-tab", "tab": return .newTab
        case "background-tab", "background": return .backgroundTab
        case "new-window", "window": return .newWindow
        default: return nil
        }
    }
}
