import SpitiPluginKit
import SwiftUI

struct PadQuestionView: View {
    let thread: PadThreadDTO
    let review: PadReview
    let logicalPath: String
    let context: any PluginHostContext
    let allowsEditing: Bool
    var showsPrompt = true
    var focusActions: PluginBlockFocusActions?
    var focusRequest: PluginBlockFocusRequest?
    var isBlockFocused = false

    private struct EditingViewport: Equatable, Sendable {
        let height: CGFloat
        let cardHeight: CGFloat
    }

    @State private var presentation = UUID()
    @State private var editingViewport: EditingViewport?
    @State private var activeOptionBounds: CGRect?
    @State private var showWrittenAnswer = false
    @AccessibilityFocusState private var promptFocused: Bool
    @Environment(\.displayScale) private var displayScale

    private var draft: PadReview.Draft? { review.drafts[thread.id] }
    private var isInlineOnPhone: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        focusActions != nil && UIDevice.current.userInterfaceIdiom == .phone
        #endif
    }
    private var isEditingInlineOption: Bool {
        draft?.owner == presentation && draft?.optionEditor == .inlinePhone
    }
    private var mayEdit: Bool {
        allowsEditing && !review.isSending && !review.isUncertain
            && (draft?.owner == nil || draft?.owner == presentation)
    }

    var body: some View {
        let editingInline = isEditingInlineOption
        return VStack(alignment: .leading, spacing: 10) {
            if let saved = thread.savedAnswer {
                DisclosureGroup {
                    PadMessageBody(text: saved.body)
                        .padding(.top, 6)
                    ForEach(thread.messages.filter { $0.id != saved.id }) { message in
                        PadMessageBody(text: message.body)
                    }
                } label: {
                    Label(saved.answer?.wording ?? saved.body, systemImage: "checkmark")
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .accessibilityLabel("Saved answer: \(saved.answer?.wording ?? saved.body)")
                }
                .disclosureGroupStyle(PadSavedAnswerDisclosureStyle())
            } else {
                if showsPrompt, let prompt = thread.messages.first {
                    PadMessageBody(text: prompt.body)
                        .font(.headline)
                        .accessibilityFocused($promptFocused)
                }
                if let question = thread.question, !question.options.isEmpty {
                    ForEach(question.options) { option in
                        optionRow(option)
                    }
                    if mayEdit {
                        #if targetEnvironment(macCatalyst)
                        Text("Double-click an option to edit it.")
                            .font(.caption).foregroundStyle(.primary)
                        #else
                        Text("Touch and hold an option to edit it.")
                            .font(.caption).foregroundStyle(.primary)
                        #endif
                    }
                    Button("Write an answer") {
                        guard let draft = review.acquire(thread, isAnswer: true, owner: presentation) else { return }
                        guard draft.wordingSession.settleIfMounted() else { return }
                        draft.wordingSession.retire()
                        draft.optionID = nil
                        draft.optionEditor = nil
                        showWrittenAnswer = true
                        focusActions?.claimFocus()
                    }
                    .buttonStyle(.borderless)
                    .disabled(!mayEdit)
                }
                if draft?.owner == presentation, let draft {
                    let placeholder = draft.optionID == nil ? "Write an answer…" : "Add context…"
                    PadReviewField(
                        text: fieldBinding(draft, \.body),
                        placeholder: placeholder,
                        logicalPath: logicalPath,
                        session: draft.bodySession,
                        context: context,
                        autoFocus: showWrittenAnswer,
                        isInputDisabled: !mayEdit
                    )
                } else if thread.question?.options.isEmpty == true || draft?.entry != nil || draft?.hasRecovery == true {
                    Button(draft == nil ? "Write an answer" : "Edit answer draft") {
                        guard let draft = review.acquire(thread, isAnswer: true, owner: presentation) else { return }
                        if draft.wordingSession.recovery != nil && draft.optionID != nil {
                            draft.optionEditor = isInlineOnPhone ? .inlinePhone : .standard
                        }
                        showWrittenAnswer = draft.optionID == nil
                        focusActions?.claimFocus()
                    }
                    .buttonStyle(.borderless)
                    .disabled(!mayEdit)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color(uiColor: .separator), lineWidth: 1 / displayScale)
                .allowsHitTesting(false)
        }
        .coordinateSpace(.named(presentation))
        .onGeometryChange(for: EditingViewport?.self) { geometry in
            guard editingInline, let viewport = geometry.bounds(of: .scrollView(axis: .vertical)),
                  viewport.height > 0 else { return nil }
            return EditingViewport(height: viewport.height, cardHeight: geometry.size.height)
        } action: { viewport in
            editingViewport = viewport
            revealInlineOption()
        }
        .onChange(of: isBlockFocused) { _, focused in
            if !focused { finishInlineOptionEdit() }
        }
        .onChange(of: focusRequest) { _, value in
            if value != nil { promptFocused = true }
        }
        .onChange(of: thread.savedAnswer?.id) { _, saved in
            if saved != nil { review.release(thread.id, owner: presentation) }
        }
        .onDisappear {
            review.release(thread.id, owner: presentation)
        }
        .accessibilityIdentifier("pad-question-\(thread.id)")
    }

    private func fieldBinding(_ draft: PadReview.Draft, _ field: ReferenceWritableKeyPath<PadReview.Draft, String>) -> Binding<String> {
        Binding(
            get: { draft[keyPath: field] },
            set: { value in
                guard draft.owner == presentation, !review.isSending, !review.isUncertain else { return }
                draft[keyPath: field] = value
            }
        )
    }

    @ViewBuilder
    private func optionRow(_ option: PadQuestionDTO.Option) -> some View {
        let selected = draft?.optionID == option.id
        if let draft, draft.owner == presentation, selected, draft.optionEditor != nil {
            PadReviewField(
                text: fieldBinding(draft, \.wording),
                placeholder: "Option wording",
                logicalPath: logicalPath,
                session: draft.wordingSession,
                context: context,
                autoFocus: true,
                showsFormattingToolbar: draft.optionEditor != .inlinePhone,
                isInputDisabled: !mayEdit,
                onFocusChanged: { focused in
                    if !focused { finishInlineOptionEdit() }
                }
            )
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                // UIKit can scroll the first responder into view during keyboard presentation.
                revealInlineOption()
            }
            .onGeometryChange(for: CGRect.self) { geometry in
                geometry.frame(in: .named(presentation))
            } action: { bounds in
                guard isEditingInlineOption else { return }
                activeOptionBounds = bounds
                if let viewport = editingViewport, viewport.cardHeight > viewport.height {
                    revealInlineOption()
                }
            }
        } else {
            Button {
                choose(option, editing: false)
            } label: {
                Label(selected ? (draft?.wording ?? option.wording) : option.wording,
                      systemImage: selected ? "largecircle.fill.circle" : "circle")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction(named: Text("Edit option")) { choose(option, editing: true) }
            .contextMenu {
                Button("Edit option", systemImage: "pencil") { choose(option, editing: true) }
            }
            #if targetEnvironment(macCatalyst)
            .simultaneousGesture(TapGesture(count: 2).onEnded { choose(option, editing: true) })
            #endif
            .disabled(!mayEdit)

            if let draft, draft.owner == presentation, selected, let recovery = draft.wordingSession.recovery {
                PadRecoveredInput(text: fieldBinding(draft, \.wording), session: draft.wordingSession, recovery: recovery)
                    .disabled(!mayEdit)
            }
        }
    }

    private func revealInlineOption() {
        guard isEditingInlineOption, let viewport = editingViewport else { return }
        let scrollableHeight = viewport.cardHeight - viewport.height
        guard scrollableHeight > 0 else {
            focusActions?.reveal(.center)
            return
        }
        guard let activeOptionBounds else { return }
        // Align matching points in the card and viewport to center the active row.
        let centeredOffset = activeOptionBounds.midY - viewport.height / 2
        let anchor = min(1, max(0, centeredOffset / scrollableHeight))
        focusActions?.reveal(UnitPoint(x: 0.5, y: anchor))
    }

    private func finishInlineOptionEdit() {
        guard isEditingInlineOption, let draft else { return }
        draft.wordingSession.retire()
        draft.optionEditor = nil
        activeOptionBounds = nil
    }

    private func choose(_ option: PadQuestionDTO.Option, editing: Bool) {
        guard let draft = review.acquire(thread, isAnswer: true, owner: presentation),
              draft.wordingSession.settleIfMounted() else { return }
        if draft.optionID != option.id || !editing {
            draft.wordingSession.retire()
        }
        if draft.optionID != option.id {
            draft.optionID = option.id
            draft.wording = option.wording
        }
        showWrittenAnswer = false
        draft.optionEditor = editing ? (isInlineOnPhone ? .inlinePhone : .standard) : nil
        if editing || !isInlineOnPhone {
            focusActions?.claimFocus()
        }
    }
}

private struct PadSavedAnswerDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading) {
            Button {
                configuration.isExpanded.toggle()
            } label: {
                HStack {
                    configuration.label
                    Spacer(minLength: 8)
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")

            if configuration.isExpanded {
                configuration.content
            }
        }
    }
}

struct PadMessageBody: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                if line.isEmpty {
                    Color.clear.frame(height: 4).accessibilityHidden(true)
                } else {
                    Text((try? AttributedString(markdown: line,
                        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(line))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .textSelection(.enabled)
    }
}
