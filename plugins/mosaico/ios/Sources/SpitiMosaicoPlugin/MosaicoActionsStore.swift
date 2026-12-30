import Foundation
import SpitiPluginKit

/// One configured Mosaico Action stored in synced group plugin settings (`plugins.settings.mosaico`).
public struct MosaicoActionDefinition: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String
    public var title: String
    public var prompt: String
    public var askQuestion: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case prompt
        case askQuestion = "ask_question"
    }

    public init(id: String, title: String, prompt: String, askQuestion: String? = nil) {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.askQuestion = askQuestion
    }

    public static func slugify(_ title: String) -> String {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out = ""
        var prevDash = false
        for ch in lower {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                out.append(ch)
                prevDash = false
            } else if !prevDash && !out.isEmpty {
                out.append("-")
                prevDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "action" : String(out.prefix(64))
    }
}

public struct MosaicoGroupSettingsDTO: Equatable, Codable, Sendable {
    public var actions: [MosaicoActionDefinition]

    public init(actions: [MosaicoActionDefinition] = []) {
        self.actions = actions
    }
}

public struct MosaicoAskPromptSpec: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String { key }
    public let key: String
    public let question: String
}

public struct MosaicoActionInspection: Equatable, Codable, Sendable {
    public let action: MosaicoActionDefinition
    public let askPrompts: [MosaicoAskPromptSpec]
    public let usesSelection: Bool

    enum CodingKeys: String, CodingKey {
        case action
        case askPrompts = "ask_prompts"
        case usesSelection = "uses_selection"
    }
}

@MainActor
public enum MosaicoActionsStore {
    private struct InvocationInspectionRequest: Encodable, Sendable {
        let settings: MosaicoGroupSettingsDTO
        let actionID: String
        let hasSelection: Bool

        enum CodingKeys: String, CodingKey {
            case settings
            case actionID = "action_id"
            case hasSelection = "has_selection"
        }
    }

    private struct PreviewRequest: Encodable, Sendable {
        let prompt: String
        let context: RenderContext
    }

    private struct RenderContext: Encodable, Sendable {
        let path: String
        let group: String
        let selection: String?
        let selectionOffset: Int?
        let inputs: [String: String]

        enum CodingKeys: String, CodingKey {
            case path, group, selection, inputs
            case selectionOffset = "selection_offset"
        }
    }

    private struct PreviewResponse: Decodable, Sendable {
        let rendered: String
    }

    public static func loadActions(context: any PluginHostContext) -> [MosaicoActionDefinition] {
        context.pluginGroupSettings(MosaicoGroupSettingsDTO.self, for: "mosaico")?.actions ?? []
    }

    public static func saveActions(
        _ actions: [MosaicoActionDefinition],
        context: any PluginHostContext
    ) async throws {
        try await context.setPluginGroupSettings(
            MosaicoGroupSettingsDTO(actions: actions),
            for: "mosaico"
        )
    }

    public static func inspectAction(
        _ action: MosaicoActionDefinition,
        context: any PluginHostContext
    ) async -> MosaicoActionInspection? {
        try? await context.queryPlugin(
            pluginID: "mosaico",
            queryID: "inspect_action",
            params: action,
            as: MosaicoActionInspection.self
        )
    }

    static func inspectInvokedAction(
        id: String,
        context: any PluginHostContext
    ) async -> MosaicoActionInspection? {
        guard let path = context.selectedLogicalPath, context.workspace.pathExists(path) else { return nil }
        let selection = context.editor.currentSelection
        let hasSelection = selection?.logicalPath == path
            && selection?.selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let request = InvocationInspectionRequest(
            settings: MosaicoGroupSettingsDTO(actions: loadActions(context: context)),
            actionID: id,
            hasSelection: hasSelection
        )
        return try? await context.queryPlugin(
            pluginID: "mosaico", queryID: "inspect_invoked_action", params: request,
            as: MosaicoActionInspection.self
        )
    }

    public static func previewAction(
        prompt: String,
        path: String,
        selection: String?,
        selectionOffset: Int?,
        inputs: [String: String] = [:],
        context: any PluginHostContext
    ) async -> String? {
        let req = PreviewRequest(
            prompt: prompt,
            context: RenderContext(
                path: path,
                group: context.activeGroupID ?? "personal",
                selection: selection,
                selectionOffset: selectionOffset,
                inputs: inputs
            )
        )
        let response = try? await context.queryPlugin(
            pluginID: "mosaico",
            queryID: "preview_action",
            params: req,
            as: PreviewResponse.self
        )
        return response?.rendered
    }
}
