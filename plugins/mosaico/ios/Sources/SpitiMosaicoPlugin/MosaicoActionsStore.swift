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

public struct MosaicoActionProjectionDelta: Equatable, Decodable, Sendable {
    public let revision: UInt64
    public let fullSnapshot: Bool
    public let actions: [MosaicoActionInspection]

    enum CodingKeys: String, CodingKey {
        case revision
        case fullSnapshot = "full_snapshot"
        case actions
    }
}

@MainActor
public enum MosaicoActionsStore {
    private struct ProjectionDeltaRequest: Encodable, Sendable {
        let sinceRevision: UInt64

        enum CodingKeys: String, CodingKey {
            case sinceRevision = "since_revision"
        }
    }

    private struct RenameActionRequest: Encodable, Sendable {
        let oldID: String
        let action: MosaicoActionDefinition

        enum CodingKeys: String, CodingKey {
            case oldID = "old_id"
            case action
        }
    }

    private struct DeleteActionRequest: Encodable, Sendable {
        let id: String
    }

    private struct InvocationInspectionRequest: Encodable, Sendable {
        let actionID: String
        let hasSelection: Bool

        enum CodingKeys: String, CodingKey {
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

    private static var cachedRevision: UInt64 = 0
    private static var cachedGroupID: String?
    private static var cachedInspections: [MosaicoActionInspection] = []
    private static var cachedTitlesByLowerID: [String: String] = [:]

    public static func cachedTitle(for actionID: String) -> String? {
        cachedTitlesByLowerID[actionID.lowercased()]
    }

    public static func fetchInspectedActions(
        context: any PluginHostContext
    ) async -> [MosaicoActionInspection] {
        let groupID = context.activeGroupID
        if groupID != cachedGroupID {
            cachedGroupID = groupID
            cachedRevision = 0
            cachedInspections = []
            cachedTitlesByLowerID = [:]
        }
        guard let delta = try? await context.queryPlugin(
            pluginID: "mosaico",
            queryID: "actions_projection_delta",
            params: ProjectionDeltaRequest(sinceRevision: cachedRevision),
            as: MosaicoActionProjectionDelta.self
        ) else {
            return cachedInspections
        }
        if delta.fullSnapshot {
            cachedInspections = delta.actions
            cachedTitlesByLowerID = Dictionary(
                delta.actions.map { ($0.action.id.lowercased(), $0.action.title) },
                uniquingKeysWith: { first, _ in first }
            )
        }
        cachedRevision = delta.revision
        return cachedInspections
    }

    public static func upsertAction(
        _ action: MosaicoActionDefinition,
        replacingID: String?,
        context: any PluginHostContext
    ) async throws {
        if let replacingID, replacingID.caseInsensitiveCompare(action.id) != .orderedSame {
            try await context.mutatePluginSettings(
                pluginID: "mosaico",
                mutationID: "rename_action",
                params: RenameActionRequest(oldID: replacingID, action: action)
            )
        } else {
            try await context.mutatePluginSettings(
                pluginID: "mosaico",
                mutationID: "upsert_action",
                params: action
            )
        }
        cachedRevision = 0
        _ = await fetchInspectedActions(context: context)
    }

    public static func deleteAction(
        id: String,
        context: any PluginHostContext
    ) async throws {
        try await context.mutatePluginSettings(
            pluginID: "mosaico",
            mutationID: "delete_action",
            params: DeleteActionRequest(id: id)
        )
        cachedRevision = 0
        _ = await fetchInspectedActions(context: context)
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
            actionID: id,
            hasSelection: hasSelection
        )
        return try? await context.queryPlugin(
            pluginID: "mosaico",
            queryID: "inspect_invoked_action",
            params: request,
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
