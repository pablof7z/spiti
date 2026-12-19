import Foundation
import SpitiPluginKit
import SwiftUI

/// Compiled `Pad for Spiti+` UI plugin: document-anchored margin comment cards,
/// compact anchored popovers, and a full Comments sheet on any note.
@MainActor
public final class PadUIPlugin: SpitiUIPlugin {
    public let pluginID: String = "pad"
    public let displayName: String = "Pad"

    private struct CacheKey: Hashable {
        let contextID: ObjectIdentifier
        let logicalPath: String
    }

    private struct CacheEntry {
        var threads: [PadThreadDTO]
        var loadedDocumentRevision: Int
    }

    private var threadCache: [CacheKey: CacheEntry] = [:]
    private var inFlightLoads: [CacheKey: Task<Void, Never>] = [:]

    public init() {}

    public func onHostAttached(context: any PluginHostContext) {
        let contextID = ObjectIdentifier(context)
        for (key, task) in inFlightLoads where key.contextID == contextID {
            task.cancel()
        }
        inFlightLoads = inFlightLoads.filter { $0.key.contextID != contextID }
        threadCache = threadCache.filter { $0.key.contextID != contextID }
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
        for thread in threads where thread.status == "open" {
            guard thread.resolvedAnchor.status != "orphaned",
                  let start = thread.resolvedAnchor.utf16Start,
                  let end = thread.resolvedAnchor.utf16End else {
                continue
            }
            let s = Int(start)
            let e = Int(max(start, end))
            let style: PluginEditorDecorationStyle = (s == e)
                ? .caretMarker(.orange)
                : .highlight(.orange)
            let preview = thread.messages.first?.body ?? "Comment thread"
            decorations.append(
                PluginEditorDecoration(
                    id: thread.id,
                    pluginID: pluginID,
                    utf16SourceRange: s..<e,
                    style: style,
                    accessibilityLabel: "Pad comment: \(preview)"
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
        return [
            PluginEditorSelectionAction(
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
        ]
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
                title: "Comments…",
                systemImage: "text.bubble"
            ) { [weak self, weak context] in
                guard let self, let context else { return }
                self.presentThreadsSheet(for: logicalPath, context: context)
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
                perform: { [weak context] _ in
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
                id: "pad.all-comments",
                title: "All Comments",
                subtitle: "Browse open, resolved, and orphaned comments on this note",
                systemImage: "text.bubble.fill",
                perform: { [weak self, weak context] _ in
                    guard let self, let context else { return .handled }
                    self.presentThreadsSheet(for: activePath, context: context)
                    return .handled
                }
            ),
        ]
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
                let previous = self.threadCache[key]?.threads
                let changed = (previous != fetched)
                self.threadCache[key] = CacheEntry(
                    threads: fetched,
                    loadedDocumentRevision: startRevision
                )
                if changed {
                    context.editor.invalidateDecorations(for: logicalPath)
                }
                if context.noteData.documentRevision == startRevision {
                    break
                }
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

    private func presentThreadsSheet(for logicalPath: String, context: any PluginHostContext) {
        let sheet = PadThreadsSheetView(
            plugin: self,
            logicalPath: logicalPath,
            context: context
        )
        context.presentSheet(AnyView(sheet))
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
        ),
        let data = res.payloadJSON.data(using: .utf8),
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

struct PadThreadDTO: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let status: String
    let needsReply: Bool
    let createdAtMs: Int64
    let resolvedAnchor: PadResolvedAnchorDTO
    let messages: [PadMessageDTO]

    enum CodingKeys: String, CodingKey {
        case id, status, messages
        case needsReply = "needs_reply"
        case createdAtMs = "created_at_ms"
        case resolvedAnchor = "resolved_anchor"
    }
}

private struct PadListResponseDTO: Codable {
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
    @State private var isSubmitting: Bool = false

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
                    if thread.needsReply {
                        Text("Needs reply")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                    if isFocused {
                        Button {
                            onDismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Dismiss comment")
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
                    Divider()
                    TextField("Reply…", text: $replyText, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)
                        .lineLimit(1...4)
                        .onSubmit {
                            submitReply(for: thread)
                        }

                    HStack(spacing: 8) {
                        Button(thread.status == "open" ? "Resolve" : "Reopen") {
                            toggleResolve(for: thread)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isSubmitting)

                        Spacer()

                        Button("Reply") {
                            submitReply(for: thread)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(SpitiPluginTheme.primaryActionTint)
                        .controlSize(.small)
                        .disabled(
                            isSubmitting
                                || replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading comment…")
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
            }
        }
    }

    private func toggleResolve(for thread: PadThreadDTO) {
        guard !isSubmitting else { return }
        isSubmitting = true
        let action = thread.status == "open" ? "resolve" : "reopen"
        Task { @MainActor in
            defer { isSubmitting = false }
            let ok = await plugin.invokeAction(
                action: action,
                payload: ["thread_id": thread.id],
                logicalPath: logicalPath,
                context: context
            )
            if ok && action == "resolve" {
                onDismiss()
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
            }
        }
    }
}

// MARK: - Full Comments Sheet (Open / Needs Reply / Resolved / Orphaned)

private enum PadThreadSheetFilter: String, CaseIterable, Identifiable {
    case open = "Open"
    case needsReply = "Needs Reply"
    case resolved = "Resolved"
    case orphaned = "Orphaned"

    var id: String { rawValue }
}

private struct PadThreadsSheetView: View {
    let plugin: PadUIPlugin
    let logicalPath: String
    let context: any PluginHostContext

    @State private var filter: PadThreadSheetFilter = .open
    @State private var threads: [PadThreadDTO] = []
    @State private var isLoading: Bool = true
    @State private var replyDraftByThread: [String: String] = [:]
    @State private var busyThreadIDs: Set<String> = []

    private var filteredThreads: [PadThreadDTO] {
        switch filter {
        case .open:
            return threads.filter { $0.status == "open" && $0.resolvedAnchor.status != "orphaned" }
        case .needsReply:
            return threads.filter { $0.needsReply }
        case .resolved:
            return threads.filter { $0.status == "resolved" }
        case .orphaned:
            return threads.filter { $0.resolvedAnchor.status == "orphaned" }
        }
    }

    private var emptyTitle: String {
        switch filter {
        case .open: return "No Open Comments"
        case .needsReply: return "All Caught Up"
        case .resolved: return "No Resolved Comments"
        case .orphaned: return "No Orphaned Comments"
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Filter", selection: $filter) {
                    ForEach(PadThreadSheetFilter.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                Divider()

                if isLoading && threads.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if filteredThreads.isEmpty {
                    ContentUnavailableView {
                        Label(emptyTitle, systemImage: "text.bubble")
                    } description: {
                        Text("Select text or choose Comment Here to start an anchored comment thread.")
                    } actions: {
                        Button("New Comment") {
                            startNewCommentFromCurrentSelection()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(SpitiPluginTheme.primaryActionTint)
                    }
                } else {
                    List {
                        ForEach(filteredThreads) { thread in
                            sheetThreadRow(thread)
                                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Comments")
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
                        context.dismissSheet()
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
        .accessibilityIdentifier("pad-threads-sheet")
    }

    private func isJumpableOpenThread(_ thread: PadThreadDTO) -> Bool {
        thread.status == "open"
            && thread.resolvedAnchor.status != "orphaned"
            && thread.resolvedAnchor.utf16Start != nil
            && thread.resolvedAnchor.utf16End != nil
    }

    @ViewBuilder
    private func sheetThreadRow(_ thread: PadThreadDTO) -> some View {
        if isJumpableOpenThread(thread) {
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
                    if thread.status == "open" {
                        TextField("Reply…", text: draftBinding)
                            .textFieldStyle(.roundedBorder)
                            .font(.callout)
                            .onSubmit {
                                submitReply(for: thread)
                            }
                        Button("Reply") {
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
                    } else {
                        Spacer()
                    }

                    Button(thread.status == "open" ? "Resolve" : "Reopen") {
                        toggleStatus(for: thread)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(busyThreadIDs.contains(thread.id))
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func threadHeader(_ thread: PadThreadDTO) -> some View {
        HStack(spacing: 6) {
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
            if thread.needsReply {
                Text("Needs reply")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.18), in: Capsule())
                    .foregroundStyle(.orange)
            }
            if thread.resolvedAnchor.status == "orphaned" {
                Text("Orphaned")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func jumpAndFocus(_ thread: PadThreadDTO) {
        guard let start = thread.resolvedAnchor.utf16Start,
              let end = thread.resolvedAnchor.utf16End else { return }
        let range = Int(start)..<Int(max(start, end))
        context.dismissSheet()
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
        context.dismissSheet()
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

    private func toggleStatus(for thread: PadThreadDTO) {
        guard !busyThreadIDs.contains(thread.id) else { return }
        busyThreadIDs.insert(thread.id)
        let action = thread.status == "open" ? "resolve" : "reopen"
        Task { @MainActor in
            defer { busyThreadIDs.remove(thread.id) }
            let ok = await plugin.invokeAction(
                action: action,
                payload: ["thread_id": thread.id],
                logicalPath: logicalPath,
                context: context
            )
            if ok {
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
                Text("Adds anchored comment threads to any note in this group. Threads sync via a dedicated sidecar room without altering your note’s Markdown.")
            }

            Section("How to Use") {
                LabeledContent("Comment on text") {
                    Text("Select text → Comment on Selection")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Comment at cursor") {
                    Text("⌘P → Pad: Comment Here")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Review threads") {
                    Text("Tap a highlight or choose … → Comments")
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
