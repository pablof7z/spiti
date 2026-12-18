import Foundation
import SpitiPluginKit
import SwiftUI

/// Compiled `Pad for Spiti+` UI plugin: anchored margin comment threads on any note.
@MainActor
public final class PadUIPlugin: SpitiUIPlugin {
    public let pluginID: String = "pad"
    public let displayName: String = "Pad"

    public init() {}

    public func appSettingsEntry(context: any PluginHostContext) -> PluginAppSettingsEntry? {
        PluginAppSettingsEntry(
            id: pluginID,
            title: displayName,
            systemImage: "text.bubble.fill",
            badgeTint: .indigo,
            content: AnyView(PadSettingsView(context: context))
        )
    }

    public func inspectorTab(
        for logicalPath: String,
        context: any PluginHostContext
    ) -> PluginInspectorTab? {
        PluginInspectorTab(
            id: "pad",
            title: "Pad",
            systemImage: "text.bubble",
            content: AnyView(
                PadInspectorView(logicalPath: logicalPath, context: context)
            )
        )
    }

    public func editorDecorations(
        for logicalPath: String,
        context: any PluginHostContext
    ) -> [PluginEditorDecoration] {
        let threads = PadStoreClient.loadThreads(logicalPath: logicalPath, context: context)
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
        context.editor.openInspector(tabID: "pad", focusPayload: "thread:\(decorationID)")
    }

    public func editorSelectionActions(
        selection: PluginEditorSelection,
        context: any PluginHostContext
    ) -> [PluginEditorSelectionAction] {
        let title = selection.isCollapsed ? "Comment Here" : "Comment on Selection"
        return [
            PluginEditorSelectionAction(
                id: "pad.comment-selection",
                title: title,
                systemImage: "text.bubble"
            ) { [weak context] in
                guard let context else { return }
                let payload = "new:\(selection.utf16SourceRange.lowerBound):\(selection.utf16SourceRange.upperBound)"
                context.editor.openInspector(tabID: "pad", focusPayload: payload)
            }
        ]
    }

    public func launcherCommands(context: any PluginHostContext) -> [PluginLauncherCommand] {
        guard let activePath = context.selectedLogicalPath else { return [] }
        return [
            PluginLauncherCommand(
                id: "pad.comment",
                title: "Comment Here",
                subtitle: "Start an anchored comment thread on the current note",
                systemImage: "text.bubble",
                perform: { [weak context] _ in
                    guard let context else { return .handled }
                    if let sel = context.editor.currentSelection, sel.logicalPath == activePath {
                        let payload = "new:\(sel.utf16SourceRange.lowerBound):\(sel.utf16SourceRange.upperBound)"
                        context.editor.openInspector(tabID: "pad", focusPayload: payload)
                    } else {
                        context.editor.openInspector(tabID: "pad", focusPayload: "new:0:0")
                    }
                    return .handled
                }
            )
        ]
    }
}

// MARK: - Wire Models (matches plugins/pad/rust JSON)

struct PadMessageDTO: Identifiable, Codable, Equatable {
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

struct PadResolvedAnchorDTO: Codable, Equatable {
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

struct PadThreadDTO: Identifiable, Codable, Equatable {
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

@MainActor
enum PadStoreClient {
    static func loadThreads(logicalPath: String, context: any PluginHostContext) -> [PadThreadDTO] {
        guard let res = try? context.noteData.invokeNoteAction(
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

    @discardableResult
    static func invoke(
        action: String,
        payload: [String: Any],
        logicalPath: String,
        context: any PluginHostContext
    ) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            return false
        }
        let ok = (try? context.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: "pad",
            actionID: action,
            payloadJSON: json,
            author: context.editor.currentUserName,
            role: "human"
        ).ok) ?? false
        if ok {
            context.editor.invalidateDecorations(for: logicalPath)
        }
        return ok
    }
}

// MARK: - Native SwiftUI Pad Inspector

private enum PadFilter: String, CaseIterable, Identifiable {
    case open = "Open"
    case needsReply = "Needs Reply"
    case resolved = "Resolved"
    var id: String { rawValue }
}

private struct PadInspectorView: View {
    let logicalPath: String
    let context: any PluginHostContext

    @State private var filter: PadFilter = .open
    @State private var threads: [PadThreadDTO] = []
    @State private var focusedThreadID: String?
    @State private var pendingAnchorRange: Range<Int>?
    @State private var newCommentText: String = ""
    @State private var replyDraftByThread: [String: String] = [:]

    private var filteredThreads: [PadThreadDTO] {
        switch filter {
        case .open:
            return threads.filter { $0.status == "open" }
        case .needsReply:
            return threads.filter { $0.needsReply }
        case .resolved:
            return threads.filter { $0.status == "resolved" }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Filter", selection: $filter) {
                    ForEach(PadFilter.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Button {
                    context.editor.openNoteHistory(logicalPath: logicalPath)
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                }
                .buttonStyle(.borderless)
                .help("Note History")
                .accessibilityLabel("Note History")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if let anchorRange = pendingAnchorRange {
                newThreadComposer(range: anchorRange)
                Divider()
            }

            if filteredThreads.isEmpty {
                ContentUnavailableView {
                    Label(emptyTitle, systemImage: "text.bubble")
                } description: {
                    Text("Select text or place the cursor and choose Comment to start a thread.")
                } actions: {
                    Button("New Comment") {
                        startNewCommentFromCurrentSelection()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SpitiPluginTheme.primaryActionTint)
                }
            } else {
                ScrollViewReader { proxy in
                    List {
                        ForEach(filteredThreads) { thread in
                            threadRow(thread)
                                .id(thread.id)
                                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                        }
                    }
                    .listStyle(.plain)
                    .onChange(of: focusedThreadID) { _, target in
                        if let target {
                            withAnimation {
                                proxy.scrollTo(target, anchor: .top)
                            }
                        }
                    }
                }
            }

            Divider()
            HStack {
                Button {
                    startNewCommentFromCurrentSelection()
                } label: {
                    Label("New Comment", systemImage: "plus.bubble")
                }
                .buttonStyle(.borderless)
                Spacer()
                Text("\(threads.filter { $0.status == "open" }.count) open")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .onAppear {
            reload()
            consumeFocusPayload()
        }
        .onChange(of: logicalPath) { _, _ in
            pendingAnchorRange = nil
            reload()
            consumeFocusPayload()
        }
        .onChange(of: context.noteData.dataRevision) { _, _ in
            reload()
        }
        .onChange(of: context.editor.inspectorFocusRevision) { _, _ in
            consumeFocusPayload()
        }
    }

    private var emptyTitle: String {
        switch filter {
        case .open: return "No Open Threads"
        case .needsReply: return "All Caught Up"
        case .resolved: return "No Resolved Threads"
        }
    }

    private func newThreadComposer(range: Range<Int>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(
                    range.isEmpty ? "Comment at cursor" : "Comment on selection",
                    systemImage: "text.bubble"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") {
                    pendingAnchorRange = nil
                    newCommentText = ""
                }
                .font(.caption)
                .buttonStyle(.borderless)
            }
            TextField("Write a comment…", text: $newCommentText, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...6)
            HStack {
                Spacer()
                Button("Post") {
                    let trimmed = newCommentText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    if PadStoreClient.invoke(
                        action: "create",
                        payload: [
                            "body": trimmed,
                            "utf16_start": range.lowerBound,
                            "utf16_end": range.upperBound,
                        ],
                        logicalPath: logicalPath,
                        context: context
                    ) {
                        newCommentText = ""
                        pendingAnchorRange = nil
                        filter = .open
                        reload()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(SpitiPluginTheme.primaryActionTint)
                .disabled(newCommentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.06))
    }

    private func threadRow(_ thread: PadThreadDTO) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if !thread.resolvedAnchor.exact.isEmpty {
                    Button {
                        jumpToThread(thread)
                    } label: {
                        Text("“\(thread.resolvedAnchor.exact)”")
                            .font(.caption.italic())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        jumpToThread(thread)
                    } label: {
                        Label("Anchored point", systemImage: "pin")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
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
                .padding(.leading, 4)
            }

            let draftBinding = Binding<String>(
                get: { replyDraftByThread[thread.id] ?? "" },
                set: { replyDraftByThread[thread.id] = $0 }
            )
            HStack(spacing: 6) {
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
                .disabled((replyDraftByThread[thread.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button(thread.status == "open" ? "Resolve" : "Reopen") {
                    let action = thread.status == "open" ? "resolve" : "reopen"
                    if PadStoreClient.invoke(
                        action: action,
                        payload: ["thread_id": thread.id],
                        logicalPath: logicalPath,
                        context: context
                    ) {
                        reload()
                    }
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    private func submitReply(for thread: PadThreadDTO) {
        let text = (replyDraftByThread[thread.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if PadStoreClient.invoke(
            action: "reply",
            payload: ["thread_id": thread.id, "body": text],
            logicalPath: logicalPath,
            context: context
        ) {
            replyDraftByThread[thread.id] = ""
            reload()
        }
    }

    private func jumpToThread(_ thread: PadThreadDTO) {
        guard let start = thread.resolvedAnchor.utf16Start,
              let end = thread.resolvedAnchor.utf16End else { return }
        context.editor.scrollToSourceRange(
            logicalPath: logicalPath,
            range: Int(start)..<Int(max(start, end)),
            pulseHighlight: true
        )
    }

    private func startNewCommentFromCurrentSelection() {
        if let sel = context.editor.currentSelection, sel.logicalPath == logicalPath {
            pendingAnchorRange = sel.utf16SourceRange
        } else {
            pendingAnchorRange = 0..<0
        }
    }

    private func reload() {
        threads = PadStoreClient.loadThreads(logicalPath: logicalPath, context: context)
    }

    private func consumeFocusPayload() {
        guard let payload = context.editor.inspectorFocusPayload(for: "pad") else { return }
        context.editor.clearInspectorFocusPayload(for: "pad")
        if payload.hasPrefix("thread:") {
            let id = String(payload.dropFirst("thread:".count))
            focusedThreadID = id
            if let match = threads.first(where: { $0.id == id }), match.status == "resolved" {
                filter = .resolved
            } else {
                filter = .open
            }
        } else if payload.hasPrefix("new:") {
            let parts = payload.dropFirst("new:".count).split(separator: ":")
            if parts.count == 2, let s = Int(parts[0]), let e = Int(parts[1]) {
                pendingAnchorRange = min(s, e)..<max(s, e)
            } else {
                pendingAnchorRange = 0..<0
            }
        }
    }
}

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
                    Text("Tap a highlight or open Inspector → Pad")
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
