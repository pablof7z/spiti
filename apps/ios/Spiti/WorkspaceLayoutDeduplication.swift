import Foundation

extension WorkspaceLayoutController {
    func openPaneIDs() -> Set<UUID> {
        if isSingleTabSinglePane && activeSelection == .empty {
            return []
        }
        return Set(tabs.flatMap { $0.root.allLeaves.map(\.id) })
    }

    func deduplicatingID(in pane: WorkspacePaneState) -> WorkspacePaneState {
        guard openPaneIDs().contains(pane.id) else { return pane }
        return WorkspacePaneState(
            id: UUID(),
            selection: pane.selection,
            webTitle: pane.webTitle,
            detailNavPath: pane.detailNavPath,
            history: pane.history,
            historyIndex: pane.historyIndex,
            pendingAutoFocusPath: pane.pendingAutoFocusPath,
            targetName: pane.targetName
        )
    }

    func deduplicatingIDs(in tab: WorkspaceTab) -> WorkspaceTab {
        let existingTabIDs: Set<UUID> = (isSingleTabSinglePane && activeSelection == .empty)
            ? []
            : Set(tabs.map(\.id))
        var existingPaneIDs = openPaneIDs()
        let resolvedTabID = existingTabIDs.contains(tab.id) ? UUID() : tab.id
        var resolvedActivePaneID = tab.activePaneID
        let resolvedRoot = tab.root.mappingLeaves { pane in
            guard existingPaneIDs.contains(pane.id) else {
                existingPaneIDs.insert(pane.id)
                return pane
            }
            let newID = UUID()
            existingPaneIDs.insert(newID)
            if resolvedActivePaneID == pane.id {
                resolvedActivePaneID = newID
            }
            return WorkspacePaneState(
                id: newID,
                selection: pane.selection,
                webTitle: pane.webTitle,
                detailNavPath: pane.detailNavPath,
                history: pane.history,
                historyIndex: pane.historyIndex,
                pendingAutoFocusPath: pane.pendingAutoFocusPath,
                targetName: pane.targetName
            )
        }
        return WorkspaceTab(id: resolvedTabID, root: resolvedRoot, activePaneID: resolvedActivePaneID)
    }
}
