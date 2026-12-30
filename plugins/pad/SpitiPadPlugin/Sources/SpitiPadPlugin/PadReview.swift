import Foundation
import SpitiPluginKit
import SwiftUI

struct PadReviewRequest: Encodable, Sendable {
    let entries: [Entry]
    let comments: [NewComment]

    struct NewComment: Encodable, Equatable, Sendable {
        let draftID: String
        let body: String
        let capture: PadCapturedComment

        enum CodingKeys: String, CodingKey {
            case draftID = "draft_id"
            case body, capture
        }
    }

    struct Entry: Encodable, Equatable, Sendable {
        let threadID: String
        let body: String
        let answer: PadAnswerDTO?

        enum CodingKeys: String, CodingKey {
            case threadID = "thread_id"
            case body, answer
        }
    }
}

struct PadCommentSelection: Encodable, Sendable {
    let utf16Start: Int
    let utf16End: Int
    let bodyOffset: Int
    let displayedBody: String

    enum CodingKeys: String, CodingKey {
        case utf16Start = "utf16_start"
        case utf16End = "utf16_end"
        case bodyOffset = "body_offset"
        case displayedBody = "displayed_body"
    }
}

struct PadCapturedComment: Codable, Equatable, Sendable {
    let documentID: String
    let anchor: Anchor

    struct Anchor: Codable, Equatable, Sendable {
        let startCursor: [UInt8]
        let endCursor: [UInt8]
        let exact: String
        let prefix: String
        let suffix: String
        let hintUTF16Start: UInt32

        enum CodingKeys: String, CodingKey {
            case startCursor = "start_cursor"
            case endCursor = "end_cursor"
            case exact, prefix, suffix
            case hintUTF16Start = "hint_utf16_start"
        }
    }

    enum CodingKeys: String, CodingKey {
        case documentID = "document_id"
        case anchor
    }
}

struct PadReviewResponse: Decodable, Sendable {
    let created: [String: String]
}

struct PadAnswerDTO: Codable, Hashable, Sendable {
    let wording: String
    let optionID: String?

    enum CodingKeys: String, CodingKey {
        case wording
        case optionID = "option_id"
    }
}

enum PadCommentOutcome: Sendable {
    case saved(CommandValue)
    case unavailable
}

@MainActor
@Observable
final class PadReview {
    @MainActor
    @Observable
    final class Draft {
        enum OptionEditor { case standard, inlinePhone }

        let id: String
        let title: String
        let isAnswer: Bool
        var body = ""
        var wording = ""
        var optionID: String?
        var optionEditor: OptionEditor?
        var owner: UUID?
        let isNewComment: Bool
        let waiter: SingleShotAction<PadCommentOutcome>?
        var capture: PadCapturedComment?
        var captureFailed = false
        var staged = false
        let bodySession = PluginMarkdownComposerSession()
        let wordingSession = PluginMarkdownComposerSession()

        init(thread: PadThreadDTO, isAnswer: Bool) {
            id = thread.id
            title = thread.messages.first?.body ?? "Highlight"
            self.isAnswer = isAnswer
            isNewComment = false
            waiter = nil
        }

        init(id: UUID, passage: String, waiter: SingleShotAction<PadCommentOutcome>?) {
            self.id = id.uuidString
            title = passage.isEmpty ? "New comment" : passage
            isAnswer = false
            isNewComment = true
            self.waiter = waiter
        }

        var trimmedBody: String { body.trimmingCharacters(in: .whitespacesAndNewlines) }

        var newComment: PadReviewRequest.NewComment? {
            guard isNewComment, staged, let capture, !trimmedBody.isEmpty else { return nil }
            return .init(draftID: id, body: trimmedBody, capture: capture)
        }

        var hasRecovery: Bool { bodySession.recovery != nil || wordingSession.recovery != nil }

        var entry: PadReviewRequest.Entry? {
            guard !isNewComment else { return nil }
            let markdown = trimmedBody
            guard isAnswer else {
                return markdown.isEmpty ? nil : .init(threadID: id, body: markdown, answer: nil)
            }
            let decision = optionID == nil ? markdown : wording.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !decision.isEmpty else { return nil }
            let fullBody = optionID == nil || markdown.isEmpty ? decision : decision + "\n\n" + markdown
            return .init(threadID: id, body: fullBody, answer: .init(wording: decision, optionID: optionID))
        }
    }

    private(set) var drafts: [String: Draft] = [:]
    private(set) var isSending = false
    private struct Submission {
        let request: PluginBoundNoteRequest<PadReviewRequest>
        let entries: [PadReviewRequest.Entry]
        let comments: [PadReviewRequest.NewComment]
    }

    private var submission: Submission?
    var isUncertain: Bool { submission != nil && !isSending }
    var error: String?
    private var annotations: [PluginEditorOrigin: UUID] = [:]

    func presentAnnotations(_ presenter: UUID, from origin: PluginEditorOrigin) {
        annotations[origin] = presenter
    }

    func dismissAnnotations(_ presenter: UUID, from origin: PluginEditorOrigin) {
        if annotations[origin] == presenter { annotations.removeValue(forKey: origin) }
    }

    func showsAnnotations(from origin: PluginEditorOrigin) -> Bool {
        annotations[origin] != nil
    }

    var pending: [Draft] {
        drafts.values.filter { $0.isNewComment || $0.entry != nil || $0.optionID != nil || $0.hasRecovery }
            .sorted { $0.id < $1.id }
    }

    var isEditingInlinePhoneOption: Bool {
        drafts.values.contains { $0.optionEditor == .inlinePhone }
    }

    var hasPending: Bool {
        !pending.isEmpty
    }

    func acquire(_ thread: PadThreadDTO, isAnswer: Bool, owner: UUID) -> Draft? {
        guard !isSending, !isUncertain else { return nil }
        let draft = drafts[thread.id] ?? Draft(thread: thread, isAnswer: isAnswer)
        guard draft.owner == nil || draft.owner == owner else { return nil }
        draft.owner = owner
        drafts[thread.id] = draft
        return draft
    }

    func adoptUnboundDrafts(from source: PadReview, for document: UUID) {
        guard source !== self else { return }
        for draft in source.drafts.values where draft.isNewComment {
            guard let capture = draft.capture,
                  UUID(uuidString: capture.documentID) == document,
                  drafts[draft.id] == nil else { continue }
            drafts[draft.id] = draft
        }
    }

    func beginComment(_ draft: Draft) -> Bool {
        guard !isSending, !isUncertain else { return false }
        drafts[draft.id] = draft
        return true
    }

    func editComment(_ draft: Draft, owner: UUID) {
        guard !isSending, !isUncertain, drafts[draft.id] === draft, draft.owner == nil else { return }
        draft.owner = owner
        draft.staged = false
    }

    func stageComment(_ draft: Draft, owner: UUID) -> Bool {
        guard !isSending, !isUncertain, draft.owner == owner,
              draft.bodySession.settleIfMounted(), draft.capture != nil, !draft.trimmedBody.isEmpty else {
            return false
        }
        draft.staged = true
        release(draft.id, owner: owner)
        error = nil
        return true
    }

    func release(_ id: String, owner: UUID) {
        guard let draft = drafts[id], draft.owner == owner else { return }
        draft.bodySession.retire()
        draft.wordingSession.retire()
        draft.optionEditor = nil
        draft.owner = nil
    }

    func discard(_ id: String) {
        guard !isSending, !isUncertain, drafts[id]?.owner == nil else { return }
        drafts.removeValue(forKey: id)?.waiter?.cancel()
        error = nil
    }

    func send(
        threads: [PadThreadDTO],
        logicalPath: String,
        binding: PluginNoteBinding,
        incarnation: UUID,
        context: any PluginHostContext
    ) {
        guard !isSending else { return }
        if let submission {
            dispatch(submission, logicalPath: logicalPath, context: context)
            return
        }
        for draft in drafts.values where
            !draft.bodySession.settleIfMounted() || !draft.wordingSession.settleIfMounted()
        {
            error = draft.hasRecovery
                ? "Review the recovered input before sending."
                : "Finish editing the reply or answer before sending."
            return
        }
        let byID = Dictionary(uniqueKeysWithValues: threads.map { ($0.id, $0) })
        for draft in pending {
            if draft.isNewComment {
                guard draft.newComment != nil else {
                    error = "Finish or discard the new comment in Annotations before sending."
                    return
                }
                continue
            }
            guard let thread = byID[draft.id] else {
                let title = draft.title.split(whereSeparator: \.isNewline).first.map { String($0.prefix(80)) }
                let label = title.map { " for “\($0)”" } ?? ""
                let kind = draft.isAnswer ? "answer" : "reply"
                error = "The \(kind) draft\(label) no longer has a conversation. Open Annotations to review or discard it."
                return
            }
            if draft.isAnswer, thread.savedAnswer != nil {
                error = "This question already has a saved answer. Open Annotations to review or discard your draft."
                return
            }
            guard draft.entry != nil else {
                error = "Enter wording for the selected option before sending."
                return
            }
        }
        let entries = pending.compactMap(\.entry)
        let comments = pending.compactMap(\.newComment)
        guard !entries.isEmpty || !comments.isEmpty else { return }
        let request = PluginBoundNoteRequest(
            payload: PadReviewRequest(entries: entries, comments: comments),
            binding: binding, incarnation: incarnation, attempt: UUID()
        )
        let frozen = Submission(request: request, entries: entries, comments: comments)
        submission = frozen
        dispatch(frozen, logicalPath: logicalPath, context: context)
    }

    private func dispatch(
        _ frozen: Submission,
        logicalPath: String,
        context: any PluginHostContext
    ) {
        isSending = true
        error = nil
        Task { @MainActor in
            defer { isSending = false }
            do {
                let response = try await context.noteData.invokeNoteAction(
                    for: logicalPath,
                    pluginID: "pad",
                    actionID: "commit-review",
                    payload: frozen.request,
                    author: context.editor.currentUserName,
                    role: "human",
                    returning: PluginBoundNoteResult<PadReviewResponse>.self
                )
                for entry in frozen.entries where drafts[entry.threadID]?.entry == entry {
                    drafts.removeValue(forKey: entry.threadID)
                }
                for comment in frozen.comments {
                    let draft = drafts[comment.draftID]
                    if draft?.newComment == comment {
                        drafts.removeValue(forKey: comment.draftID)
                    }
                    if let threadID = response.result.created[comment.draftID] {
                        draft?.waiter?.resolve(.saved(.object([
                            "path": .string(response.path),
                            "annotation": .string(threadID),
                        ])))
                    } else {
                        draft?.waiter?.cancel()
                    }
                }
                submission = nil
            } catch let rejection as PluginNoteActionRejection {
                submission = nil
                self.error = rejection.detail
            } catch is PluginNoteTargetUnavailable {
                self.error = "The note is unavailable. Your drafts are still here."
                for comment in frozen.comments {
                    drafts[comment.draftID]?.waiter?.resolve(.unavailable)
                }
            } catch {
                self.error = "Send could not be confirmed. Your drafts are still here."
            }
        }
    }

}

struct PadEditorReviewAccessory: View {
    let plugin: PadUIPlugin
    let logicalPath: String
    let origin: PluginEditorOrigin
    let context: any PluginHostContext

    @State private var showsAnnotations = false
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        let review = plugin.review(for: logicalPath, context: context)
        Group {
            if width == .compact {
                accessory(review)
                    .sheet(isPresented: $showsAnnotations) { annotations }
            } else {
                accessory(review)
                    .popover(isPresented: $showsAnnotations) { annotations }
            }
        }
        .onAppear { plugin.mountReview(for: logicalPath, context: context) }
        .onDisappear { plugin.unmountReview(for: logicalPath, context: context) }
        .onChange(of: logicalPath) { previous, current in
            plugin.unmountReview(for: previous, context: context)
            plugin.mountReview(for: current, context: context)
        }
    }

    private func accessory(_ review: PadReview) -> some View {
        let covered = showsAnnotations || review.showsAnnotations(from: origin)
        return VStack(spacing: 0) {
            if review.isEditingInlinePhoneOption {
                EmptyView()
            } else if covered {
                Color.clear.frame(height: 44).accessibilityHidden(true)
            } else if review.hasPending || review.error != nil {
                PadSendAccessory(review: review, annotations: { showsAnnotations = true }) {
                    plugin.sendReview(for: logicalPath, context: context)
                }
            }
        }
    }

    private var annotations: some View {
        PadAnnotationsPopoverView(plugin: plugin, logicalPath: logicalPath, origin: origin, context: context)
    }
}

struct PadAnnotationReviewAccessory: View {
    let plugin: PadUIPlugin
    let logicalPath: String
    let context: any PluginHostContext
    let review: PadReview

    var body: some View {
        if review.hasPending || review.error != nil {
            PadSendAccessory(review: review) {
                plugin.sendReview(for: logicalPath, context: context)
            }
        }
    }
}

struct PadSendAccessory: View {
    let review: PadReview
    var annotations: (() -> Void)?
    let send: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error = review.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                if let annotations {
                    Button("Annotations", systemImage: "list.bullet", action: annotations)
                }
                Text("\(review.pending.count) pending")
                    .font(.footnote).foregroundStyle(.primary)
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Button(review.isSending ? "Sending…" : review.isUncertain ? "Check Send" : review.error == nil ? "Send replies" : "Retry Send replies", action: send)
                    .buttonStyle(.borderedProminent)
                    .tint(SpitiPluginTheme.primaryActionTint)
                    .disabled(review.isSending || !review.hasPending)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .accessibilityIdentifier("pad-review-accessory")
    }
}

struct PadReviewField: View {
    @Binding var text: String
    let placeholder: String
    let logicalPath: String
    let session: PluginMarkdownComposerSession
    let context: any PluginHostContext
    var autoFocus = false
    var showsFormattingToolbar = true
    var isInputDisabled = false
    var onFocusChanged: (Bool) -> Void = { _ in }

    var body: some View {
        if let recovery = session.recovery {
            PadRecoveredInput(text: $text, session: session, recovery: recovery)
                .disabled(isInputDisabled)
        } else {
            context.editor.markdownComposer(
                text: $text,
                placeholder: placeholder,
                logicalPath: logicalPath,
                session: session,
                autoFocus: autoFocus || session.restoredSelection != nil,
                showsFormattingToolbar: showsFormattingToolbar,
                onFocusChanged: onFocusChanged
            )
            .disabled(isInputDisabled)
        }
    }
}

struct PadRecoveredInput: View {
    @Binding var text: String
    let session: PluginMarkdownComposerSession
    let recovery: PluginMarkdownComposerSession.Recovery

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recovered input").font(.caption.weight(.semibold))
            PadMessageBody(text: recovery.source)
            Button("Use recovered text") {
                if let recovered = session.resolveRecovery(accept: true) { text = recovered }
            }
            Button("Restore previous text") {
                _ = session.resolveRecovery(accept: false)
            }
        }
        .buttonStyle(.borderless)
    }
}
