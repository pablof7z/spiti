import SpitiExtensionPoints
import SpitiDesignSystem
import SwiftUI
import UIKit
import SpitiCore

/// Native `UITextField` wrapper for the Omnibar search bar with keyboard navigation,
/// caret-boundary-gated `→`/`←` spatial drill-down, `Tab` completion, and launcher-scoped hotkeys.
struct QuickOpenTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    @Binding var isFocused: Bool
    var querySelection: LauncherQuerySelection = .end
    var selectionToken: UUID = UUID()
    var isCommandSessionActive: Bool = false
    var isVisuallyHidden: Bool = false
    var accessibilityIdentifier: String = "launcher-input"
    var accessibilityLabel: String = "Search notes, commands, or actions"
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    var onTab: (() -> Void)? = nil
    var onShiftTab: (() -> Void)? = nil
    var onMoveRightAtEnd: (() -> Void)? = nil
    var onMoveLeftAtStart: (() -> Void)? = nil
    var onBackspaceWhenEmpty: (() -> Void)? = nil
    var onSpaceWhenEmpty: (() -> Bool)? = nil
    var onPipe: (() -> Bool)? = nil
    let onSubmit: () -> Void
    var onCommandSubmit: (() -> Void)? = nil
    var onShiftSubmit: (() -> Void)? = nil
    var onDispositionSubmit: ((DispositionKind) -> Void)? = nil
    var onLauncherCommand: ((String) -> Void)? = nil
    var onSelectTab: ((LauncherTab) -> Void)? = nil
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> KeyCommandTextField {
        let field = KeyCommandTextField()
        field.delegate = context.coordinator
        field.setGuidancePlaceholder(placeholder)
        field.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 16))
        field.adjustsFontForContentSizeCategory = true
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.returnKeyType = .go
        field.borderStyle = .none
        field.backgroundColor = .clear
        field.textColor = .label
        field.accessibilityIdentifier = accessibilityIdentifier
        field.accessibilityLabel = accessibilityLabel
        field.addTarget(context.coordinator, action: #selector(Coordinator.textDidChange(_:)), for: .editingChanged)
        field.handlers = context.coordinator
        return field
    }

    func updateUIView(_ uiView: KeyCommandTextField, context: Context) {
        context.coordinator.parent = self
        if uiView.attributedPlaceholder?.string != placeholder {
            uiView.setGuidancePlaceholder(placeholder)
        }
        let textChanged = uiView.text != text
        if textChanged {
            uiView.text = text
        }
        let targetTint: UIColor? = isVisuallyHidden ? .clear : nil
        if uiView.tintColor != targetTint {
            uiView.tintColor = targetTint
        }

        if isFocused, uiView.window != nil, !uiView.isInDismissingViewController, !uiView.isFirstResponder {
            if uiView.becomeFirstResponder() {
                if context.coordinator.lastAppliedSelectionToken != selectionToken {
                    context.coordinator.lastAppliedSelectionToken = selectionToken
                    Self.applySelection(querySelection, to: uiView)
                }
            } else {
                DispatchQueue.main.async {
                    guard self.isFocused, uiView.window != nil, !uiView.isInDismissingViewController else { return }
                    if !uiView.isFirstResponder {
                        uiView.becomeFirstResponder()
                    }
                    if context.coordinator.lastAppliedSelectionToken != self.selectionToken {
                        context.coordinator.lastAppliedSelectionToken = self.selectionToken
                        Self.applySelection(self.querySelection, to: uiView)
                    }
                }
            }
        } else if !isFocused, uiView.isFirstResponder {
            uiView.resignFirstResponder()
        } else if uiView.isFirstResponder {
            if context.coordinator.lastAppliedSelectionToken != selectionToken {
                context.coordinator.lastAppliedSelectionToken = selectionToken
                Self.applySelection(querySelection, to: uiView)
            } else if textChanged {
                Self.applySelection(.end, to: uiView)
            }
        }
    }

    static func applySelection(_ selection: LauncherQuerySelection, to field: UITextField) {
        switch selection {
        case .end:
            let end = field.endOfDocument
            field.selectedTextRange = field.textRange(from: end, to: end)
        case .selectAll:
            field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: KeyCommandTextField, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.intrinsicContentSize.width
        let intrinsicHeight = uiView.sizeThatFits(CGSize(width: max(width, 1), height: .greatestFiniteMagnitude)).height
        let height = max(30, ceil(intrinsicHeight))
        return CGSize(width: width, height: height)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: QuickOpenTextField
        var lastAppliedSelectionToken: UUID?

        init(_ parent: QuickOpenTextField) {
            self.parent = parent
        }

        @objc func textDidChange(_ sender: UITextField) {
            let updated = sender.text ?? ""
            if parent.text != updated {
                parent.text = updated
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.onSubmit()
            return false
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            guard parent.isFocused,
                  let keyField = textField as? KeyCommandTextField,
                  keyField.window != nil,
                  !keyField.isInDismissingViewController else {
                return
            }
            DispatchQueue.main.async { [weak self, weak keyField] in
                guard let self,
                      let keyField,
                      self.parent.isFocused,
                      keyField.window != nil,
                      !keyField.isInDismissingViewController,
                      !keyField.isFirstResponder else {
                    return
                }
                keyField.becomeFirstResponder()
            }
        }

        func textField(
            _ textField: UITextField,
            shouldChangeCharactersIn range: NSRange,
            replacementString string: String
        ) -> Bool {
            if string == "|", textField.markedTextRange == nil, parent.onPipe?() == true {
                return false
            }
            if string == " ",
               textField.markedTextRange == nil,
               (textField.text ?? "").isEmpty,
               parent.onSpaceWhenEmpty?() == true {
                return false
            }
            return true
        }

        func moveUp() { parent.onMoveUp() }
        func moveDown() { parent.onMoveDown() }
        func tabComplete() { parent.onTab?() }
        func shiftTab() { parent.onShiftTab?() }
        func moveRightAtEnd() { parent.onMoveRightAtEnd?() }
        func moveLeftAtStart() { parent.onMoveLeftAtStart?() }
        func backspaceWhenEmpty() { parent.onBackspaceWhenEmpty?() }
        func commandSubmit() { parent.onCommandSubmit?() }
        func shiftSubmit() { parent.onShiftSubmit?() }
        func dispositionSubmit(_ disposition: DispositionKind) { parent.onDispositionSubmit?(disposition) }
        func launcherCommand(_ commandID: String) { parent.onLauncherCommand?(commandID) }
        func selectTab(_ tab: LauncherTab) { parent.onSelectTab?(tab) }
        func cancel() { parent.onCancel() }
    }

    final class KeyCommandTextField: UITextField {
        weak var handlers: Coordinator?

        func setGuidancePlaceholder(_ text: String) {
            attributedPlaceholder = NSAttributedString(
                string: text,
                attributes: [.foregroundColor: UIColor.secondaryLabel]
            )
        }

        var isInDismissingViewController: Bool {
            var responder: UIResponder? = next
            while let current = responder {
                if let vc = current as? UIViewController, vc.isBeingDismissed {
                    return true
                }
                responder = current.next
            }
            return false
        }

        private var caretBounds: (length: Int, start: Int, end: Int) {
            let length = offset(from: beginningOfDocument, to: endOfDocument)
            guard let range = selectedTextRange else { return (length, length, length) }
            let start = offset(from: beginningOfDocument, to: range.start)
            let end = offset(from: beginningOfDocument, to: range.end)
            return (length, start, end)
        }

        private var isCaretAtEnd: Bool {
            let b = caretBounds
            return LauncherCaretBoundary.canDrillIn(textLength: b.length, selectionStart: b.start, selectionEnd: b.end)
        }

        private var isCaretAtStart: Bool {
            let b = caretBounds
            return LauncherCaretBoundary.canDrillOut(textLength: b.length, selectionStart: b.start, selectionEnd: b.end)
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if markedTextRange == nil,
               presses.contains(where: { press in
                   guard let key = press.key, key.keyCode == .keyboardEscape else { return false }
                   return key.modifierFlags.subtracting(.shift).isEmpty
               }) {
                handlers?.cancel()
                return
            }
            if markedTextRange == nil,
               handlers?.parent.isCommandSessionActive == true,
               handlers?.parent.onCommandSubmit != nil,
               presses.contains(where: { press in
                   guard let key = press.key,
                         key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter else { return false }
                   return key.modifierFlags.contains(.command)
               }) {
                handlers?.commandSubmit()
                return
            }
            if markedTextRange == nil {
                for press in presses {
                    guard let key = press.key,
                          key.modifierFlags.subtracting(.numericPad).isEmpty else { continue }
                    if key.keyCode == .keyboardRightArrow,
                       handlers?.parent.onMoveRightAtEnd != nil,
                       isCaretAtEnd {
                        handlers?.moveRightAtEnd()
                        return
                    }
                    if key.keyCode == .keyboardLeftArrow,
                       handlers?.parent.onMoveLeftAtStart != nil,
                       isCaretAtStart {
                        handlers?.moveLeftAtStart()
                        return
                    }
                }
            }
            if markedTextRange == nil, handlers?.parent.onLauncherCommand != nil {
                let scopedBindings = MainActor.assumeIsolated { KeymapStore.shared.activeLauncherScopedBindings() }
                let byBinding = Dictionary(scopedBindings.map { ($0.binding, $0.commandID) }, uniquingKeysWith: { first, _ in first })
                for press in presses {
                    guard let key = press.key,
                          let pressedKey = HotkeyKey.from(uiKey: key) else { continue }
                    let candidate = HotkeyBinding(key: pressedKey, modifiers: HotkeyModifiers(uiFlags: key.modifierFlags))
                    if let commandID = byBinding[candidate] {
                        handlers?.launcherCommand(commandID)
                        return
                    }
                }
            }
            super.pressesBegan(presses, with: event)
        }

        override func deleteBackward() {
            if (text ?? "").isEmpty {
                handlers?.backspaceWhenEmpty()
                return
            }
            super.deleteBackward()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, !isInDismissingViewController, let handlers, handlers.parent.isFocused else { return }
            let applyPendingSelection: () -> Void = { [weak self] in
                guard let self, let handlers = self.handlers else { return }
                if handlers.lastAppliedSelectionToken != handlers.parent.selectionToken {
                    handlers.lastAppliedSelectionToken = handlers.parent.selectionToken
                    QuickOpenTextField.applySelection(handlers.parent.querySelection, to: self)
                }
            }
            if becomeFirstResponder() {
                applyPendingSelection()
            } else {
                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          self.window != nil,
                          !self.isInDismissingViewController,
                          self.handlers?.parent.isFocused == true else { return }
                    if !self.isFirstResponder {
                        self.becomeFirstResponder()
                    }
                    applyPendingSelection()
                }
            }
        }

        override var keyCommands: [UIKeyCommand]? {
            let up = UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(handleMoveUp))
            let down = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(handleMoveDown))
            let shiftUp = UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: .shift, action: #selector(handleMoveUp))
            let shiftDown = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: .shift, action: #selector(handleMoveDown))
            let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(handleTab))
            let shiftTab = UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(handleShiftTab))
            let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleCancel))
            let shiftEsc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: .shift, action: #selector(handleCancel))

            var commands = [up, down, shiftUp, shiftDown, esc, shiftEsc]
            if handlers?.parent.onTab != nil {
                commands.append(tab)
            }
            if handlers?.parent.onShiftTab != nil {
                commands.append(shiftTab)
            }
            let inCommandSession = handlers?.parent.isCommandSessionActive == true
            if inCommandSession, handlers?.parent.onCommandSubmit != nil {
                commands.append(UIKeyCommand(
                    input: "\r",
                    modifierFlags: [.command],
                    action: #selector(handleCommandSubmit)
                ))
            }

            // Single declarative table for launcher-reserved navigation keys
            let modifierMap = MainActor.assumeIsolated { KeymapStore.shared.navigationModifiers }
            for reserved in LauncherReservedKeys.entries(isMac: DevicePlatform.isMac, modifierMap: modifierMap) {
                switch reserved.action {
                case .selectTab(.pinned):
                    if handlers?.parent.onSelectTab != nil {
                        commands.append(UIKeyCommand(
                            input: reserved.binding.key.uiKeyCommandInput,
                            modifierFlags: reserved.binding.modifiers.uiKeyModifierFlags,
                            action: #selector(handleSelectTab1)
                        ))
                    }
                case .selectTab(.recent):
                    if handlers?.parent.onSelectTab != nil {
                        commands.append(UIKeyCommand(
                            input: reserved.binding.key.uiKeyCommandInput,
                            modifierFlags: reserved.binding.modifiers.uiKeyModifierFlags,
                            action: #selector(handleSelectTab2)
                        ))
                    }
                case .selectTab(.commands):
                    if handlers?.parent.onSelectTab != nil {
                        commands.append(UIKeyCommand(
                            input: reserved.binding.key.uiKeyCommandInput,
                            modifierFlags: reserved.binding.modifiers.uiKeyModifierFlags,
                            action: #selector(handleSelectTab3)
                        ))
                    }
                case .selectTab(.paths):
                    if handlers?.parent.onSelectTab != nil {
                        commands.append(UIKeyCommand(
                            input: reserved.binding.key.uiKeyCommandInput,
                            modifierFlags: reserved.binding.modifiers.uiKeyModifierFlags,
                            action: #selector(handleSelectTab4)
                        ))
                    }
                case .moveUp:
                    commands.append(UIKeyCommand(
                        input: reserved.binding.key.uiKeyCommandInput,
                        modifierFlags: reserved.binding.modifiers.uiKeyModifierFlags,
                        action: #selector(handleMoveUp)
                    ))
                case .moveDown:
                    commands.append(UIKeyCommand(
                        input: reserved.binding.key.uiKeyCommandInput,
                        modifierFlags: reserved.binding.modifiers.uiKeyModifierFlags,
                        action: #selector(handleMoveDown)
                    ))
                case .shiftSubmit:
                    if handlers?.parent.onShiftSubmit != nil {
                        commands.append(UIKeyCommand(
                            input: reserved.binding.key.uiKeyCommandInput,
                            modifierFlags: reserved.binding.modifiers.uiKeyModifierFlags,
                            action: #selector(handleShiftReturn)
                        ))
                    }
                case .dispositionSubmit(let action):
                    guard !inCommandSession else { continue }
                    commands.append(UIKeyCommand(
                        title: "",
                        action: #selector(handleDispositionReturn(_:)),
                        input: reserved.binding.key.uiKeyCommandInput,
                        modifierFlags: reserved.binding.modifiers.uiKeyModifierFlags,
                        propertyList: action.rawValue
                    ))
                }
            }

            // Single dynamic table for all `.launcher`-scoped bindings from KeymapStore
            if handlers?.parent.onLauncherCommand != nil {
                let scopedBindings = MainActor.assumeIsolated { KeymapStore.shared.activeLauncherScopedBindings() }
                for (commandID, binding) in scopedBindings {
                    let cmd = UIKeyCommand(
                        title: "",
                        action: #selector(handleLauncherScopedCommand(_:)),
                        input: binding.key.uiKeyCommandInput,
                        modifierFlags: binding.modifiers.uiKeyModifierFlags,
                        propertyList: commandID
                    )
                    commands.append(cmd)
                }
            }

            for command in commands {
                command.wantsPriorityOverSystemBehavior = true
            }
            return commands
        }

        @objc private func handleMoveUp() { handlers?.moveUp() }
        @objc private func handleMoveDown() { handlers?.moveDown() }
        @objc private func handleTab() { handlers?.tabComplete() }
        @objc private func handleShiftTab() { handlers?.shiftTab() }
        @objc private func handleCommandSubmit() { handlers?.commandSubmit() }
        @objc private func handleShiftReturn() { handlers?.shiftSubmit() }
        @objc private func handleSelectTab1() { handlers?.selectTab(.pinned) }
        @objc private func handleSelectTab2() { handlers?.selectTab(.recent) }
        @objc private func handleSelectTab3() { handlers?.selectTab(.commands) }
        @objc private func handleSelectTab4() { handlers?.selectTab(.paths) }
        @objc private func handleDispositionReturn(_ command: UIKeyCommand) {
            guard let raw = command.propertyList as? String,
                  let disposition = DispositionKind(wireValue: raw) else { return }
            handlers?.dispositionSubmit(disposition)
        }
        @objc private func handleLauncherScopedCommand(_ command: UIKeyCommand) {
            guard let commandID = command.propertyList as? String else { return }
            handlers?.launcherCommand(commandID)
        }
        @objc private func handleCancel() { handlers?.cancel() }
        #if targetEnvironment(macCatalyst)
        @objc func cancelOperation(_ sender: Any?) {
            handleCancel()
        }
        #endif
    }
}
