import Combine
import SpitiExtensionPoints
import SwiftUI
import SpitiCore

/// Leaf view for a single anchored virtual plugin block.
/// Subscribes to `session.projectionController.virtualBlockContentDidChange` filtered to its
/// own `ScopedID` so `contentVersion`-only updates re-render ONLY this leaf without
/// bumping `session.projectionRevision` or waking unrelated editor blocks.
struct AnchoredVirtualPluginBlockRow: View {
    let initialBlock: ScopedAnchoredBlock
    let logicalNotePath: String
    let allowsEditing: Bool
    let hostRevision: Int
    let session: SegmentedEditorSession
    let pluginHost: SpitiExtensionHost
    let pluginBlockBoxRegistry: PluginBlockBoxRegistry
    let onFocusChange: (Bool) -> Void
    let reveal: (UnitPoint) -> Void

    @State private var currentBlock: ScopedAnchoredBlock

    init(
        initialBlock: ScopedAnchoredBlock,
        logicalNotePath: String,
        allowsEditing: Bool,
        hostRevision: Int,
        session: SegmentedEditorSession,
        pluginHost: SpitiExtensionHost,
        pluginBlockBoxRegistry: PluginBlockBoxRegistry,
        onFocusChange: @escaping (Bool) -> Void,
        reveal: @escaping (UnitPoint) -> Void
    ) {
        self.initialBlock = initialBlock
        self.logicalNotePath = logicalNotePath
        self.allowsEditing = allowsEditing
        self.hostRevision = hostRevision
        self.session = session
        self.pluginHost = pluginHost
        self.pluginBlockBoxRegistry = pluginBlockBoxRegistry
        self.onFocusChange = onFocusChange
        self.reveal = reveal
        let resolvedInitial = session.projectionController.liveAnchoredBlock(for: initialBlock.id) ?? initialBlock
        _currentBlock = State(initialValue: resolvedInitial)
    }

    var body: some View {
        let hostBlock = currentBlock
        let target = PluginBlockTarget.virtual(hostBlock.id)
        let box = pluginBlockBoxRegistry.box(for: target)
        let _ = {
            box.onUpdateSource = nil
            box.onClaimFocus = {
                session.claimPluginBlockFocus(target: target)
                onFocusChange(true)
            }
            box.onReleaseFocus = {
                session.releasePluginBlockFocus(target: target)
                if session.selection == nil {
                    onFocusChange(false)
                }
            }
            box.onReveal = reveal
            box.onExitFocus = { direction in
                session.exitPluginBlockFocus(target: target, direction: direction)
            }
            box.onRequestBlockSelection = {
                session.selectVirtualPluginBlock(hostBlock.id)
                onFocusChange(true)
            }
            box.onUndo = { session.undo() }
            box.onRedo = { session.redo() }
        }()
        let anchoredInput = AnchoredBlockInput(
            blockID: hostBlock.block.id,
            noteLogicalPath: logicalNotePath,
            utf16SourceRange: hostBlock.block.utf16SourceRange,
            contentVersion: hostBlock.block.contentVersion,
            isSelected: session.selectedVirtualPluginBlockID == hostBlock.id,
            isFocused: session.focusedPluginBlockTarget == target,
            allowsEditing: allowsEditing,
            focusRequest: session.pluginBlockFocusRequest(for: target)
        )
        PluginBlockShell(
            input: .anchored(pluginID: hostBlock.moduleID, input: anchoredInput),
            hostRevision: hostRevision,
            callbackBox: box,
            pluginHost: pluginHost
        )
        .equatable()
        .padding(.horizontal, 20)
        .onChange(of: initialBlock) { _, next in
            currentBlock = session.projectionController.liveAnchoredBlock(for: next.id) ?? next
        }
        .onReceive(session.projectionController.virtualBlockContentDidChange) { updated in
            guard updated.id == currentBlock.id else { return }
            currentBlock = updated
        }
    }
}
