import SpitiExtensionPoints
import SpitiMarkdown
import SwiftUI
import SpitiCore

@MainActor
@Observable
final class MountedPluginEditor {
    private(set) var registrationID = UUID()
    var origin: EditorOrigin { EditorOrigin(registrationID: registrationID) }
    func retire() {
        registrationID = UUID()
        latest = nil
        selectedSource = nil
        selectedBodyOffset = nil
    }
    let overlayDismiss = EditorOverlayDismissTracker()
    @ObservationIgnored var latest: SpitiExtensionPoints.EditorSelection?
    @ObservationIgnored var selectedSource: String?
    @ObservationIgnored var selectedBodyOffset: Int?
    @ObservationIgnored var bodyOffset: Int = 0
    @ObservationIgnored var logicalPath: String = ""
}


extension SegmentedNoteEditor {
    func setPluginToolbarMode(_ nextMode: ScopedID?, logicalNotePath: String) {
        let effectiveNext = isDraft ? nil : nextMode
        let previous = toolbarModeState.activeMode
        if previous == effectiveNext {
            if effectiveNext != nil {
                toolbarModeState.revision &+= 1
            }
            return
        }
        toolbarModeState.activeMode = effectiveNext
        toolbarModeState.revision &+= 1
        if effectiveNext == nil {
            toolbarModeState.hasSelection = false
        } else {
            toolbarModeState.hasSelection = (pluginSelectionBox.latest?.isCollapsed == false)
        }
        session.setKeyboardEditingToolbarSuppressed(effectiveNext != nil)
        if let previous {
            store.pluginHost.notifyEditorToolbarModeDismissed(previous, logicalPath: logicalNotePath)
        }
    }

    func certifiedPlacements<Item>(
        _ items: [Item],
        basis: KeyPath<Item, EditorSourceBasis?>
    ) -> [Item] {
        let displayed = session.canUsePluginSelectionOffsets ? path.flatMap { store.markdown[$0] } : nil
        var results: [EditorSourceBasis: Bool] = [:]
        return items.filter { item in
            guard let source = item[keyPath: basis] else { return true }
            if let matches = results[source] { return matches }
            let matches = displayed.map { markdown in
                markdown.utf16.elementsEqual(source.markdown.utf16)
                    && NoteDocument(markdown).body.utf16.elementsEqual(session.persistedBody.utf16)
            } ?? false
            results[source] = matches
            return matches
        }
    }

    func syncPluginPlacements(for logicalPath: String, offset: Int) {
        let blocks = isDraft ? [] : store.pluginHost.anchoredBlocks(for: logicalPath)
        session.syncAnchoredBlocks(
            certifiedPlacements(blocks, basis: \.block.sourceBasis),
            bodySourceOffsetUTF16: offset
        )
    }

    func registerPluginEditorHandlers(logicalNotePath: String, isActivePane: Bool, proxy: ScrollViewProxy) {
        let selectionBox = pluginSelectionBox; let currentSession = session; let modeState = toolbarModeState
        selectionBox.logicalPath = logicalNotePath; selectionBox.bodyOffset = bodySourceOffsetUTF16
        store.pluginHost.registerEditorPane(
            id: selectionBox.registrationID,
            binding: SpitiExtensionHost.EditorPaneBinding(
                sceneID: ActiveSceneTracker.registrationID(for: workspaceWindowSceneID),
                paneID: workspacePaneID,
                logicalPath: logicalNotePath, isActivePane: isActivePane,
                canUseSourceOffsets: { currentSession.canUsePluginSelectionOffsets },
                canFocusDecoration: { key in
                    let decorations = store.pluginHost.editorDecorations(for: logicalNotePath)
                    return certifiedPlacements(decorations, basis: \.sourceBasis).contains {
                        $0.moduleID == key.moduleID && $0.id == key.id
                    }
                },
                selectionProvider: {
                    guard let source = selectionBox.selectedSource,
                          source.utf16.elementsEqual(currentSession.persistedBody.utf16),
                          selectionBox.selectedBodyOffset == selectionBox.bodyOffset else { return nil }
                    return selectionBox.latest
                },
                toolbarModeProvider: { modeState.activeMode },
                handleCommand: { command in
                    switch command {
                    case .scrollToSourceRange(let fullRange, let pulseHighlight):
                        let targetBodyOffset = max(0, fullRange.lowerBound - selectionBox.bodyOffset)
                        for block in currentSession.parsed.blocks {
                            guard case .prose(let blockID, _) = block, let span = currentSession.sourceRange(for: blockID),
                                  targetBodyOffset >= span.location && targetBodyOffset <= NSMaxRange(span) else { continue }
                            let localStart = max(0, targetBodyOffset - span.location)
                            let localEnd = max(localStart, min(span.length, (fullRange.upperBound - selectionBox.bodyOffset) - span.location))
                            let mapped = currentSession.proseSliceLayout(for: blockID)
                                .sliceSelection(forWholeBlockRange: NSRange(location: localStart, length: localEnd - localStart))
                            let sliceID = ProseSliceID(blockID: blockID, sliceIndex: mapped.sliceIndex)
                            proxy.scrollTo(EditorDisplayItemID.proseSlice(sliceID), anchor: .center)
                            if pulseHighlight {
                                currentSession.focusProseSlice(sliceID, selection: mapped.localRange)
                            }
                            return true
                        }
                        return false
                    case .focusDecoration(let scopedID):
                        selectionBox.overlayDismiss.fireIfNeeded(); focusPluginAnnotation(.decoration(scopedID)); return true
                    case .focusAnchoredBlock(let scopedID):
                        let blocks = store.pluginHost.anchoredBlocks(for: logicalNotePath)
                        guard certifiedPlacements(blocks, basis: \.block.sourceBasis).contains(where: {
                            $0.id == scopedID
                        }) else { return false }
                        selectionBox.overlayDismiss.fireIfNeeded()
                        let focused = currentSession.focusAnchoredBlock(scopedID)
                        if focused {
                            proxy.scrollTo(EditorDisplayItemID.virtualPluginBlock(scopedID), anchor: .center)
                        }
                        return focused
                    case .presentOverlay(let overlay, let onDismiss):
                        guard allowsEditing, !isDraft else { return false }
                        selectionBox.overlayDismiss.track(invocationID: overlay.invocationID, onDismiss: onDismiss)
                        focusPluginAnnotation(.overlay(overlay)); return true
                    case .setToolbarMode(let mode):
                        setPluginToolbarMode(mode, logicalNotePath: logicalNotePath); return true
                    case .invalidateToolbar:
                        if modeState.activeMode != nil { modeState.revision &+= 1 }; return true
                    }
                }
            )
        )
    }
}
