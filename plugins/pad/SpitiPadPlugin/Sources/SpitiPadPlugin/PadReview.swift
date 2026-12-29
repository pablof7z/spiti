import Foundation
import SpitiPluginKit
import SwiftUI

struct PadReviewRequest: Encodable, Sendable {
    let entries: [Entry]

    struct Entry: Encodable, Sendable {
        let threadID: String
        let body: String
        let answer: PadAnswerDTO?

        enum CodingKeys: String, CodingKey {
            case threadID = "thread_id"
            case body, answer
        }
    }
}

struct PadAnswerDTO: Codable, Hashable, Sendable {
    let wording: String
    let optionID: String?

    enum CodingKeys: String, CodingKey {
        case wording
        case optionID = "option_id"
    }
}

@MainActor
@Observable
final class PadReview {
    @MainActor
    @Observable
    final class Draft {
        let id: String
        let title: String
        let isAnswer: Bool
        var body = ""
        var wording = ""
        var optionID: String?
        var owner: UUID?
        let bodySession = PluginMarkdownComposerSession()
        let wordingSession = PluginMarkdownComposerSession()

        init(thread: PadThreadDTO, isAnswer: Bool) {
            id = thread.id
            title = thread.messages.first?.body ?? "Highlight"
            self.isAnswer = isAnswer
        }

        var hasRecovery: Bool { bodySession.recovery != nil || wordingSession.recovery != nil }

        var entry: PadReviewRequest.Entry? {
            let markdown = body.trimmingCharacters(in: .whitespacesAndNewlines)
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
    private(set) var isUncertain = false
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
        drafts.values.filter { $0.entry != nil || $0.optionID != nil || $0.hasRecovery }.sorted { $0.id < $1.id }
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

    func release(_ id: String, owner: UUID) {
        guard let draft = drafts[id], draft.owner == owner else { return }
        draft.owner = nil
    }

    func discard(_ id: String) {
        guard !isSending, !isUncertain, drafts[id]?.owner == nil else { return }
        drafts.removeValue(forKey: id)
        error = nil
    }

    func send(
        threads: [PadThreadDTO],
        logicalPath: String,
        context: any PluginHostContext,
        didCommit: @escaping @MainActor ([PadThreadDTO]) -> Void
    ) {
        guard !isSending, !isUncertain else { return }
        for draft in drafts.values where
            !draft.bodySession.settleIfMounted() || !draft.wordingSession.settleIfMounted()
        {
            error = draft.hasRecovery
                ? "Review the recovered input in Annotations before sending."
                : "Finish editing the reply or answer before sending."
            return
        }
        let byID = Dictionary(uniqueKeysWithValues: threads.map { ($0.id, $0) })
        for draft in pending {
            guard let thread = byID[draft.id], !draft.isAnswer || thread.savedAnswer == nil else {
                error = "A conversation changed. Open Annotations to review or discard its draft."
                return
            }
            guard draft.entry != nil else {
                error = "Enter wording for the selected option before sending."
                return
            }
        }
        let entries = pending.compactMap(\.entry)
        guard !entries.isEmpty else { return }
        isSending = true
        error = nil
        Task { @MainActor in
            defer { isSending = false }
            do {
                let result = try await context.noteData.invokeNoteAction(
                    for: logicalPath,
                    pluginID: "pad",
                    actionID: "send-review",
                    payload: PadReviewRequest(entries: entries),
                    author: context.editor.currentUserName,
                    role: "human",
                    returning: PadListResponseDTO.self
                )
                for item in entries {
                    drafts.removeValue(forKey: item.threadID)
                }
                didCommit(result.threads)
            } catch let rejection as PluginNoteActionRejection {
                self.error = rejection.detail
            } catch let failure as PluginTransportError {
                switch failure {
                case .unavailable, .unsupported:
                    self.error = "Couldn’t send replies. Open the note and try again."
                default:
                    isUncertain = true
                    self.error = "Send could not be confirmed. Your drafts are still here."
                }
            } catch {
                isUncertain = true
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
        if width == .compact {
            accessory(review)
                .sheet(isPresented: $showsAnnotations) { annotations }
        } else {
            accessory(review)
                .popover(isPresented: $showsAnnotations) { annotations }
        }
    }

    private func accessory(_ review: PadReview) -> some View {
        let covered = showsAnnotations || review.showsAnnotations(from: origin)
        return VStack(spacing: 0) {
            if covered {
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
                    .font(.footnote).foregroundStyle(.secondary)
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Button(review.isSending ? "Sending…" : review.error == nil ? "Send replies" : "Retry Send replies", action: send)
                    .buttonStyle(.borderedProminent)
                    .tint(SpitiPluginTheme.primaryActionTint)
                    .disabled(review.isSending || review.isUncertain || !review.hasPending)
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
    var isInputDisabled = false

    var body: some View {
        if let recovery = session.recovery {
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
            .disabled(isInputDisabled)
        } else {
            context.editor.markdownComposer(
                text: $text,
                placeholder: placeholder,
                logicalPath: logicalPath,
                session: session,
                autoFocus: autoFocus || session.restoredSelection != nil
            )
            .disabled(isInputDisabled)
        }
    }
}
