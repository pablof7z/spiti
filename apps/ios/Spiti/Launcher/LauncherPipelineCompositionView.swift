import SpitiExtensionPoints
import SpitiDesignSystem
import SwiftUI
import UIKit
import SpitiCore

/// Ranked downstream command picker shown after pressing `|` in Omnibar composition.
struct LauncherPipePickerListView: View {
    let ranked: [(descriptor: ExecutableCommandDescriptor, autoMatchCount: Int)]
    @Binding var selection: String?
    var scrollToken: Int = 0
    let onSelectCommand: (ExecutableCommandDescriptor) -> Void

    var body: some View {
        ScrollViewReader { scrollProxy in
            List(selection: $selection) {
                ForEach(ranked, id: \.descriptor.id) { entry in
                    Button {
                        onSelectCommand(entry.descriptor)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: entry.descriptor.systemImage)
                                .font(.system(size: 14, weight: .medium))
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.descriptor.title)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(.primary)
                                if let subtitle = entry.descriptor.subtitle {
                                    Text(subtitle)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if entry.autoMatchCount > 0 {
                                Text("Auto-binds")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.spitiAccent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.spitiAccent.opacity(0.12), in: Capsule())
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                    .id(entry.descriptor.id)
                    .tag(entry.descriptor.id)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("launcher-pipe-candidate-\(entry.descriptor.id)")
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .accessibilityIdentifier("launcher-pipe-picker-list")
            .onChange(of: scrollToken) { _, _ in
                if let selection {
                    scrollProxy.scrollTo(selection, anchor: .center)
                }
            }
        }
    }
}

struct PipelineOutputBindingActions: View {
    let fields: [PipelineUpstreamField]
    let onSelect: (CommandStepArgument) -> Void

    var body: some View {
        ForEach(fields) { field in
            Button(field.displayLabel) {
                onSelect(.output(stepIndex: field.stepIndex, field: field.field.id))
            }
        }
    }
}

/// Full-area borderless wrapping UITextView used for `.text` slots in composable omnibar commands.
/// Plain Return applies (or runs if prompted); ⌘Return commits and runs immediately;
/// Tab commits without executing (ready for `|`); Shift+Return inserts a newline;
/// Backspace/Left Arrow when empty pops back; Esc steps back.
struct CompositionPromptTextView: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusToken: Int
    let onSubmit: () -> Void
    let onCommandSubmit: () -> Void
    let onCommitWithoutExecuting: () -> Void
    let onBackspaceWhenEmpty: () -> Void
    let onCancel: () -> Void
    let onLauncherCommand: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> PromptUITextView {
        let tv = PromptUITextView()
        tv.delegate = context.coordinator
        tv.handlers = context.coordinator
        tv.backgroundColor = .clear
        tv.font = UIFont.systemFont(ofSize: 16)
        tv.textColor = .label
        tv.tintColor = .label
        tv.textContainerInset = UIEdgeInsets(top: 16, left: 14, bottom: 16, right: 14)
        tv.alwaysBounceVertical = true
        tv.keyboardDismissMode = .none
        tv.accessibilityIdentifier = "launcher-composition-text-input"
        tv.accessibilityLabel = placeholder
        #if targetEnvironment(macCatalyst)
        tv.focusEffect = nil
        #endif
        tv.placeholderLabel.text = placeholder
        tv.placeholderLabel.isHidden = !text.isEmpty
        tv.text = text
        context.coordinator.lastFocusToken = focusToken
        DispatchQueue.main.async {
            if tv.window != nil, !tv.isFirstResponder { tv.becomeFirstResponder() }
        }
        return tv
    }

    func updateUIView(_ tv: PromptUITextView, context: Context) {
        context.coordinator.parent = self
        tv.handlers = context.coordinator
        if tv.text != text { tv.text = text }
        if tv.placeholderLabel.text != placeholder {
            tv.placeholderLabel.text = placeholder
            tv.accessibilityLabel = placeholder
        }
        tv.placeholderLabel.isHidden = !text.isEmpty
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                if tv.window != nil, !tv.isFirstResponder { tv.becomeFirstResponder() }
            }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: CompositionPromptTextView
        var lastFocusToken: Int = -1
        init(parent: CompositionPromptTextView) { self.parent = parent }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            if text == "\n" || text == "\r" {
                if let promptView = textView as? PromptUITextView, promptView.allowNextNewline {
                    promptView.allowNextNewline = false
                    return true
                }
                parent.onSubmit()
                return false
            }
            return true
        }

        func textViewDidChange(_ textView: UITextView) {
            let next = textView.text ?? ""
            if let promptView = textView as? PromptUITextView { promptView.placeholderLabel.isHidden = !next.isEmpty }
            if parent.text != next { parent.text = next }
        }

        func submit() { parent.onSubmit() }
        func commandSubmit() { parent.onCommandSubmit() }
        func commitWithoutExecuting() { parent.onCommitWithoutExecuting() }
        func backspaceWhenEmpty() { parent.onBackspaceWhenEmpty() }
        func cancel() { parent.onCancel() }
        func launcherCommand(_ commandID: String) { parent.onLauncherCommand(commandID) }
    }

    final class PromptUITextView: UITextView {
        weak var handlers: Coordinator?
        var allowNextNewline = false
        let placeholderLabel: UILabel = {
            let label = UILabel()
            label.font = UIFont.systemFont(ofSize: 16)
            label.textColor = .tertiaryLabel
            label.numberOfLines = 0
            label.translatesAutoresizingMaskIntoConstraints = false
            return label
        }()

        override init(frame: CGRect, textContainer: NSTextContainer?) {
            super.init(frame: frame, textContainer: textContainer)
            addSubview(placeholderLabel)
            NSLayoutConstraint.activate([
                placeholderLabel.topAnchor.constraint(equalTo: topAnchor, constant: 16),
                placeholderLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 19),
                placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: frameLayoutGuide.trailingAnchor, constant: -19),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil && !isFirstResponder {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.window != nil, !self.isFirstResponder else { return }
                    self.becomeFirstResponder()
                }
            }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            for press in presses {
                guard let key = press.key else { continue }
                if key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter {
                    let mods = key.modifierFlags
                    if mods.contains(.command) { handlers?.commandSubmit(); return }
                    if mods.contains(.shift) || mods.contains(.alternate) {
                        allowNextNewline = true
                        super.pressesBegan(presses, with: event)
                        allowNextNewline = false
                        return
                    }
                    handlers?.submit()
                    return
                }
                if key.keyCode == .keyboardEscape { handlers?.cancel(); return }
                if key.keyCode == .keyboardTab {
                    if key.modifierFlags.contains(.shift) { handlers?.backspaceWhenEmpty() } else { handlers?.commitWithoutExecuting() }
                    return
                }
                if (key.keyCode == .keyboardDeleteOrBackspace || key.keyCode == .keyboardLeftArrow),
                   (text ?? "").isEmpty {
                    handlers?.backspaceWhenEmpty()
                    return
                }
            }
            super.pressesBegan(presses, with: event)
        }

        override var keyCommands: [UIKeyCommand]? {
            var commands: [UIKeyCommand] = [
                UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleCancel)),
                UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(handleSubmit)),
                UIKeyCommand(input: "\r", modifierFlags: [.command], action: #selector(handleCommandSubmit)),
            ]
            let scopedBindings = MainActor.assumeIsolated { KeymapStore.shared.activeLauncherScopedBindings() }
            for (commandID, binding) in scopedBindings {
                commands.append(UIKeyCommand(
                    title: "",
                    action: #selector(handleLauncherScopedCommand(_:)),
                    input: binding.key.uiKeyCommandInput,
                    modifierFlags: binding.modifiers.uiKeyModifierFlags,
                    propertyList: commandID
                ))
            }
            for command in commands { command.wantsPriorityOverSystemBehavior = true }
            return commands
        }

        @objc private func handleSubmit() {
            handlers?.submit()
        }
        @objc private func handleCommandSubmit() {
            handlers?.commandSubmit()
        }
        @objc private func handleCancel() { handlers?.cancel() }
        @objc private func handleLauncherScopedCommand(_ command: UIKeyCommand) {
            guard let raw = command.propertyList as? String else { return }
            handlers?.launcherCommand(raw)
        }
        #if targetEnvironment(macCatalyst)
        @objc func cancelOperation(_ sender: Any?) { handleCancel() }
        #endif
    }
}
