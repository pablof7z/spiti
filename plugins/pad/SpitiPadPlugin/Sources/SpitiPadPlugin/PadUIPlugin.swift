import Foundation
import SpitiPluginKit
import SwiftUI

/// Highlights and discussions anchored to the text of a note.
@MainActor
public final class PadUIPlugin:
    SpitiUIPlugin,
    PluginEditorDecorationProviding,
    PluginEditorOverlayProviding,
    PluginEditorSelectionActionProviding,
    PluginEditorToolbarProviding,
    PluginPathOverflowActionProviding,
    PluginLauncherCommandProviding
{
    public let pluginID: String = "pad"
    public let displayName: String = "Pad"

    public static let annotateToolbarModeID: String = "annotate"

    private struct CacheKey: Hashable {
        let contextID: ObjectIdentifier
        let logicalPath: String
    }

    private struct CacheEntry {
        var threads: [PadThreadDTO]
        var loadedDocumentRevision: Int
    }

    private struct AutoHighlightRecord: Equatable {
        let documentRevision: Int
        let range: Range<Int>
    }

    private var threadCache: [CacheKey: CacheEntry] = [:]
    private var inFlightLoads: [CacheKey: Task<Void, Never>] = [:]
    private var lockedHighlightKeys: Set<CacheKey> = []
    private var lastAutoHighlightedByKey: [CacheKey: AutoHighlightRecord] = [:]
    var pendingCommentCompletions: [UUID: @MainActor (String?) -> Void] = [:]

    public init() {}

    public func onHostAttached(context: any PluginHostContext) {
        let contextID = ObjectIdentifier(context)
        for (key, task) in inFlightLoads where key.contextID == contextID {
            task.cancel()
        }
        inFlightLoads = inFlightLoads.filter { $0.key.contextID != contextID }
        threadCache = threadCache.filter { $0.key.contextID != contextID }
        lockedHighlightKeys = lockedHighlightKeys.filter { $0.contextID != contextID }
        lastAutoHighlightedByKey = lastAutoHighlightedByKey.filter { $0.key.contextID != contextID }
    }

    public func editorDecorations(
        for logicalPath: String,
        context: any PluginHostContext
    ) -> [PluginEditorDecoration] {
        let threads = cachedThreadsAndScheduleRefresh(for: logicalPath, context: context)
        var decorations: [PluginEditorDecoration] = []
        decorations.reserveCapacity(threads.count)
        for thread in threads {
            guard thread.resolvedAnchor.status != "orphaned",
                  let start = thread.resolvedAnchor.utf16Start,
                  let end = thread.resolvedAnchor.utf16End else {
                continue
            }
            let s = Int(start)
            let e = Int(max(start, end))
            let style: PluginEditorDecorationStyle = (s == e)
                ? .caretMarker(.orange)
                : .highlight(thread.isHighlight ? .yellow : .orange)
            let label = thread.messages.first.map { "Pad comment: \($0.body)" } ?? "Pad highlight"
            decorations.append(
                PluginEditorDecoration(
                    id: thread.id,
                    pluginID: pluginID,
                    utf16SourceRange: s..<e,
                    style: style,
                    accessibilityLabel: label,
                    showsPreview: !thread.isHighlight
                )
            )
        }
        return decorations
    }

    public func onEditorDecorationTapped(
        decorationID: String,
        logicalPath: String,
        context: any PluginHostContext
    ) {
        context.editor.focusEditorDecoration(
            PluginScopedID(pluginID: pluginID, id: decorationID),
            logicalPath: logicalPath
        )
    }

    public func editorSelectionActions(
        selection: PluginEditorSelection,
        context: any PluginHostContext
    ) -> [PluginEditorSelectionAction] {
        let title = selection.isCollapsed ? "Comment Here" : "Comment on Selection"
        let pid = pluginID
        let comment = PluginEditorSelectionAction(
            id: "pad.comment-selection",
            title: title,
            systemImage: "text.bubble"
        ) { [weak context] in
            guard let context else { return }
            context.editor.presentEditorOverlay(
                PluginEditorOverlay(
                    id: "pad.new",
                    pluginID: pid,
                    logicalPath: selection.logicalPath,
                    anchorRange: selection.utf16SourceRange
                )
            )
        }
        guard !selection.isCollapsed else { return [comment] }
        let highlight = PluginEditorSelectionAction(
            id: "pad.highlight-selection",
            title: "Highlight",
            systemImage: "highlighter"
        ) { [weak self, weak context] in
            guard let self, let context else { return }
            Task { @MainActor in
                let saved = await self.createThread(
                    body: nil,
                    range: selection.utf16SourceRange,
                    logicalPath: selection.logicalPath,
                    context: context
                ) != nil
                if !saved {
                    context.presentSheet(AnyView(
                        ContentUnavailableView {
                            Label("Couldn’t Save Highlight", systemImage: "highlighter")
                        } description: {
                            Text("Select the text again to retry.")
                        } actions: {
                            Button("Done") { context.dismissSheet() }
                        }
                    ))
                }
            }
        }
        return [highlight, comment]
    }

    public func pathOverflowActions(
        for resourceKind: String,
        logicalPath: String,
        context: any PluginHostContext
    ) -> [PluginPathOverflowAction] {
        guard resourceKind == PluginResourceKind.note else { return [] }
        return [
            PluginPathOverflowAction(
                id: "pad.comments",
                title: "Annotations",
                systemImage: "highlighter"
            ) { [weak self, weak context] in
                guard let self, let context else { return }
                self.toggleAnnotationToolbar(for: logicalPath, context: context)
            }
        ]
    }

    // MARK: - Modeless Annotation Toolbar

    private var annotateToolbarScopedID: PluginScopedID {
        PluginScopedID(pluginID: pluginID, id: Self.annotateToolbarModeID)
    }

    func toggleAnnotationToolbar(for logicalPath: String, context: any PluginHostContext) {
        if context.editor.editorToolbarMode(for: logicalPath) == annotateToolbarScopedID {
            context.editor.setEditorToolbarMode(nil, logicalPath: logicalPath)
        } else {
            _ = cachedThreadsAndScheduleRefresh(for: logicalPath, context: context)
            context.editor.setEditorToolbarMode(annotateToolbarScopedID, logicalPath: logicalPath)
        }
    }

    public func editorToolbar(
        for modeID: String,
        logicalPath: String,
        hasSelection: Bool,
        context: any PluginHostContext
    ) -> PluginEditorToolbarDescriptor? {
        guard modeID == Self.annotateToolbarModeID else { return nil }
        let key = CacheKey(contextID: ObjectIdentifier(context), logicalPath: logicalPath)
        let threads = cachedThreadsAndScheduleRefresh(for: logicalPath, context: context)
        let isHighlightLocked = lockedHighlightKeys.contains(key)
        let countBadge = threads.isEmpty ? nil : "\(threads.count)"

        let highlightItem = PluginEditorToolbarItem(
            id: "pad.toolbar.highlight",
            title: isHighlightLocked ? "Highlight Tool (Active)" : (hasSelection ? "Highlight Selection" : "Highlight Tool"),
            systemImage: "highlighter",
            isSelected: isHighlightLocked,
            kind: .action { [weak self, weak context] in
                guard let self, let context else { return }
                if self.lockedHighlightKeys.contains(key) {
                    self.lockedHighlightKeys.remove(key)
                    self.lastAutoHighlightedByKey.removeValue(forKey: key)
                    context.editor.invalidateEditorToolbar()
                } else if let selection = context.editor.currentSelection,
                          selection.logicalPath == logicalPath,
                          !selection.isCollapsed {
                    self.createHighlight(for: selection, context: context)
                } else {
                    self.lockedHighlightKeys.insert(key)
                    context.editor.invalidateEditorToolbar()
                }
            }
        )

        let commentItem = PluginEditorToolbarItem(
            id: "pad.toolbar.comment",
            title: hasSelection ? "Comment on Selection" : "Comment Here",
            systemImage: "text.bubble",
            kind: .action { [weak self, weak context] in
                guard let self, let context else { return }
                let range: Range<Int>
                if let sel = context.editor.currentSelection, sel.logicalPath == logicalPath {
                    range = sel.utf16SourceRange
                } else {
                    range = 0..<0
                }
                context.editor.presentEditorOverlay(
                    PluginEditorOverlay(
                        id: "pad.new",
                        pluginID: self.pluginID,
                        logicalPath: logicalPath,
                        anchorRange: range
                    )
                )
            }
        )

        let indexItem = PluginEditorToolbarItem(
            id: "pad.toolbar.index",
            title: "Annotations List",
            systemImage: "list.bullet.rectangle",
            badgeText: countBadge,
            kind: .popover { [weak self, weak context] in
                guard let self, let context else { return AnyView(EmptyView()) }
                return AnyView(
                    PadAnnotationsPopoverView(
                        plugin: self,
                        logicalPath: logicalPath,
                        context: context
                    )
                )
            }
        )

        return PluginEditorToolbarDescriptor(
            id: annotateToolbarScopedID,
            title: "Annotations",
            items: [highlightItem, commentItem, indexItem]
        )
    }

    public func onEditorSelectionSettled(
        _ selection: PluginEditorSelection,
        modeID: String,
        context: any PluginHostContext
    ) {
        guard modeID == Self.annotateToolbarModeID, !selection.isCollapsed else { return }
        let key = CacheKey(contextID: ObjectIdentifier(context), logicalPath: selection.logicalPath)
        guard lockedHighlightKeys.contains(key) else { return }

        let docRevision = context.noteData.documentRevision(for: selection.logicalPath)
        let record = AutoHighlightRecord(documentRevision: docRevision, range: selection.utf16SourceRange)
        if lastAutoHighlightedByKey[key] == record {
            return
        }
        let existingThreads = threadCache[key]?.threads ?? []
        let alreadyHighlighted = existingThreads.contains { thread in
            thread.resolvedAnchor.status != "orphaned"
                && thread.resolvedAnchor.utf16Start.map(Int.init) == selection.utf16SourceRange.lowerBound
                && thread.resolvedAnchor.utf16End.map(Int.init) == selection.utf16SourceRange.upperBound
        }
        guard !alreadyHighlighted else { return }

        lastAutoHighlightedByKey[key] = record
        createHighlight(for: selection, context: context)
    }

    public func onEditorToolbarModeDismissed(
        modeID: String,
        logicalPath: String,
        context: any PluginHostContext
    ) {
        guard modeID == Self.annotateToolbarModeID else { return }
        let key = CacheKey(contextID: ObjectIdentifier(context), logicalPath: logicalPath)
        lockedHighlightKeys.remove(key)
        lastAutoHighlightedByKey.removeValue(forKey: key)
    }

    private func createHighlight(
        for selection: PluginEditorSelection,
        context: any PluginHostContext
    ) {
        Task { @MainActor [weak self, weak context] in
            guard let self, let context else { return }
            _ = await self.createThread(
                body: nil,
                range: selection.utf16SourceRange,
                logicalPath: selection.logicalPath,
                context: context
            )
        }
    }

    public func editorAnnotationCard(
        for decorationID: String,
        logicalPath: String,
        isFocused: Bool,
        context: any PluginHostContext,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView? {
        let threads = cachedThreadsAndScheduleRefresh(for: logicalPath, context: context)
        let match = threads.first(where: { $0.id == decorationID })
        return AnyView(
            PadAnnotationCardView(
                plugin: self,
                threadID: decorationID,
                thread: match,
                logicalPath: logicalPath,
                isFocused: isFocused,
                context: context,
                onDismiss: onDismiss
            )
        )
    }

    public func editorOverlayView(
        for overlay: PluginEditorOverlay,
        context: any PluginHostContext,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView? {
        guard overlay.id == "pad.new" else { return nil }
        return AnyView(
            PadNewCommentCardView(
                plugin: self,
                overlay: overlay,
                context: context,
                onDismiss: onDismiss
            )
        )
    }

    // MARK: - Instance-Scoped Async Thread Cache

    private func cachedThreadsAndScheduleRefresh(
        for logicalPath: String,
        context: any PluginHostContext
    ) -> [PadThreadDTO] {
        let key = CacheKey(contextID: ObjectIdentifier(context), logicalPath: logicalPath)
        let currentRevision = context.noteData.documentRevision(for: logicalPath)
        if let entry = threadCache[key], entry.loadedDocumentRevision == currentRevision {
            return entry.threads
        }
        scheduleRefresh(for: logicalPath, context: context)
        return threadCache[key]?.threads ?? []
    }

    private func scheduleRefresh(for logicalPath: String, context: any PluginHostContext) {
        let key = CacheKey(contextID: ObjectIdentifier(context), logicalPath: logicalPath)
        guard inFlightLoads[key] == nil else { return }
        inFlightLoads[key] = Task { @MainActor [weak self, weak context] in
            defer { self?.inFlightLoads.removeValue(forKey: key) }
            while !Task.isCancelled {
                guard let self, let context else { return }
                let startRevision = context.noteData.documentRevision(for: logicalPath)
                let fetched = await Self.fetchThreads(logicalPath: logicalPath, context: context)
                guard !Task.isCancelled else { return }
                if context.noteData.documentRevision(for: logicalPath) != startRevision {
                    // Discard stale results from an older revision and immediately load the latest.
                    continue
                }
                let previous = self.threadCache[key]?.threads
                let changed = (previous != fetched)
                self.threadCache[key] = CacheEntry(
                    threads: fetched,
                    loadedDocumentRevision: startRevision
                )
                if changed {
                    context.editor.invalidateDecorations(for: logicalPath)
                }
                break
            }
        }
    }

    func refreshThreads(
        for logicalPath: String,
        context: any PluginHostContext
    ) async -> [PadThreadDTO] {
        let key = CacheKey(contextID: ObjectIdentifier(context), logicalPath: logicalPath)
        let startRevision = context.noteData.documentRevision(for: logicalPath)
        let fetched = await Self.fetchThreads(logicalPath: logicalPath, context: context)
        let previous = threadCache[key]?.threads
        threadCache[key] = CacheEntry(
            threads: fetched,
            loadedDocumentRevision: startRevision
        )
        if previous != fetched {
            context.editor.invalidateDecorations(for: logicalPath)
        }
        if context.noteData.documentRevision(for: logicalPath) != startRevision {
            scheduleRefresh(for: logicalPath, context: context)
        }
        return fetched
    }

    func createThread(
        body: String?,
        range: Range<Int>,
        logicalPath: String,
        context: any PluginHostContext
    ) async -> PadCreateThreadResponseDTO? {
        let request = PadCreateRequest(
            utf16Start: range.lowerBound,
            utf16End: range.upperBound,
            body: body
        )
        guard let response = try? await context.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: pluginID,
            actionID: "create",
            payload: request,
            author: context.editor.currentUserName,
            role: "human",
            returning: PadCreateThreadResponseDTO.self
        ) else {
            return nil
        }
        _ = await refreshThreads(for: logicalPath, context: context)
        context.editor.invalidateDecorations(for: logicalPath)
        return response
    }

    func replyToThread(
        threadID: String,
        body: String,
        logicalPath: String,
        context: any PluginHostContext
    ) async -> Bool {
        let request = PadReplyRequest(threadID: threadID, body: body)
        guard (try? await context.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: pluginID,
            actionID: "reply",
            payload: request,
            author: context.editor.currentUserName,
            role: "human"
        )) != nil else {
            return false
        }
        _ = await refreshThreads(for: logicalPath, context: context)
        context.editor.invalidateDecorations(for: logicalPath)
        return true
    }

    func deleteThread(
        threadID: String,
        logicalPath: String,
        context: any PluginHostContext
    ) async -> Bool {
        let request = PadDeleteRequest(threadID: threadID)
        guard (try? await context.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: pluginID,
            actionID: "delete",
            payload: request,
            author: context.editor.currentUserName,
            role: "human"
        )) != nil else {
            return false
        }
        _ = await refreshThreads(for: logicalPath, context: context)
        context.editor.invalidateDecorations(for: logicalPath)
        return true
    }

    private static func fetchThreads(
        logicalPath: String,
        context: any PluginHostContext
    ) async -> [PadThreadDTO] {
        guard let decoded = try? await context.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: "pad",
            actionID: "list",
            payload: EmptyPluginPayload(),
            author: context.editor.currentUserName,
            role: "human",
            returning: PadListResponseDTO.self
        ) else {
            return []
        }
        return decoded.threads
    }
}

// MARK: - Wire Models (matches plugins/pad/rust JSON)

struct PadCreateRequest: Encodable, Sendable {
    let utf16Start: Int
    let utf16End: Int
    let body: String?

    enum CodingKeys: String, CodingKey {
        case utf16Start = "utf16_start"
        case utf16End = "utf16_end"
        case body
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(utf16Start, forKey: .utf16Start)
        try container.encode(utf16End, forKey: .utf16End)
        try container.encodeIfPresent(body, forKey: .body)
    }
}

struct PadCreateThreadResponseDTO: Decodable, Equatable, Sendable {
    let threadID: String

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
    }
}

struct PadReplyRequest: Encodable, Sendable {
    let threadID: String
    let body: String

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
        case body
    }
}

struct PadDeleteRequest: Encodable, Sendable {
    let threadID: String

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
    }
}

struct PadListResponseDTO: Decodable, Sendable {
    let threads: [PadThreadDTO]
}

struct PadMessageDTO: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let role: String
    let author: String
    let body: String
    let atMs: Int64

    enum CodingKeys: String, CodingKey {
        case id, role, author, body
        case atMs = "at_ms"
    }
}

struct PadResolvedAnchorDTO: Codable, Equatable, Sendable {
    let status: String
    let utf16Start: UInt32?
    let utf16End: UInt32?
    let exact: String

    enum CodingKeys: String, CodingKey {
        case status, exact
        case utf16Start = "utf16_start"
        case utf16End = "utf16_end"
    }
}

struct PadThreadDTO: Identifiable, Decodable, Equatable, Sendable {
    let id: String
    let metadata: [String: PadPropertyValue]
    let createdAtMs: Int64
    let resolvedAnchor: PadResolvedAnchorDTO
    let messages: [PadMessageDTO]

    var isHighlight: Bool { messages.isEmpty }
    var commentPrompt: String { isHighlight ? "Comment…" : "Reply…" }
    var commentAction: String { isHighlight ? "Add Comment" : "Reply" }

    enum CodingKeys: String, CodingKey {
        case id, metadata, messages
        case createdAtMs = "created_at_ms"
        case resolvedAnchor = "resolved_anchor"
    }
}

struct PadPropertyValue: Decodable, Equatable, Sendable {
    let label: String

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let text = try? value.decode(String.self) {
            label = text
        } else if let flag = try? value.decode(Bool.self) {
            label = flag.description
        } else if let number = try? value.decode(Decimal.self) {
            label = number.description
        } else {
            label = try value.decode(Double.self).description
        }
    }
}
