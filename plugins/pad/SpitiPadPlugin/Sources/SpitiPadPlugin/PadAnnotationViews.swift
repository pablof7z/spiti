import Foundation
import SpitiPluginKit
import SwiftUI

// MARK: - Anchored Floating Annotation Card

struct PadAnnotationCardView: View {
    let plugin: PadUIPlugin
    let threadID: String
    let state: PadUIPlugin.Route
    let logicalPath: String
    let isFocused: Bool
    let context: any PluginHostContext
    let onDismiss: @MainActor () -> Void

    @State private var isRemoving = false
    @State private var removalFailed = false
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let compact = width == .compact
        VStack(alignment: .leading, spacing: 8) {
            if let thread = state.threads.first(where: { $0.id == threadID }) {
                if isFocused {
                    HStack {
                        if compact {
                            Text(thread.isHighlight ? "Highlight" : "Discussion").font(.headline)
                        }
                        Spacer()
                        Button(action: onDismiss) {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Dismiss annotation")
                    }
                    if compact, !thread.resolvedAnchor.exact.isEmpty {
                        Text(thread.resolvedAnchor.exact)
                            .font(.caption).foregroundStyle(.primary)
                            .lineLimit(2)
                    }
                    ForEach(thread.messages) { message in
                        PadMessageBody(text: message.body).font(.callout)
                    }
                    Divider()
                    PadReplyComposer(
                        review: state.review,
                        thread: thread, logicalPath: logicalPath, context: context
                    )
                    if thread.isHighlight {
                        Button("Remove Highlight", role: .destructive) {
                            removeHighlight(thread)
                        }
                        .buttonStyle(.borderless)
                        .disabled(isRemoving)
                    }
                    if removalFailed {
                        Text("Couldn’t remove the highlight. Try again.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if let message = thread.messages.first {
                    Text(message.body).font(.callout).lineLimit(3)
                    if thread.messages.count > 1 {
                        Text("\(thread.messages.count - 1) replies")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Loading annotation")
            }
        }
        .padding(12)
        .background {
            if !compact {
                let shape = RoundedRectangle(cornerRadius: 10)
                shape.fill(Color(uiColor: .secondarySystemGroupedBackground))
                    .overlay { shape.strokeBorder(Color(uiColor: .separator), lineWidth: 1 / displayScale) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pad-annotation-card-\(threadID)")
    }

    private func removeHighlight(_ thread: PadThreadDTO) {
        isRemoving = true
        Task { @MainActor in
            defer { isRemoving = false }
            if await plugin.deleteThread(threadID: thread.id, logicalPath: logicalPath, context: context) {
                onDismiss()
            } else {
                removalFailed = true
            }
        }
    }
}

struct PadReplyComposer: View {
    let review: PadReview
    let thread: PadThreadDTO
    let logicalPath: String
    let context: any PluginHostContext
    @State private var presentation = UUID()

    var body: some View {
        if let draft = review.drafts[thread.id], draft.owner == presentation {
            PadReviewField(
                text: Binding(
                    get: { draft.body },
                    set: { body in
                        guard draft.owner == presentation, !review.isSending, !review.isUncertain else { return }
                        draft.body = body
                    }
                ),
                placeholder: thread.commentPrompt,
                logicalPath: logicalPath,
                session: draft.bodySession,
                context: context,
                isInputDisabled: review.isSending || review.isUncertain
            )
            .onDisappear { review.release(thread.id, owner: presentation) }
        } else {
            Button("Edit draft") { acquire() }
                .buttonStyle(.borderless)
                .disabled(review.isSending || review.isUncertain || review.drafts[thread.id]?.owner != nil)
                .onAppear { acquire() }
        }
    }

    private func acquire() {
        _ = review.acquire(thread, isAnswer: false, owner: presentation)
    }
}

// MARK: - Anchored Floating New-Comment Composer

struct PadNewCommentCardView: View {
    let review: PadReview
    let draft: PadReview.Draft
    let logicalPath: String
    let context: any PluginHostContext
    let onDismiss: @MainActor () -> Void

    @Environment(\.displayScale) private var displayScale
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        PadNewCommentDraftView(
            review: review, draft: draft, logicalPath: logicalPath,
            context: context, onClose: onDismiss
        )
        .padding(12)
        .background {
            if width != .compact {
                let shape = RoundedRectangle(cornerRadius: 10)
                shape.fill(Color(uiColor: .secondarySystemGroupedBackground))
                    .overlay { shape.strokeBorder(Color(uiColor: .separator), lineWidth: 1 / displayScale) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pad-new-comment-card")
    }
}

private struct PadNewCommentDraftView: View {
    let review: PadReview
    let draft: PadReview.Draft
    let logicalPath: String
    let context: any PluginHostContext
    var onClose: (@MainActor () -> Void)?

    @State private var presentation = UUID()
    @State private var needsSettlement = false

    var body: some View {
        let isEditing = draft.owner == presentation
        VStack(alignment: .leading, spacing: 8) {
            Label(draft.title, systemImage: "text.bubble")
                .font(.subheadline.weight(.semibold))
            if isEditing {
                PadReviewField(
                    text: Binding(
                        get: { draft.body },
                        set: { body in
                            guard draft.owner == presentation, !review.isSending, !review.isUncertain else { return }
                            draft.body = body
                        }
                    ),
                    placeholder: "Write a comment…",
                    logicalPath: logicalPath,
                    session: draft.bodySession,
                    context: context,
                    autoFocus: true
                )
                .accessibilityIdentifier("pad-new-comment-field")
                if draft.captureFailed {
                    Text("The note changed. Select the passage again before commenting.").font(.footnote)
                } else if needsSettlement {
                    Text("Finish editing the comment, then try again.").font(.footnote)
                }
                Button("Done") {
                    if review.stageComment(draft, owner: presentation) { onClose?() }
                    else { needsSettlement = true }
                }
                .buttonStyle(.borderedProminent)
                .tint(SpitiPluginTheme.primaryActionTint)
                .disabled(draft.capture == nil || draft.trimmedBody.isEmpty)
                .accessibilityIdentifier("pad-new-comment-done")
            } else {
                if !draft.trimmedBody.isEmpty { PadMessageBody(text: draft.body) }
                Button("Edit draft") { review.editComment(draft, owner: presentation) }
                    .buttonStyle(.borderless)
                    .disabled(draft.owner != nil || review.isSending || review.isUncertain)
            }
            Button(onClose == nil ? "Discard draft" : "Cancel", role: .destructive) {
                review.release(draft.id, owner: presentation)
                review.discard(draft.id)
                onClose?()
            }
            .buttonStyle(.borderless)
            .disabled((draft.owner != nil && !isEditing) || review.isSending || review.isUncertain)
        }
        .onAppear {
            if onClose != nil { review.editComment(draft, owner: presentation) }
        }
        .onDisappear { review.release(draft.id, owner: presentation) }
    }
}

// MARK: - Annotations Index Popover

struct PadAnnotationsPopoverView: View {
    let plugin: PadUIPlugin
    let logicalPath: String
    let origin: PluginEditorOrigin
    let context: any PluginHostContext

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var width
    @State private var registeredReview: PadReview?
    @State private var expanded: Set<String> = []
    @State private var presenter = UUID()
    @State private var needsSelection = false

    private var state: PadUIPlugin.Route { plugin.projection(for: logicalPath, context: context) }
    private var review: PadReview { state.review }
    private var threads: [PadThreadDTO] { state.threads }

    private var stale: [PadReview.Draft] {
        let threadsByID = Dictionary(uniqueKeysWithValues: threads.map { ($0.id, $0) })
        return review.pending.filter { draft in
            guard !draft.isNewComment else { return false }
            guard let thread = threadsByID[draft.id] else { return true }
            return draft.isAnswer && thread.savedAnswer != nil
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                let newComments = review.pending.filter(\.isNewComment)
                if let error = state.error, threads.isEmpty && newComments.isEmpty && stale.isEmpty {
                    ContentUnavailableView("Annotations unavailable", systemImage: "exclamationmark.bubble", description: Text(error))
                } else if state.isLoading && threads.isEmpty && newComments.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if threads.isEmpty && stale.isEmpty && newComments.isEmpty {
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
                        ForEach(newComments, id: \.id) { draft in
                            PadNewCommentDraftView(
                                review: review, draft: draft, logicalPath: logicalPath, context: context
                            )
                        }
                        ForEach(stale, id: \.id) { draft in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(draft.title).font(.headline)
                                Text("Draft destination unavailable").font(.caption).foregroundStyle(.secondary)
                                PadMessageBody(text: draft.entry?.body ?? draft.wording)
                                if let provisional = draft.bodySession.recovery ?? draft.wordingSession.recovery {
                                    Text("Recovered input").font(.caption.weight(.semibold))
                                    PadMessageBody(text: provisional.source)
                                }
                                Button("Discard draft", role: .destructive) {
                                    review.discard(draft.id)
                                }
                                .buttonStyle(.borderless)
                                .disabled(review.isSending || review.isUncertain || draft.owner != nil)
                            }
                        }
                        ForEach(threads) { thread in
                            sheetThreadRow(thread)
                                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if review.hasPending || review.error != nil {
                    PadSendAccessory(review: review) {
                        plugin.sendReview(for: logicalPath, context: context)
                    }
                }
            }
            .navigationTitle("Annotations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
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
        }
        .frame(minWidth: 300, idealWidth: 340, minHeight: 260, idealHeight: 380)
        .onChange(of: ObjectIdentifier(review), initial: true) {
            registeredReview?.dismissAnnotations(presenter, from: origin)
            review.presentAnnotations(presenter, from: origin)
            registeredReview = review
        }
        .onDisappear {
            registeredReview?.dismissAnnotations(presenter, from: origin)
            registeredReview = nil
        }
        .accessibilityIdentifier("pad-annotations-popover")
        .alert("Select a passage or place the caret in the note to comment.", isPresented: $needsSelection) {
            Button("OK", role: .cancel) {}
        }
    }

    @ViewBuilder
    private func sheetThreadRow(_ thread: PadThreadDTO) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if width == .compact, thread.question != nil, thread.savedAnswer == nil {
                if thread.placement == nil { threadHeader(thread) }
                let draft = review.drafts[thread.id]
                PadCompactQuestionDisclosure(
                    prompt: thread.messages.first?.body ?? "",
                    decision: draft?.entry?.answer?.wording
                ) {
                    questionEditor(thread, showsPrompt: false)
                }
            } else if thread.question != nil {
                threadHeader(thread)
                questionEditor(thread)
            } else {
                threadHeader(thread)
                let isExpanded = expanded.contains(thread.id)
                Button {
                    if isExpanded { expanded.remove(thread.id) } else { expanded.insert(thread.id) }
                } label: {
                    HStack {
                        Text(thread.messages.first?.body ?? "Highlight").lineLimit(3)
                        Spacer()
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                if isExpanded {
                    ForEach(thread.messages.dropFirst()) { message in
                        PadMessageBody(text: message.body).font(.callout)
                    }
                    PadReplyComposer(review: review, thread: thread, logicalPath: logicalPath, context: context)
                }
                if thread.placement != nil {
                    Button("Reveal passage") { jumpAndFocus(thread) }
                        .buttonStyle(.borderless)
                }
            }
        }
    }

    @ViewBuilder
    private func questionEditor(_ thread: PadThreadDTO, showsPrompt: Bool = true) -> some View {
        PadQuestionView(
            thread: thread, review: review, logicalPath: logicalPath,
            context: context, allowsEditing: true, showsPrompt: showsPrompt
        )
        if thread.placement != nil {
            Button("Reveal question") {
                if plugin.revealQuestion(thread, at: logicalPath, origin: origin, context: context) {
                    dismiss()
                }
            }
            .buttonStyle(.borderless)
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
                    .foregroundStyle(.primary)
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
        if context.editor.revealDecoration(
            PluginScopedID(pluginID: plugin.pluginID, id: thread.id),
            range: range,
            in: origin,
            logicalPath: logicalPath
        ) {
            dismiss()
        }
    }

    private func startNewCommentFromCurrentSelection() {
        guard let selection = context.editor.selection(in: origin, logicalPath: logicalPath), selection.logicalPath == logicalPath else {
            needsSelection = true
            return
        }
        if plugin.presentComment(from: selection, context: context) { dismiss() }
        else { needsSelection = true }
    }


}


private struct PadCompactQuestionDisclosure<Editor: View>: View {
    let prompt: String
    let decision: String?
    let editor: () -> Editor
    @State private var isExpanded: Bool

    init(prompt: String, decision: String?, @ViewBuilder editor: @escaping () -> Editor) {
        self.prompt = prompt
        self.decision = decision
        self.editor = editor
        _isExpanded = State(initialValue: decision == nil)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded, content: editor) {
            VStack(alignment: .leading, spacing: 4) {
                PadMessageBody(text: prompt)
                    .font(.headline)
                if !isExpanded, let decision {
                    Label {
                        PadMessageBody(text: decision)
                    } icon: {
                        Image(systemName: "largecircle.fill.circle")
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .accessibilityIdentifier("pad-staged-question")
    }
}
