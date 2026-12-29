import SpitiPluginKit
import SwiftUI
import UIKit

/// Lightweight Row 1 composition header rendered inside `LauncherContextHeaderBar`.
struct LauncherPipelineHeaderView: View {
    let session: LauncherCommandSession
    let commandCatalog: ParameterizedCommandCatalog
    let canPipe: Bool
    let onFocusSlot: (_ stepIndex: Int, _ parameterID: String) -> Void
    let onBindOutput: (_ stepIndex: Int, _ parameterID: String, _ binding: CommandStepArgument) -> Void
    let onBeginPipe: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if let logicalPath = session.contextLogicalPath, !logicalPath.isEmpty {
                let displayName = CanonicalLogicalPath(logicalPath).leaf ?? logicalPath
                Label(displayName.isEmpty ? logicalPath : displayName, systemImage: "doc.text")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier("launcher-composition-context-badge")
            }

            ForEach(Array(session.steps.enumerated()), id: \.element.id) { stepIndex, step in
                if stepIndex > 0 {
                    Text("|")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }

                stepPills(stepIndex: stepIndex, step: step)
            }

            if session.isPickingNextPipeCommand {
                Text("|")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.spitiAccent)
                    .accessibilityLabel("Piping to next command")
                    .accessibilityIdentifier("launcher-composition-pipe-active")
            } else if canPipe {
                Button(action: onBeginPipe) {
                    Text("+ |")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color(uiColor: .secondarySystemFill))
                        )
                }
                .buttonStyle(.plain)
                .help("Pipe output to next command (|)")
                .accessibilityLabel("Pipe to next command")
                .accessibilityIdentifier("launcher-composition-pipe-button")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launcher-composition-header")
    }

    @ViewBuilder
    private func stepPills(stepIndex: Int, step: CommandBindingStep) -> some View {
        let isActiveStep = (stepIndex == session.activeStepIndex) && !session.isPickingNextPipeCommand
        let activeParamID: String? = {
            guard isActiveStep, case .parameterValue(let id, _) = session.mode else { return nil }
            return id
        }()
        Text(step.title)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(isActiveStep ? .primary : .secondary)

        ForEach(step.parameters) { param in
            let isActive = activeParamID == param.id
            if param.kind == .text && isActive {
                EmptyView()
            } else if let binding = step.arguments[param.id] {
                let label: String = {
                    switch binding {
                    case .literal(let v):
                        return commandCatalog.displayArgument(
                            for: step.commandID,
                            parameter: param,
                            parameterID: param.id,
                            value: v,
                            boundArguments: step.literalArguments
                        )
                    case .output(let srcIdx, let field):
                        return PipelineUpstreamField.bindingLabel(
                            stepIndex: srcIdx, fieldID: field, in: session.upstreamFields(before: stepIndex)
                        )
                    }
                }()
                Button {
                    onFocusSlot(stepIndex, param.id)
                } label: {
                    Text(label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle)
                .controlSize(.small)
                .accessibilityIdentifier("launcher-composition-pill-\(param.id)")
            } else if isActive {
                Text(param.placeholder)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.spitiAccent)
                    .accessibilityIdentifier("launcher-composition-pill-active-\(param.id)")
            } else if !param.isOptional {
                Text(param.placeholder)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                            .foregroundStyle(Color(uiColor: .separator))
                    )
            }
        }
        let upstream = session.upstreamFields(before: stepIndex)
        let outputs = { (parameter: CommandParameter) in
            upstream.filter { $0.field.semanticType == parameter.semanticType }
        }
        let menuSlots = step.parameters.filter { parameter in
            !outputs(parameter).isEmpty || (parameter.isOptional && step.arguments[parameter.id] == nil
                && activeParamID != parameter.id)
        }
        if !menuSlots.isEmpty {
            Menu {
                ForEach(menuSlots) { parameter in
                    let fields = outputs(parameter)
                    if fields.isEmpty {
                        Button(parameter.placeholder) { onFocusSlot(stepIndex, parameter.id) }
                    } else {
                        Menu(parameter.placeholder) {
                            Button("Enter Value") { onFocusSlot(stepIndex, parameter.id) }
                            PipelineOutputBindingActions(fields: fields) { binding in
                                onBindOutput(stepIndex, parameter.id, binding)
                            }
                        }
                    }
                }
            } label: {
                Label("Arguments", systemImage: "slider.horizontal.3")
                    .labelStyle(.iconOnly)
            }
            .accessibilityIdentifier("launcher-composition-options-\(stepIndex)")
        }
    }
}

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
/// Plain Return (and ⌘Return) submits immediately; Tab commits without executing (ready for `|`);
/// Shift+Return inserts a newline; Backspace when empty pops back; Esc dismisses.
struct CompositionPromptTextView: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusToken: Int
    let onSubmit: (NavigationModifiers?) -> Void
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

        func textViewDidChange(_ textView: UITextView) {
            let next = textView.text ?? ""
            if let promptView = textView as? PromptUITextView { promptView.placeholderLabel.isHidden = !next.isEmpty }
            if parent.text != next { parent.text = next }
        }

        func submit(_ modifiers: NavigationModifiers? = nil) { parent.onSubmit(modifiers) }
        func commitWithoutExecuting() { parent.onCommitWithoutExecuting() }
        func backspaceWhenEmpty() { parent.onBackspaceWhenEmpty() }
        func cancel() { parent.onCancel() }
        func launcherCommand(_ commandID: String) { parent.onLauncherCommand(commandID) }
    }

    final class PromptUITextView: UITextView {
        weak var handlers: Coordinator?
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
                    if mods.contains(.command) { handlers?.submit(NavigationModifiers(uiKeyModifierFlags: mods)); return }
                    if mods.contains(.shift) || mods.contains(.alternate) { super.pressesBegan(presses, with: event); return }
                    handlers?.submit(nil)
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
                UIKeyCommand(input: "\r", modifierFlags: [.command], action: #selector(handleModifierSubmit(_:))),
                UIKeyCommand(input: "\r", modifierFlags: [.command, .alternate], action: #selector(handleModifierSubmit(_:))),
                UIKeyCommand(input: "\r", modifierFlags: [.command, .shift], action: #selector(handleModifierSubmit(_:))),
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

        @objc private func handleModifierSubmit(_ command: UIKeyCommand) {
            handlers?.submit(NavigationModifiers(uiKeyModifierFlags: command.modifierFlags))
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
