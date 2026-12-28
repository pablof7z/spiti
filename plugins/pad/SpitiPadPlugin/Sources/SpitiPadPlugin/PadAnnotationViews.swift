import Foundation
import SpitiPluginKit
import SwiftUI

struct PadProperties: View {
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

// MARK: - Anchored Floating Annotation Card

struct PadAnnotationCardView: View {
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
            if await plugin.deleteThread(threadID: thread.id, logicalPath: logicalPath, context: context) {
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
            let ok = await plugin.replyToThread(
                threadID: thread.id,
                body: trimmed,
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

struct PadNewCommentCardView: View {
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
            if let created = await plugin.createThread(
                body: trimmed,
                range: overlay.anchorRange,
                logicalPath: overlay.logicalPath,
                context: context
            ) {
                plugin.finishCommentInvocation(overlay.invocationID, threadID: created.threadID)
                commentText = ""
                onDismiss()
            } else {
                postFailed = true
            }
        }
    }
}

// MARK: - Annotations Index Popover

struct PadAnnotationsPopoverView: View {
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
            .onReceive(context.noteData.documentChanges(for: logicalPath)) { _ in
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
            let ok = await plugin.replyToThread(
                threadID: thread.id,
                body: trimmed,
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
