import Foundation
import SpitiExtensionPoints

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

    public init(key: String, question: String) {
        self.key = key
        self.question = question
    }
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

    public init(action: MosaicoActionDefinition, askPrompts: [MosaicoAskPromptSpec], usesSelection: Bool) {
        self.action = action
        self.askPrompts = askPrompts
        self.usesSelection = usesSelection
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

    public init(revision: UInt64, fullSnapshot: Bool, actions: [MosaicoActionInspection]) {
        self.revision = revision
        self.fullSnapshot = fullSnapshot
        self.actions = actions
    }
}

@MainActor
public enum MosaicoActionsStore {
    private struct GroupActionCache {
        var revision: UInt64 = 0
        var inspections: [MosaicoActionInspection] = []
        var titlesByLowerID: [String: String] = [:]
    }

    private static var cacheByGroupID: [String: GroupActionCache] = [:]

    private static func cacheKey(for groupID: String?) -> String {
        groupID ?? "__default__"
    }

    public static func cachedTitle(for actionID: String, groupID: String? = nil) -> String? {
        cacheByGroupID[cacheKey(for: groupID)]?.titlesByLowerID[actionID.lowercased()]
    }

    public static func fetchInspectedActions(
        runtime: MosaicoRuntime
    ) async -> [MosaicoActionInspection] {
        let key = cacheKey(for: runtime.services.workspace.activeGroupID)
        var entry = cacheByGroupID[key] ?? GroupActionCache()
        guard let client = runtime.client,
              let delta = try? await client.actionsProjectionDelta(sinceRevision: entry.revision) else {
            return entry.inspections
        }
        if delta.fullSnapshot {
            entry.inspections = delta.actions
            entry.titlesByLowerID = Dictionary(
                delta.actions.map { ($0.action.id.lowercased(), $0.action.title) },
                uniquingKeysWith: { first, _ in first }
            )
        }
        entry.revision = delta.revision
        cacheByGroupID[key] = entry
        return entry.inspections
    }

    public static func upsertAction(
        _ action: MosaicoActionDefinition,
        replacingID: String?,
        runtime: MosaicoRuntime
    ) async throws {
        try await runtime.requireClient().upsertAction(action, replacingID: replacingID)
        let key = cacheKey(for: runtime.services.workspace.activeGroupID)
        cacheByGroupID[key]?.revision = 0
        _ = await fetchInspectedActions(runtime: runtime)
    }

    public static func deleteAction(
        id: String,
        runtime: MosaicoRuntime
    ) async throws {
        try await runtime.requireClient().deleteAction(id: id)
        let key = cacheKey(for: runtime.services.workspace.activeGroupID)
        cacheByGroupID[key]?.revision = 0
        _ = await fetchInspectedActions(runtime: runtime)
    }

    static func inspectInvokedAction(
        id: String,
        runtime: MosaicoRuntime
    ) async -> MosaicoActionInspection? {
        guard let path = runtime.services.workspace.selectedLogicalPath,
              runtime.services.workspace.pathExists(path),
              let client = runtime.client else { return nil }
        let selection = runtime.services.editor.currentSelection
        let hasSelection = selection?.logicalPath == path
            && selection?.selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        return try? await client.inspectInvokedAction(id: id, hasSelection: hasSelection)
    }

    public static func previewAction(
        prompt: String,
        path: String,
        selection: String?,
        selectionOffset: Int?,
        inputs: [String: String] = [:],
        runtime: MosaicoRuntime
    ) async -> String? {
        guard let client = runtime.client else { return nil }
        return try? await client.previewAction(
            prompt: prompt,
            path: path,
            group: runtime.services.workspace.activeGroupID ?? "personal",
            selection: selection,
            selectionOffset: selectionOffset,
            inputs: inputs
        )
    }
}
