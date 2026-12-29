import Foundation
import SpitiPluginKit
import SwiftUI

/// Highlights and discussions anchored to the text of a note.
@MainActor
public final class PadUIPlugin:
    SpitiUIPlugin,
    PluginEditorDecorationProviding,
    PluginAnchoredBlockProviding,
    PluginEditorAccessoryProviding,
    PluginEditorOverlayProviding,
    PluginEditorSelectionActionProviding,
    PluginEditorToolbarProviding,
    PluginPathOverflowActionProviding,
    PluginLauncherCommandProviding
{
    public static let id = "pad"
    public let pluginID = PadUIPlugin.id
    public let displayName: String = "Pad"

    public static let annotateToolbarModeID: String = "annotate"

    private struct CacheKey: Hashable {
        let contextID: ObjectIdentifier
        let logicalPath: String
    }

    @MainActor
    private final class Projection {
        var threads: [PadThreadDTO] = []
        let review = PadReview()
        var revision: Int?
        var attachment: UInt64 = 0
        var load: Task<[PadThreadDTO], Never>?
    }

    private struct AutoHighlightRecord: Equatable {
        let documentRevision: Int
        let range: Range<Int>
    }

    private var anchoredHosts: [ObjectIdentifier: PluginAnchoredBlockHost] = [:]
    private var projections: [CacheKey: Projection] = [:]
    private var lockedHighlightKeys: Set<CacheKey> = []
    private var lastAutoHighlightedByKey: [CacheKey: AutoHighlightRecord] = [:]

    public init() {}

    public func onHostAttached(context: any PluginHostContext) {
        let contextID = ObjectIdentifier(context)
        for (key, projection) in projections where key.contextID == contextID {
            projection.attachment &+= 1
            projection.revision = nil
            projection.threads = []
        }
        lockedHighlightKeys = lockedHighlightKeys.filter { $0.contextID != contextID }
        lastAutoHighlightedByKey = lastAutoHighlightedByKey.filter { $0.key.contextID != contextID }
    }

    public func editorDecorations(
        for logicalPath: String,
        context: any PluginHostContext
    ) -> [PluginEditorDecoration] {
        let threads = projection(for: logicalPath, context: context).threads
        var decorations: [PluginEditorDecoration] = []
        decorations.reserveCapacity(threads.count)
        for thread in threads where thread.question == nil {
            guard thread.resolvedAnchor.status != "orphaned",
                  let start = thread.resolvedAnchor.utf16Start,
                  let end = thread.resolvedAnchor.utf16End else {
                continue
            }
            let s = Int(start)
            let e = Int(max(start, end))
            let style: PluginEditorDecorationStyle = (s == e)
                ? .caretMarker(.secondary)
                : .highlight(thread.isHighlight ? .yellow : .secondary)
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

    public func onAnchoredBlockHostAttached(_ host: PluginAnchoredBlockHost, context: any PluginHostContext) {
        anchoredHosts[ObjectIdentifier(context)] = host
    }

    public func anchoredBlocks(for logicalPath: String, context: any PluginHostContext) -> [PluginAnchoredBlock] {
        projection(for: logicalPath, context: context).threads.compactMap { thread in
            guard thread.question != nil, let range = thread.placement else { return nil }
            return PluginAnchoredBlock(
                id: thread.id,
                utf16SourceRange: range,
                contentVersion: String(thread.hashValue),
                acceptsFocus: true
            )
        }
    }

    public func makeAnchoredBlockView(
        input: PluginAnchoredBlockInput,
        actions: PluginBlockFocusActions,
        context: any PluginHostContext
    ) -> AnyView? {
        let state = projection(for: input.noteLogicalPath, context: context)
        guard let thread = state.threads.first(where: { $0.id == input.blockID }) else { return nil }
        return AnyView(PadQuestionView(
            thread: thread, review: state.review, logicalPath: input.noteLogicalPath,
            context: context, allowsEditing: input.allowsEditing, focusActions: actions,
            focusRequest: input.focusRequest
        ))
    }

    public func editorAccessory(
        logicalPath: String, origin: PluginEditorOrigin, surface: PluginEditorAccessorySurface, context: any PluginHostContext
    ) -> AnyView {
        let review = review(for: logicalPath, context: context)
        switch surface {
        case .editor:
            return AnyView(PadEditorReviewAccessory(plugin: self, logicalPath: logicalPath, origin: origin, context: context))
        case .annotation:
            return AnyView(PadAnnotationReviewAccessory(plugin: self, logicalPath: logicalPath, context: context, review: review))
        }
    }

    func revealQuestion(_ thread: PadThreadDTO, at path: String, origin: PluginEditorOrigin, context: any PluginHostContext) -> Bool {
        guard thread.placement != nil else { return false }
        return anchoredHosts[ObjectIdentifier(context)]?.focus(blockID: thread.id, in: origin, logicalPath: path) == true
    }

    func review(for logicalPath: String, context: any PluginHostContext) -> PadReview {
        projection(for: logicalPath, context: context).review
    }

    func sendReview(for logicalPath: String, context: any PluginHostContext) {
        let state = projection(for: logicalPath, context: context)
        let attachment = state.attachment
        state.review.send(threads: state.threads, logicalPath: logicalPath, context: context) { [weak self] _ in
            guard let self, state.attachment == attachment else { return }
            state.revision = nil
            _ = self.projection(for: logicalPath, context: context)
        }
    }

    public func onEditorDecorationTapped(
        decorationID: String,
        logicalPath: String,
        origin: PluginEditorOrigin,
        context: any PluginHostContext
    ) {
        context.editor.focusEditorDecoration(
            PluginScopedID(pluginID: pluginID, id: decorationID),
            in: origin,
            logicalPath: logicalPath
        )
    }

    public func editorSelectionActions(
        selection: PluginEditorSelection,
        context: any PluginHostContext
    ) -> [PluginEditorSelectionAction] {
        let title = selection.isCollapsed ? "Comment Here" : "Comment on Selection"
        let comment = PluginEditorSelectionAction(
            id: "pad.comment-selection",
            title: title,
            systemImage: "text.bubble"
        ) { [weak self, weak context] in
            guard let self, let context else { return }
            if !self.presentComment(from: selection, context: context) {
                self.promptToSelectPassage(context: context)
            }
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
            _ = projection(for: logicalPath, context: context)
            context.editor.setEditorToolbarMode(annotateToolbarScopedID, logicalPath: logicalPath)
        }
    }

    public func editorToolbar(
        for modeID: String,
        logicalPath: String,
        hasSelection: Bool,
        origin: PluginEditorOrigin,
        context: any PluginHostContext
    ) -> PluginEditorToolbarDescriptor? {
        guard modeID == Self.annotateToolbarModeID else { return nil }
        let key = CacheKey(contextID: ObjectIdentifier(context), logicalPath: logicalPath)
        let threads = projection(for: logicalPath, context: context).threads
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
                } else if let selection = context.editor.selection(in: origin, logicalPath: logicalPath),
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
                guard let selection = context.editor.selection(in: origin, logicalPath: logicalPath),
                      selection.logicalPath == logicalPath,
                      self.presentComment(from: selection, context: context) else {
                    self.promptToSelectPassage(context: context)
                    return
                }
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
                        origin: origin,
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
        let existingThreads = projections[key]?.threads ?? []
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
        let threads = projection(for: logicalPath, context: context).threads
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

    func presentComment(
        from selection: PluginEditorSelection,
        context: any PluginHostContext,
        waiter: SingleShotAction<PadCommentOutcome>? = nil
    ) -> Bool {
        let path = selection.logicalPath
        let overlay = PluginEditorOverlay(
            id: "pad.new", pluginID: pluginID, logicalPath: path,
            anchorRange: selection.utf16SourceRange, passagePreview: selection.selectedText
        )
        let review = review(for: path, context: context)
        let draft = PadReview.Draft(id: overlay.invocationID, passage: selection.selectedText, waiter: waiter)
        guard review.beginComment(draft) else { return false }
        guard context.editor.presentEditorOverlay(overlay, from: selection) else {
            review.discard(draft.id)
            return false
        }
        guard let displayedBody = selection.displayedBody else {
            draft.captureFailed = true
            return true
        }
        let request = PadCommentSelection(
            utf16Start: selection.utf16SourceRange.lowerBound,
            utf16End: selection.utf16SourceRange.upperBound,
            bodyOffset: selection.bodyOffsetUTF16,
            displayedBody: displayedBody
        )
        Task { @MainActor [weak context, weak draft] in
            guard let context else { return }
            let capture = try? await context.noteData.invokeNoteAction(
                for: path, pluginID: Self.id, actionID: "capture-comment", payload: request,
                author: context.editor.currentUserName, role: "human", returning: PadCapturedComment.self
            )
            draft?.capture = capture
            draft?.captureFailed = capture == nil
        }
        return true
    }

    private func promptToSelectPassage(context: any PluginHostContext) {
        context.presentSheet(AnyView(
            ContentUnavailableView {
                Label("Select a Passage", systemImage: "text.bubble")
            } description: {
                Text("Select text or place the caret in this note, then choose Comment Here again.")
            } actions: {
                Button("Done") { context.dismissSheet() }
            }
        ))
    }

    public func editorOverlayView(
        for overlay: PluginEditorOverlay,
        context: any PluginHostContext,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView? {
        guard overlay.id == "pad.new" else { return nil }
        let review = review(for: overlay.logicalPath, context: context)
        guard let draft = review.drafts[overlay.invocationID.uuidString] else { return nil }
        return AnyView(
            PadNewCommentCardView(
                review: review, draft: draft, logicalPath: overlay.logicalPath,
                context: context, onDismiss: onDismiss
            )
        )
    }

    private func projection(for logicalPath: String, context: any PluginHostContext) -> Projection {
        let key = CacheKey(contextID: ObjectIdentifier(context), logicalPath: logicalPath)
        let projection = projections[key] ?? Projection()
        projections[key] = projection
        let wanted = context.noteData.documentRevision(for: logicalPath)
        guard projection.revision != wanted, projection.load == nil else { return projection }

        let blocksHost = anchoredHosts[ObjectIdentifier(context)]
        projection.load = Task { @MainActor [weak context, weak projection] in
            guard let projection else { return [] }
            defer { projection.load = nil }
            while let context {
                let attachment = projection.attachment
                let revision = context.noteData.documentRevision(for: logicalPath)
                let threads = await Self.fetchThreads(logicalPath: logicalPath, context: context)
                guard attachment == projection.attachment,
                      revision == context.noteData.documentRevision(for: logicalPath) else { continue }
                let changed = projection.threads != threads
                projection.threads = threads
                projection.revision = revision
                if changed {
                    context.editor.invalidateDecorations(for: logicalPath)
                    blocksHost?.invalidate(logicalPath: logicalPath)
                }
                return threads
            }
            return []
        }
        return projection
    }

    func reviewThreads(for logicalPath: String, context: any PluginHostContext) async -> [PadThreadDTO] {
        let projection = projection(for: logicalPath, context: context)
        if let load = projection.load {
            return await load.value
        }
        return projection.threads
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
        _ = projection(for: logicalPath, context: context)
        return response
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
        _ = projection(for: logicalPath, context: context)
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

struct PadDeleteRequest: Encodable, Sendable {
    let threadID: String

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
    }
}

struct PadListResponseDTO: Decodable, Sendable {
    let threads: [PadThreadDTO]
}

struct PadMessageDTO: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let role: String
    let author: String
    let body: String
    let atMs: Int64
    let answer: PadAnswerDTO?

    enum CodingKeys: String, CodingKey {
        case id, role, author, body, answer
        case atMs = "at_ms"
    }
}

struct PadResolvedAnchorDTO: Codable, Hashable, Sendable {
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

struct PadQuestionDTO: Decodable, Hashable, Sendable {
    struct Option: Identifiable, Decodable, Hashable, Sendable {
        let id: String
        let wording: String
    }

    let options: [Option]
}

struct PadThreadDTO: Identifiable, Decodable, Hashable, Sendable {
    let id: String
    let createdAtMs: Int64
    let resolvedAnchor: PadResolvedAnchorDTO
    let messages: [PadMessageDTO]

    let question: PadQuestionDTO?

    var savedAnswer: PadMessageDTO? { messages.first { $0.answer != nil } }
    var placement: Range<Int>? {
        guard resolvedAnchor.status != "orphaned",
              let start = resolvedAnchor.utf16Start,
              let end = resolvedAnchor.utf16End else { return nil }
        return Int(start)..<Int(max(start, end))
    }
    var isHighlight: Bool { messages.isEmpty }
    var commentPrompt: String { isHighlight ? "Comment…" : "Reply…" }

    enum CodingKeys: String, CodingKey {
        case id, messages, question
        case createdAtMs = "created_at_ms"
        case resolvedAnchor = "resolved_anchor"
    }
}
