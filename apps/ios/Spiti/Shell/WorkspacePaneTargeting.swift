import CoreGraphics
import Foundation
import SpitiExtensionPoints
import SpitiCore

/// Live pane/tab handle lookup, nested split sizing (width/height), and pending-pane rollback
/// for `Disposition.split(_, _)` and `workspace.open-uri`.
extension SplitNode {
    /// Returns the split ID, whether `paneID` sits in `.first` or `.second`, and the
    /// ancestor's effective length along `targetAxis` for the nearest enclosing split of `targetAxis`.
    func nearestSplitAncestor(
        forPaneID targetPaneID: UUID,
        axis targetAxis: SplitAxis,
        rootContainerSize: CGSize
    ) -> (splitID: UUID, isSecondChild: Bool, ancestorPixelLength: CGFloat)? {
        func walk(
            _ node: SplitNode,
            currentWidth: CGFloat,
            currentHeight: CGFloat,
            best: (UUID, Bool, CGFloat)?
        ) -> (UUID, Bool, CGFloat)? {
            switch node {
            case .leaf(let pane):
                return pane.id == targetPaneID ? best : nil
            case .split(let id, let axis, let ratio, let first, let second):
                let firstW: CGFloat
                let secondW: CGFloat
                let firstH: CGFloat
                let secondH: CGFloat
                if axis == .vertical {
                    (firstW, secondW) = Self.resolvedChildLengths(totalLength: currentWidth, ratio: ratio, minChildLength: Self.minPaneWidth)
                    (firstH, secondH) = (currentHeight, currentHeight)
                } else {
                    (firstW, secondW) = (currentWidth, currentWidth)
                    (firstH, secondH) = Self.resolvedChildLengths(totalLength: currentHeight, ratio: ratio, minChildLength: Self.minPaneHeight)
                }
                let axisLength = targetAxis == .vertical ? currentWidth : currentHeight
                let nextBestFirst: (UUID, Bool, CGFloat)? = axis == targetAxis ? (id, false, axisLength) : best
                if let found = walk(first, currentWidth: firstW, currentHeight: firstH, best: nextBestFirst) {
                    return found
                }
                let nextBestSecond: (UUID, Bool, CGFloat)? = axis == targetAxis ? (id, true, axisLength) : best
                return walk(second, currentWidth: secondW, currentHeight: secondH, best: nextBestSecond)
            }
        }
        return walk(self, currentWidth: rootContainerSize.width, currentHeight: rootContainerSize.height, best: nil)
    }

    /// Computes the clamped split ratio (`0.15...0.85`) for a split so that the target child
    /// achieves `size` relative to its nearest same-axis ancestor's actual pixel length.
    static func clampedSplitRatio(
        size: SplitPaneSize,
        ancestorPixelLength: CGFloat,
        isSecondChild: Bool
    ) -> CGFloat {
        let desiredFraction: CGFloat
        switch size {
        case .fraction(let f):
            desiredFraction = CGFloat(f)
        case .pixels(let px):
            let usableLength = ancestorPixelLength - Self.dividerThickness
            if usableLength > 0 {
                desiredFraction = CGFloat(px) / usableLength
            } else {
                desiredFraction = 0.4
            }
        }
        let firstChildRatio = isSecondChild ? (1.0 - desiredFraction) : desiredFraction
        return CGFloat(SplitNode.clampedRatio(Double(firstChildRatio)))
    }
}

extension LauncherLiveTargetsSnapshot {
    @MainActor
    static func capture(
        from controller: WorkspaceLayoutController,
        store: WorkspaceStore
    ) -> LauncherLiveTargetsSnapshot {
        let tabs = controller.tabs
        let hasMultipleTabs = tabs.count > 1
        var entries: [Entry] = []

        if hasMultipleTabs {
            for (tabIndex, tab) in tabs.enumerated() {
                guard let handle = controller.tabHandle(for: tab.id) else { continue }
                let title = tab.displayTitle(using: store)
                let subtitle = tab.paneCount > 1
                    ? "Tab \(tabIndex + 1) · \(tab.paneCount) panes"
                    : "Tab \(tabIndex + 1)"
                entries.append(Entry(
                    handle: handle,
                    kind: .tab,
                    title: title,
                    subtitle: subtitle,
                    systemImage: systemImage(for: tab.activePane.selection),
                    isActive: tab.id == controller.activeTabID
                ))
            }
        }

        for (tabIndex, tab) in tabs.enumerated() where tab.paneCount > 1 {
            let leaves = tab.root.allLeaves
            for (paneIndex, pane) in leaves.enumerated() {
                guard let handle = controller.paneHandle(for: pane.id) else { continue }
                let subtitle = hasMultipleTabs
                    ? "Tab \(tabIndex + 1) · Pane \(paneIndex + 1)"
                    : "Pane \(paneIndex + 1)"
                entries.append(Entry(
                    handle: handle,
                    kind: .pane,
                    title: pane.displayTitle(using: store),
                    subtitle: subtitle,
                    systemImage: systemImage(for: pane.selection),
                    isActive: tab.id == controller.activeTabID && pane.id == controller.activePaneID
                ))
            }
        }

        return LauncherLiveTargetsSnapshot(entries: entries)
    }
}

extension WorkspaceLayoutController {
    func pruneHandles(paneIDs: [UUID] = [], tabIDs: [UUID] = []) {
        if !paneIDs.isEmpty { paneHandles.remove(keys: paneIDs) }
        if !tabIDs.isEmpty { tabHandles.remove(keys: tabIDs) }
    }

    func paneHandle(for paneID: UUID) -> String? {
        for tab in tabs where tab.root.containsPane(id: paneID) {
            return paneHandles.handle(for: paneID)
        }
        return nil
    }

    func tabHandle(for tabID: UUID) -> String? {
        for tab in tabs where tab.id == tabID {
            return tabHandles.handle(for: tabID)
        }
        return nil
    }

    @discardableResult
    func selectTab(at index: Int) -> Bool {
        guard index >= 0, index < tabs.count else { return false }
        selectTab(id: tabs[index].id)
        return true
    }

    @discardableResult
    func selectAdjacentTab(delta: Int) -> Bool {
        guard tabs.count > 1 else { return false }
        let count = tabs.count
        let nextIndex = (activeTabIndex + delta % count + count) % count
        selectTab(id: tabs[nextIndex].id)
        return true
    }

    func canReuseEmptyPane(_ selection: WorkspaceSidebarSelection, opening target: WorkspaceSidebarSelection?) -> Bool {
        isSingleTabSinglePane && selection == .empty && target?.isPendingURI != true
    }

    func findPane(matchingHandle rawHandle: String) -> (tabID: UUID, paneID: UUID)? {
        guard let handle = LiveTargetHandle(rawHandle) else { return nil }
        return findTarget(handle)
    }

    func findTarget(_ handle: LiveTargetHandle) -> (tabID: UUID, paneID: UUID)? {
        switch handle {
        case .pane:
            guard let paneID = paneHandles.key(forHandle: handle.wireValue) else { return nil }
            if activeTab.root.containsPane(id: paneID) {
                return (activeTab.id, paneID)
            }
            for tab in tabs where tab.id != activeTabID {
                if tab.root.containsPane(id: paneID) {
                    return (tab.id, paneID)
                }
            }
            return nil
        case .tab:
            guard let tabID = tabHandles.key(forHandle: handle.wireValue),
                  let tab = tabs.first(where: { $0.id == tabID }) else { return nil }
            return (tab.id, tab.activePaneID)
        }
    }

    /// Applies `size` to the nearest enclosing split ancestor of `paneID` along `axis`.
    func applySplitSize(
        forPaneID paneID: UUID,
        axis: SplitAxis,
        size: SplitPaneSize,
        rootContainerSize: CGSize
    ) {
        guard let tabIndex = tabs.firstIndex(where: { $0.root.containsPane(id: paneID) }) else {
            return
        }
        guard let ancestor = tabs[tabIndex].root.nearestSplitAncestor(
            forPaneID: paneID,
            axis: axis,
            rootContainerSize: rootContainerSize
        ) else {
            return
        }
        let ratio = SplitNode.clampedSplitRatio(
            size: size,
            ancestorPixelLength: ancestor.ancestorPixelLength,
            isSecondChild: ancestor.isSecondChild
        )
        updateSplitRatio(splitID: ancestor.splitID, ratio: Double(ratio), tabID: tabs[tabIndex].id)
    }

    /// Returns the pane actually selected or created by the common in-workspace placement policy.
    func placeInWorkspace(
        _ selection: WorkspaceSidebarSelection,
        autoFocus: Bool = false,
        disposition: Disposition,
        sourcePaneID: UUID?,
        availableSize: CGSize?
    ) -> UUID? {
        let paneID = sourcePaneID ?? activePaneID
        guard let sourceTab = tabs.first(where: { $0.root.containsPane(id: paneID) }) else { return nil }
        let size = availableSize.flatMap { $0.width > 0 ? $0 : nil }
        switch disposition {
        case .currentPane:
            if !selection.isPendingURI {
                navigatePane(id: paneID, to: selection)
                if autoFocus, let path = selection.activeNotePath {
                    updatePane(id: paneID) { $0.pendingAutoFocusPath = path }
                }
            }
            return paneID
        case .split(let direction, let splitSize):
            if sourceTab.id != activeTabID { selectTab(id: sourceTab.id) }
            if !splitPane(
                id: paneID, direction: direction, opening: selection,
                autoFocus: autoFocus, availableSize: size
            ) {
                createTab(opening: selection, autoFocus: autoFocus)
            } else if let splitSize {
                applySplitSize(
                    forPaneID: activePaneID,
                    axis: direction.splitAxis,
                    size: splitSize,
                    rootContainerSize: size ?? CGSize(width: 1200, height: 800)
                )
            }
            return activePaneID
        case .newTab:
            createTab(opening: selection, autoFocus: autoFocus)
            return activePaneID
        case .backgroundTab:
            let tab = createBackgroundTab(opening: selection)
            return tabs.first(where: { $0.id == tab })?.activePaneID
        case .newWindow, .externalApp:
            return nil
        }
    }

    /// Opens or reuses a live pane/tab handle for `workspace.open-uri`, returning the opaque session handle.
    @discardableResult
    func openOrReuseTargetPane(
        selection: WorkspaceSidebarSelection,
        target: OpenURITarget,
        availableSize: CGSize? = nil,
        sourcePaneID: UUID? = nil,
        onPendingPaneCreated: (UUID) -> Void = { _ in }
    ) -> String? {
        switch target {
        case .liveHandle(let handle):
            guard let existing = findTarget(handle) else { return nil }
            if existing.tabID != activeTabID {
                selectTab(id: existing.tabID)
            }
            if !selection.isPendingURI {
                navigatePane(id: existing.paneID, to: selection)
            }
            focusPane(id: existing.paneID)
            return paneHandles.handle(for: existing.paneID)
        case .disposition(let disposition):
            let originalPaneID = sourcePaneID ?? activePaneID
            guard let resolvedPaneID = placeInWorkspace(
                selection,
                disposition: disposition,
                sourcePaneID: originalPaneID,
                availableSize: availableSize
            ) else { return nil }
            if selection.isPendingURI && resolvedPaneID != originalPaneID {
                onPendingPaneCreated(resolvedPaneID)
            }
            return paneHandles.handle(for: resolvedPaneID)
        }
    }

    /// Rolls back a pane created by the current command if it is still pending.
    func closePendingPane(id: UUID) {
        guard tabs.contains(where: { $0.root.pane(id: id)?.selection.isPendingURI == true }) else { return }
        closePane(id: id)
    }

    /// Rolls back a newly created tab if it is still empty/pending.
    func closePendingTab(id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }),
              tab.paneCount == 1,
              tab.activePane.selection == .empty || tab.activePane.selection.isPendingURI else { return }
        closeTab(id: id)
    }
}
