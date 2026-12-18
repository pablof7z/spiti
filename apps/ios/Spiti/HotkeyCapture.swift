import SwiftUI
import UIKit

enum HotkeyCaptureResult: Equatable, Sendable {
    case captured(HotkeyBinding)
    case clear
    case cancel
    case missingModifier
}

/// Shared conflict model used by both `HotkeysSettingsView` and `LauncherView`.
struct HotkeyConflictPrompt: Identifiable, Equatable, Sendable {
    let id = UUID()
    let target: CommandTarget
    let targetTitle: String
    let binding: HotkeyBinding
    let conflict: KeymapConflict

    var message: String {
        switch conflict {
        case .target(_, let existingTitle):
            return "\(binding.displayString) is currently assigned to \(existingTitle). Replacing it will clear the shortcut from \(existingTitle)."
        case .launcherReserved(let reservedTitle):
            return "\(binding.displayString) is reserved by \(reservedTitle) while the Launcher is open."
        }
    }
}

/// Shared UIKit key-capture responder used by both `HotkeysSettingsView` and `LauncherView`.
/// Captures hardware keyboard chords cleanly while suspending menu shortcuts via `KeymapStore.isRecording`,
/// and claims `Esc` (`UIKeyCommand.inputEscape` + `cancelOperation(_:)`) so cancelling recording never
/// dismisses a hosting sheet or `FloatingPaletteOverlay`.
struct HotkeyCaptureView: UIViewRepresentable {
    let isActive: Bool
    let onCapture: (HotkeyCaptureResult) -> Void
    let onResign: () -> Void

    func makeUIView(context: Context) -> CaptureResponderView {
        let view = CaptureResponderView()
        view.onCapture = onCapture
        view.onResign = onResign
        return view
    }

    func updateUIView(_ uiView: CaptureResponderView, context: Context) {
        uiView.onCapture = onCapture
        uiView.onResign = onResign
        if isActive, uiView.window != nil, !uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.becomeFirstResponder()
            }
        } else if !isActive, uiView.isFirstResponder {
            uiView.resignFirstResponder()
        }
    }

    final class CaptureResponderView: UIView {
        var onCapture: ((HotkeyCaptureResult) -> Void)?
        var onResign: (() -> Void)?

        override var canBecomeFirstResponder: Bool { true }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                DispatchQueue.main.async { [weak self] in
                    self?.becomeFirstResponder()
                }
            }
        }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned {
                onResign?()
            }
            return resigned
        }

        override var keyCommands: [UIKeyCommand]? {
            let esc = UIKeyCommand(
                input: UIKeyCommand.inputEscape,
                modifierFlags: [],
                action: #selector(handleEscapeCommand)
            )
            esc.wantsPriorityOverSystemBehavior = true
            return [esc]
        }

        @objc private func handleEscapeCommand() {
            onCapture?(.cancel)
        }

        #if targetEnvironment(macCatalyst)
        @objc func cancelOperation(_ sender: Any?) {
            onCapture?(.cancel)
        }
        #endif

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            for press in presses {
                guard let key = press.key else { continue }
                let modifiers = HotkeyModifiers(uiFlags: key.modifierFlags)

                if key.keyCode == .keyboardEscape {
                    onCapture?(.cancel)
                    return
                }

                if (key.keyCode == .keyboardDeleteOrBackspace || key.keyCode == .keyboardDeleteForward) && modifiers.isEmpty {
                    onCapture?(.clear)
                    return
                }

                guard let hotkeyKey = HotkeyKey.from(uiKey: key) else {
                    // Ignore bare modifier keys while the user is holding them down.
                    continue
                }

                let candidate = HotkeyBinding(key: hotkeyKey, modifiers: modifiers)
                if candidate.isValidForAssignment {
                    onCapture?(.captured(candidate))
                } else {
                    onCapture?(.missingModifier)
                }
                return
            }
            super.pressesBegan(presses, with: event)
        }
    }
}
