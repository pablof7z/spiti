import SpitiPluginKit
import SwiftUI

/// Native SwiftUI structured-question card supporting:
/// - 1-click single-question single-choice ("Next Actions")
/// - multi-question segmented `Picker`, multiple-choice, and freeform inputs
/// - read-only answered summary
public struct MosaicoQuestionCardView: View {
    public let questionEventID: String
    public let questions: [MosaicoQuestion]
    public let answer: MosaicoAnswerSummary?
    public let onAnswer: (@MainActor (String, [MosaicoQuestionAnswer]) async -> String?)?

    @State private var selectedQuestionID: String
    @State private var selectedChoicesByQuestion: [String: [String]] = [:]
    @State private var freeformByQuestion: [String: String] = [:]
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    public init(
        questionEventID: String,
        questions: [MosaicoQuestion],
        answer: MosaicoAnswerSummary? = nil,
        onAnswer: (@MainActor (String, [MosaicoQuestionAnswer]) async -> String?)? = nil
    ) {
        self.questionEventID = questionEventID
        self.questions = questions
        self.answer = answer
        self.onAnswer = onAnswer
        _selectedQuestionID = State(initialValue: questions.first?.id ?? "")
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let answer {
                answeredSummaryView(answer)
            } else if isSingleClickMode, let question = questions.first {
                singleClickQuestionView(question)
            } else if !questions.isEmpty {
                interactiveFormView
            }

            if let errorMessage, !errorMessage.isEmpty {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
    }

    private var isSingleClickMode: Bool {
        questions.count == 1 && questions[0].kind == .singleChoice
    }

    @ViewBuilder
    private func singleClickQuestionView(_ question: MosaicoQuestion) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            questionHeader(question)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(question.options.enumerated()), id: \.element.id) { index, option in
                    if index == 0 {
                        Button {
                            submitAnswers([
                                MosaicoQuestionAnswer(questionId: question.id, values: [option.id])
                            ])
                        } label: {
                            optionButtonLabel(option)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(SpitiPluginTheme.primaryActionTint)
                        .disabled(isSubmitting || onAnswer == nil)
                    } else {
                        Button {
                            submitAnswers([
                                MosaicoQuestionAnswer(questionId: question.id, values: [option.id])
                            ])
                        } label: {
                            optionButtonLabel(option)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isSubmitting || onAnswer == nil)
                    }
                }
            }

            if isSubmitting {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Sending answer…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var interactiveFormView: some View {
        VStack(alignment: .leading, spacing: 10) {
            if questions.count > 1 {
                Picker("Question", selection: $selectedQuestionID) {
                    ForEach(questions) { question in
                        Text(question.displayShortTitle).tag(question.id)
                    }
                }
                .pickerStyle(.segmented)
            }

            if let activeQuestion = activeQuestion {
                questionHeader(activeQuestion)

                switch activeQuestion.kind {
                case .singleChoice:
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(activeQuestion.options) { option in
                            let selected = selectedChoicesByQuestion[activeQuestion.id]?.contains(option.id) == true
                            Button {
                                selectedChoicesByQuestion[activeQuestion.id] = [option.id]
                            } label: {
                                choiceRowLabel(
                                    option: option,
                                    systemImage: selected ? "checkmark.circle.fill" : "circle",
                                    isSelected: selected
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(isSubmitting || onAnswer == nil)
                        }
                    }

                case .multipleChoice:
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(activeQuestion.options) { option in
                            let selected = selectedChoicesByQuestion[activeQuestion.id]?.contains(option.id) == true
                            Button {
                                toggleMultipleChoice(questionID: activeQuestion.id, optionID: option.id)
                            } label: {
                                choiceRowLabel(
                                    option: option,
                                    systemImage: selected ? "checkmark.square.fill" : "square",
                                    isSelected: selected
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(isSubmitting || onAnswer == nil)
                        }
                    }

                case .freeform:
                    TextField(
                        "Type your answer…",
                        text: Binding(
                            get: { freeformByQuestion[activeQuestion.id] ?? "" },
                            set: { freeformByQuestion[activeQuestion.id] = $0 }
                        ),
                        axis: .vertical
                    )
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...5)
                    .disabled(isSubmitting || onAnswer == nil)
                }
            }

            HStack(spacing: 8) {
                Button {
                    submitAnswers(collectedAnswers)
                } label: {
                    if isSubmitting {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Submitting…")
                        }
                    } else {
                        Text("Submit Answer")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(SpitiPluginTheme.primaryActionTint)
                .disabled(isSubmitting || onAnswer == nil || collectedAnswers.isEmpty)

                Spacer()
            }
        }
    }

    @ViewBuilder
    private func answeredSummaryView(_ summary: MosaicoAnswerSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
                Text("Answered by @\(summary.author)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            ForEach(summary.answers, id: \.questionId) { ans in
                let question = questions.first { $0.id == ans.questionId }
                let label = question?.displayShortTitle ?? ans.questionId
                let displayValue = formattedAnswerValues(ans.values, for: question)
                LabeledContent(label, value: displayValue)
                    .font(.subheadline)
            }
        }
    }

    @ViewBuilder
    private func questionHeader(_ question: MosaicoQuestion) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(question.title)
                .font(.subheadline.weight(.semibold))
            if let description = question.description,
               !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func optionButtonLabel(_ option: MosaicoQuestionOption) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(option.title)
                .font(.subheadline.weight(.medium))
            if let description = option.description,
               !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(description)
                    .font(.caption)
                    .opacity(0.85)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func choiceRowLabel(
        option: MosaicoQuestionOption,
        systemImage: String,
        isSelected: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(isSelected ? SpitiPluginTheme.primaryActionTint : .secondary)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(option.title)
                    .font(.subheadline)
                if let description = option.description,
                   !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 2)
    }

    private var activeQuestion: MosaicoQuestion? {
        questions.first { $0.id == selectedQuestionID } ?? questions.first
    }

    private func toggleMultipleChoice(questionID: String, optionID: String) {
        var current = selectedChoicesByQuestion[questionID] ?? []
        if let idx = current.firstIndex(of: optionID) {
            current.remove(at: idx)
        } else {
            current.append(optionID)
        }
        selectedChoicesByQuestion[questionID] = current
    }

    private var collectedAnswers: [MosaicoQuestionAnswer] {
        var out: [MosaicoQuestionAnswer] = []
        for question in questions {
            switch question.kind {
            case .singleChoice, .multipleChoice:
                let values = selectedChoicesByQuestion[question.id] ?? []
                if !values.isEmpty {
                    out.append(MosaicoQuestionAnswer(questionId: question.id, values: values))
                }
            case .freeform:
                let trimmed = (freeformByQuestion[question.id] ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    out.append(MosaicoQuestionAnswer(questionId: question.id, values: [trimmed]))
                }
            }
        }
        return out
    }

    private func formattedAnswerValues(_ values: [String], for question: MosaicoQuestion?) -> String {
        guard let question else {
            return values.joined(separator: ", ")
        }
        switch question.kind {
        case .freeform:
            return values.joined(separator: ", ")
        case .singleChoice, .multipleChoice:
            let titles = values.map { val in
                question.options.first(where: { $0.id == val })?.title ?? val
            }
            return titles.joined(separator: ", ")
        }
    }

    private func submitAnswers(_ answers: [MosaicoQuestionAnswer]) {
        guard let onAnswer, !answers.isEmpty, !isSubmitting else { return }
        isSubmitting = true
        errorMessage = nil
        Task { @MainActor in
            let feedback = await onAnswer(questionEventID, answers)
            isSubmitting = false
            if let feedback, !feedback.isEmpty {
                errorMessage = feedback
            }
        }
    }
}
