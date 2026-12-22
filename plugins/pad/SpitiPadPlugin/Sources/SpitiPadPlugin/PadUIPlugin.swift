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

    public func appSettingsEntry(context: any PluginHostContext) -> PluginAppSettingsEntry? {
        PluginAppSettingsEntry(
            id: pluginID,
            title: displayName,
            systemImage: "text.bubble.fill",
            badgeTint: .indigo,
            content: AnyView(PadSettingsView(context: context))
        )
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
                let saved = await self.invokeAction(
                    action: "create",
                    payload: [
                        "utf16_start": selection.utf16SourceRange.lowerBound,
                        "utf16_end": selection.utf16SourceRange.upperBound,
                    ],
                    logicalPath: selection.logicalPath,
                    context: context
                )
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

    public func launcherCommands(context: any PluginHostContext) -> [PluginLauncherCommand] {
        guard let activePath = context.selectedLogicalPath else { return [] }
        let pid = pluginID
        return [
            PluginLauncherCommand(
                id: "comment",
                title: "Comment Here",
                subtitle: "Start an anchored comment thread on the current note",
                systemImage: "text.bubble",
                perform: { [weak context] _, _ in
                    guard let context else { return .handled }
                    let range: Range<Int>
                    if let sel = context.editor.currentSelection, sel.logicalPath == activePath {
                        range = sel.utf16SourceRange
                    } else {
                        range = 0..<0
                    }
                    context.editor.presentEditorOverlay(
                        PluginEditorOverlay(
                            id: "pad.new",
                            pluginID: pid,
                            logicalPath: activePath,
                            anchorRange: range
                        )
                    )
                    return .handled
                }
            ),
            PluginLauncherCommand(
                id: "annotations",
                title: "Annotations",
                subtitle: "Show or hide the annotation toolbar for this note",
                systemImage: "highlighter",
                perform: { [weak self, weak context] _, _ in
                    guard let self, let context else { return .handled }
                    self.toggleAnnotationToolbar(for: activePath, context: context)
                    return .handled
                }
            ),
        ]
    }

    // MARK: - Modeless Annotation Toolbar

    private var annotateToolbarScopedID: PluginScopedID {
        PluginScopedID(pluginID: pluginID, id: Self.annotateToolbarModeID)
    }

    private func toggleAnnotationToolbar(for logicalPath: String, context: any PluginHostContext) {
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

        let docRevision = context.noteData.documentRevision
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
            _ = await self.invokeAction(
                action: "create",
                payload: [
                    "utf16_start": selection.utf16SourceRange.lowerBound,
                    "utf16_end": selection.utf16SourceRange.upperBound,
                ],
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
        let currentRevision = context.noteData.documentRevision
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
                let startRevision = context.noteData.documentRevision
                let fetched = await Self.fetchThreads(logicalPath: logicalPath, context: context)
                guard !Task.isCancelled else { return }
                if context.noteData.documentRevision != startRevision {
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
        let startRevision = context.noteData.documentRevision
        let fetched = await Self.fetchThreads(logicalPath: logicalPath, context: context)
        let previous = threadCache[key]?.threads
        threadCache[key] = CacheEntry(
            threads: fetched,
            loadedDocumentRevision: startRevision
        )
        if previous != fetched {
            context.editor.invalidateDecorations(for: logicalPath)
        }
        if context.noteData.documentRevision != startRevision {
            scheduleRefresh(for: logicalPath, context: context)
        }
        return fetched
    }

    @discardableResult
    func invokeAction(
        action: String,
        payload: [String: Any],
        logicalPath: String,
        context: any PluginHostContext
    ) async -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            return false
        }
        let ok = (try? await context.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: pluginID,
            actionID: action,
            payloadJSON: json,
            author: context.editor.currentUserName,
            role: "human"
        ).ok) ?? false
        if ok {
            _ = await refreshThreads(for: logicalPath, context: context)
            context.editor.invalidateDecorations(for: logicalPath)
        }
        return ok
    }

    private static func fetchThreads(
        logicalPath: String,
        context: any PluginHostContext
    ) async -> [PadThreadDTO] {
        guard let res = try? await context.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: "pad",
            actionID: "list",
            payloadJSON: "{}",
            author: context.editor.currentUserName,
            role: "human"
        ) else {
            return []
        }
        let payloadJSON = res.payloadJSON
        return await Task.detached(priority: .userInitiated) {
            Self.decodeThreads(from: payloadJSON)
        }.value
    }

    private nonisolated static func decodeThreads(from payloadJSON: String) -> [PadThreadDTO] {
        guard let data = payloadJSON.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(PadListResponseDTO.self, from: data) else {
            return []
        }
        return decoded.threads
    }
}

// MARK: - Wire Models (matches plugins/pad/rust JSON)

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

private struct PadProperties: View {
    let properties: [String: PadPropertyValue]

    var body: some View {
        let keys = properties.keys.sorted()
        if !keys.isEmpty {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 2) {
                ForEach(keys, id: \.self) { key in
                    GridRow {
                        Text(key).foregroundStyle(.secondary)
                        Text(properties[key]?.label ?? "")
                    }
                }
            }
            .font(.caption)
        }
    }
}

private struct PadListResponseDTO: Decodable {
    let threads: [PadThreadDTO]
}

// MARK: - Anchored Floating Annotation Card

private struct PadAnnotationCardView: View {
    let plugin: PadUIPlugin
    let threadID: String
    let thread: PadThreadDTO?
    let logicalPath: String
    let isFocused: Bool
    let context: any PluginHostContext
    let onDismiss: @MainActor () -> Void

    @State private var replyText: String = ""
    @State private var isSubmitting = false
    @State private var error: String?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let thread {
                HStack(alignment: .top, spacing: 6) {
                    if !thread.resolvedAnchor.exact.isEmpty {
                        Text("“\(thread.resolvedAnchor.exact)”")
                            .font(.caption.italic())
                            .foregroundStyle(.secondary)
                            .lineLimit(isFocused ? 3 : 1)
                            .multilineTextAlignment(.leading)
                    } else {
                        Label("Anchored point", systemImage: "pin")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if isFocused {
                        Button {
                            onDismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Dismiss annotation")
                    }
                }

                let visibleMessages = isFocused ? thread.messages : Array(thread.messages.prefix(1))
                ForEach(visibleMessages) { msg in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(msg.author)
                                .font(.caption.weight(.semibold))
                            if msg.role == "agent" {
                                Text("Agent")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if isFocused {
                            Text(msg.body)
                                .font(.callout)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(msg.body)
                                .font(.callout)
                                .lineLimit(3)
                        }
                    }
                }

                if !isFocused && thread.messages.count > 1 {
                    let extraCount = thread.messages.count - 1
                    Text(extraCount == 1 ? "+1 reply" : "+\(extraCount) replies")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if isFocused {
                    PadProperties(properties: thread.metadata)
                    Divider()
                    TextField(thread.commentPrompt, text: $replyText, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)
                        .lineLimit(1...4)
                        .onSubmit {
                            submitReply(for: thread)
                        }

                    if let error {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                    let actions = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 8))
                        : AnyLayout(HStackLayout(spacing: 8))
                    actions {
                        if thread.isHighlight {
                            Button(role: .destructive) {
                                removeHighlight(thread)
                            } label: {
                                Text("Remove Highlight")
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                            .disabled(isSubmitting)
                        }

                        Button {
                            submitReply(for: thread)
                        } label: {
                            Text(thread.commentAction)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(SpitiPluginTheme.primaryActionTint)
                        .controlSize(.small)
                        .disabled(
                            isSubmitting
                                || replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading annotation…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
        .padding(12)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    isFocused ? Color.orange.opacity(0.65) : Color(uiColor: .separator).opacity(0.55),
                    lineWidth: isFocused ? 1.5 : 0.75
                )
        }
        .shadow(color: .black.opacity(isFocused ? 0.1 : 0.04), radius: isFocused ? 8 : 3, y: isFocused ? 3 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pad-annotation-card-\(threadID)")
        .task(id: thread == nil ? threadID : "") {
            if thread == nil {
                _ = await plugin.refreshThreads(for: logicalPath, context: context)
            }
        }
    }

    private func removeHighlight(_ thread: PadThreadDTO) {
        isSubmitting = true
        Task { @MainActor in
            defer { isSubmitting = false }
            if await plugin.invokeAction(
                action: "delete",
                payload: ["thread_id": thread.id],
                logicalPath: logicalPath,
                context: context
            ) {
                onDismiss()
            } else {
                error = "Couldn’t remove the highlight. Try again."
            }
        }
    }

    private func submitReply(for thread: PadThreadDTO) {
        let trimmed = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSubmitting else { return }
        isSubmitting = true
        Task { @MainActor in
            defer { isSubmitting = false }
            let ok = await plugin.invokeAction(
                action: "reply",
                payload: ["thread_id": thread.id, "body": trimmed],
                logicalPath: logicalPath,
                context: context
            )
            if ok {
                replyText = ""
                error = nil
            } else {
                error = "Couldn’t save the comment. Try again."
            }
        }
    }
}

// MARK: - Anchored Floating New-Comment Composer

private struct PadNewCommentCardView: View {
    let plugin: PadUIPlugin
    let overlay: PluginEditorOverlay
    let context: any PluginHostContext
    let onDismiss: @MainActor () -> Void

    @State private var commentText: String = ""
    @State private var isSubmitting: Bool = false
    @State private var postFailed = false
    @FocusState private var isInputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    overlay.anchorRange.isEmpty ? "Comment at cursor" : "Comment on selection",
                    systemImage: "text.bubble"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") {
                    onDismiss()
                }
                .font(.caption)
                .buttonStyle(.borderless)
                .disabled(isSubmitting)
            }

            TextField("Write a comment…", text: $commentText, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .font(.callout)
                .lineLimit(2...6)
                .focused($isInputFocused)
                .accessibilityIdentifier("pad-new-comment-field")
            if postFailed {
                Text("Couldn’t save the comment. Try again.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Post") {
                    submitNewComment()
                }
                .buttonStyle(.borderedProminent)
                .tint(SpitiPluginTheme.primaryActionTint)
                .controlSize(.small)
                .disabled(
                    isSubmitting
                        || commentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
                .accessibilityIdentifier("pad-new-comment-post")
            }
        }
        .padding(12)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.orange.opacity(0.65), lineWidth: 1.5)
        }
        .shadow(color: .black.opacity(0.1), radius: 8, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pad-new-comment-card")
        .onAppear {
            DispatchQueue.main.async {
                isInputFocused = true
            }
        }
    }

    private func submitNewComment() {
        let trimmed = commentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSubmitting else { return }
        isSubmitting = true
        Task { @MainActor in
            defer { isSubmitting = false }
            let ok = await plugin.invokeAction(
                action: "create",
                payload: [
                    "body": trimmed,
                    "utf16_start": overlay.anchorRange.lowerBound,
                    "utf16_end": overlay.anchorRange.upperBound,
                ],
                logicalPath: overlay.logicalPath,
                context: context
            )
            if ok {
                commentText = ""
                onDismiss()
            } else {
                postFailed = true
            }
        }
    }
}

// MARK: - Annotations Index Popover

private struct PadAnnotationsPopoverView: View {
    let plugin: PadUIPlugin
    let logicalPath: String
    let context: any PluginHostContext

    @Environment(\.dismiss) private var dismiss
    @State private var threads: [PadThreadDTO] = []
    @State private var isLoading: Bool = true
    @State private var replyDraftByThread: [String: String] = [:]
    @State private var busyThreadIDs: Set<String> = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isLoading && threads.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if threads.isEmpty {
                    ContentUnavailableView {
                        Label("No Annotations", systemImage: "highlighter")
                    } description: {
                        Text("Select text and use the annotation toolbar to highlight or comment.")
                    } actions: {
                        Button("New Comment") {
                            startNewCommentFromCurrentSelection()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(SpitiPluginTheme.primaryActionTint)
                    }
                } else {
                    List {
                        ForEach(threads) { thread in
                            sheetThreadRow(thread)
                                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Annotations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        startNewCommentFromCurrentSelection()
                    } label: {
                        Label("New Comment", systemImage: "plus.bubble")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .task(id: logicalPath) {
                await reload()
            }
            .onChange(of: context.noteData.documentRevision) { _, _ in
                Task { @MainActor in
                    await reload()
                }
            }
        }
        .frame(minWidth: 300, idealWidth: 340, minHeight: 260, idealHeight: 380)
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("pad-annotations-popover")
    }

    private func isJumpable(_ thread: PadThreadDTO) -> Bool {
        thread.resolvedAnchor.status != "orphaned"
            && thread.resolvedAnchor.utf16Start != nil
            && thread.resolvedAnchor.utf16End != nil
    }

    @ViewBuilder
    private func sheetThreadRow(_ thread: PadThreadDTO) -> some View {
        if isJumpable(thread) {
            Button {
                jumpAndFocus(thread)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    threadHeader(thread)
                    if let first = thread.messages.first {
                        HStack(spacing: 4) {
                            Text(first.author)
                                .font(.caption.weight(.semibold))
                            if first.role == "agent" {
                                Text("Agent")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(first.body)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .lineLimit(3)
                    }
                    if thread.messages.count > 1 {
                        let extra = thread.messages.count - 1
                        Text(extra == 1 ? "+1 reply" : "+\(extra) replies")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                threadHeader(thread)
                PadProperties(properties: thread.metadata)

                ForEach(thread.messages) { msg in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(msg.author)
                                .font(.caption.weight(.semibold))
                            if msg.role == "agent" {
                                Text("Agent")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(msg.body)
                            .font(.callout)
                            .textSelection(.enabled)
                    }
                }

                let draftBinding = Binding<String>(
                    get: { replyDraftByThread[thread.id] ?? "" },
                    set: { replyDraftByThread[thread.id] = $0 }
                )
                HStack(spacing: 8) {
                    TextField(thread.commentPrompt, text: draftBinding)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)
                        .onSubmit {
                            submitReply(for: thread)
                        }
                    Button(thread.commentAction) {
                        submitReply(for: thread)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(
                        busyThreadIDs.contains(thread.id)
                            || (replyDraftByThread[thread.id] ?? "")
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                                .isEmpty
                    )
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func threadHeader(_ thread: PadThreadDTO) -> some View {
        HStack(spacing: 6) {
            if thread.isHighlight {
                Image(systemName: "highlighter")
                    .accessibilityLabel("Highlight")
            }
            if !thread.resolvedAnchor.exact.isEmpty {
                Text("“\(thread.resolvedAnchor.exact)”")
                    .font(.caption.italic())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            } else {
                Label("Anchored point", systemImage: "pin")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if thread.resolvedAnchor.status == "orphaned" {
                Text("Text unavailable")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func jumpAndFocus(_ thread: PadThreadDTO) {
        guard let start = thread.resolvedAnchor.utf16Start,
              let end = thread.resolvedAnchor.utf16End else { return }
        let range = Int(start)..<Int(max(start, end))
        dismiss()
        context.editor.scrollToSourceRange(
            logicalPath: logicalPath,
            range: range,
            pulseHighlight: true
        )
        context.editor.focusEditorDecoration(
            PluginScopedID(pluginID: plugin.pluginID, id: thread.id),
            logicalPath: logicalPath
        )
    }

    private func startNewCommentFromCurrentSelection() {
        let range: Range<Int>
        if let sel = context.editor.currentSelection, sel.logicalPath == logicalPath {
            range = sel.utf16SourceRange
        } else {
            range = 0..<0
        }
        dismiss()
        context.editor.presentEditorOverlay(
            PluginEditorOverlay(
                id: "pad.new",
                pluginID: plugin.pluginID,
                logicalPath: logicalPath,
                anchorRange: range
            )
        )
    }

    private func submitReply(for thread: PadThreadDTO) {
        let trimmed = (replyDraftByThread[thread.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !busyThreadIDs.contains(thread.id) else { return }
        busyThreadIDs.insert(thread.id)
        Task { @MainActor in
            defer { busyThreadIDs.remove(thread.id) }
            let ok = await plugin.invokeAction(
                action: "reply",
                payload: ["thread_id": thread.id, "body": trimmed],
                logicalPath: logicalPath,
                context: context
            )
            if ok {
                replyDraftByThread[thread.id] = ""
                await reload()
            }
        }
    }

    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        threads = await plugin.refreshThreads(for: logicalPath, context: context)
    }
}

// MARK: - Settings

private struct PadSettingsView: View {
    let context: any PluginHostContext
    @State private var enabledInGroup: Bool
    @State private var errorMessage: String?

    @MainActor
    init(context: any PluginHostContext) {
        self.context = context
        self._enabledInGroup = State(initialValue: context.isPluginEnabled("pad"))
    }

    var body: some View {
        Form {
            Section {
                Toggle("Enable Pad in this Group", isOn: $enabledInGroup)
                    .accessibilityIdentifier("pad-settings-enable-toggle")
                    .onChange(of: enabledInGroup) { _, next in
                        do {
                            try context.setPluginEnabled("pad", enabled: next)
                            errorMessage = nil
                        } catch {
                            errorMessage = error.localizedDescription
                            enabledInGroup = context.isPluginEnabled("pad")
                        }
                    }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            } footer: {
                Text("Highlights and comments sync with the note without changing its text.")
            }

            Section("How to Use") {
                LabeledContent("Highlight text") {
                    Text("Select text → Highlight")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Comment on text") {
                    Text("Select text → Comment on Selection")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Comment at cursor") {
                    Text("⌘P → Pad: Comment Here")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Annotation toolbar") {
                    Text("⌘P → Pad: Annotations or … → Annotations")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Pad")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            enabledInGroup = context.isPluginEnabled("pad")
        }
    }
}
