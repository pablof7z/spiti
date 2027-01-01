import Foundation
import SpitiExtensionPoints
import SwiftUI
import SpitiCore

/// Unified identity for interactive plugin blocks (Markdown-backed fenced blocks and
/// non-destructive UTF-16 anchored virtual blocks).
enum PluginBlockTarget: Equatable, Hashable {
    case fenced(UUID)
    case virtual(ScopedID)
}

/// Stable per-block callback box so `FencedBlockActions` / `BlockFocusActions`
/// never change identity across prose keystrokes.
@MainActor
final class PluginBlockCallbackBox {
    var onUpdateSource: ((String, String?) -> Void)?
    var onClaimFocus: (() -> Void)?
    var onReleaseFocus: (() -> Void)?
    var onReveal: ((UnitPoint) -> Void)?
    var onExitFocus: ((BlockVerticalDirection) -> Void)?
    var onRequestBlockSelection: (() -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?

    lazy var focusActions: BlockFocusActions = BlockFocusActions(
        claimFocus: { [weak self] in
            self?.onClaimFocus?()
        },
        releaseFocus: { [weak self] in
            self?.onReleaseFocus?()
        },
        exitFocus: { [weak self] direction in
            self?.onExitFocus?(direction)
        },
        requestBlockSelection: { [weak self] in
            self?.onRequestBlockSelection?()
        },
        reveal: { [weak self] anchor in
            self?.onReveal?(anchor)
        }
    )

    lazy var fencedActions: FencedBlockActions = FencedBlockActions(
        updateSource: { [weak self] newSource in
            self?.onUpdateSource?(newSource, nil)
        },
        requestFocus: { [weak self] in
            self?.onClaimFocus?()
        },
        exitFocus: { [weak self] in
            self?.onReleaseFocus?()
        }
    )
}

@MainActor
final class PluginBlockBoxRegistry {
    private var boxes: [PluginBlockTarget: PluginBlockCallbackBox] = [:]

    func box(for target: PluginBlockTarget) -> PluginBlockCallbackBox {
        if let existing = boxes[target] {
            return existing
        }
        let created = PluginBlockCallbackBox()
        boxes[target] = created
        return created
    }

    func prune(keeping activeTargets: Set<PluginBlockTarget>) {
        boxes = boxes.filter { activeTargets.contains($0.key) }
    }
}

enum PluginBlockShellInput: Equatable {
    case fenced(FencedBlockInput)
    case anchored(pluginID: String, input: AnchoredBlockInput)

    var isSelected: Bool {
        switch self {
        case .fenced(let input): return input.isSelected
        case .anchored(_, let input): return input.isSelected
        }
    }

    var allowsEditing: Bool {
        switch self {
        case .fenced(let input): return input.allowsEditing
        case .anchored(_, let input): return input.allowsEditing
        }
    }
}

/// Equatable host shell around a plugin-provided block view (both fenced and anchored virtual).
/// Insulates plugin blocks from unrelated prose keystrokes, draws the native node-selection
/// ring when selected, and provides automatic host Up/Down/Escape/Cmd+Z safety for SwiftUI focusable controls.
struct PluginBlockShell: View, Equatable {
    let input: PluginBlockShellInput
    let hostRevision: Int
    let callbackBox: PluginBlockCallbackBox
    let pluginHost: SpitiExtensionHost

    static func == (lhs: PluginBlockShell, rhs: PluginBlockShell) -> Bool {
        lhs.input == rhs.input
            && lhs.hostRevision == rhs.hostRevision
            && ObjectIdentifier(lhs.pluginHost) == ObjectIdentifier(rhs.pluginHost)
    }

    private func makePluginView() -> AnyView? {
        switch input {
        case .fenced(let blockInput):
            return pluginHost.makeBlockView(input: blockInput, actions: callbackBox.fencedActions)
        case .anchored(let moduleID, let anchoredInput):
            return pluginHost.makeAnchoredBlockView(
                moduleID: moduleID,
                input: anchoredInput,
                actions: callbackBox.focusActions
            )
        }
    }

    var body: some View {
        if let pluginView = makePluginView() {
            pluginView
                .padding(.vertical, 6)
                .overlay {
                    if input.isSelected {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.primary.opacity(0.65), lineWidth: 2.5)
                            .allowsHitTesting(false)
                    }
                }
                .onKeyPress(keys: [.upArrow, .downArrow, .escape]) { press in
                    guard input.allowsEditing else { return .ignored }
                    let modifiers = press.modifiers.intersection([.command, .control, .option, .shift])
                    guard modifiers.isEmpty else { return .ignored }
                    switch press.key {
                    case .upArrow:
                        callbackBox.onExitFocus?(.up)
                        return .handled
                    case .downArrow:
                        callbackBox.onExitFocus?(.down)
                        return .handled
                    case .escape:
                        callbackBox.onRequestBlockSelection?()
                        return .handled
                    default:
                        return .ignored
                    }
                }
                .onKeyPress(characters: CharacterSet(charactersIn: "zZ")) { press in
                    guard input.allowsEditing else { return .ignored }
                    let mods = press.modifiers.intersection([.command, .control, .option, .shift])
                    if mods == [.command] {
                        callbackBox.onUndo?()
                        return .handled
                    }
                    if mods == [.command, .shift] {
                        callbackBox.onRedo?()
                        return .handled
                    }
                    return .ignored
                }
        }
    }
}
