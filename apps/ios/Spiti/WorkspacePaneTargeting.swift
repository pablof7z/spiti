import CoreGraphics
import Foundation
import SpitiPluginKit

/// Named pane target lookup, nested split sizing (width/height), and pending-pane rollback
/// for `OpenDisposition.split(_, size:)` and `workspace.open-uri`.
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

struct PaneTargetName {
    static let reservedHandlePrefix = "pane:"
    let value: String

    init?(_ raw: String?) {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, !value.lowercased().hasPrefix(Self.reservedHandlePrefix) else { return nil }
        self.value = value
    }
}

enum PaneCommandTarget {
    case name(String)
    case handle(UUID?)

    private static let handlePrefix = PaneTargetName.reservedHandlePrefix

    init?(_ raw: String?) {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if value.lowercased().hasPrefix(Self.handlePrefix) {
            self = .handle(UUID(uuidString: String(value.dropFirst(Self.handlePrefix.count))))
        } else {
            self = .name(value)
        }
    }

    var name: String? {
        guard case .name(let name) = self else { return nil }
        return name
    }

    var wireValue: String? {
        switch self {
        case .name(let name): return name
        case .handle(let id): return id.map { Self.handlePrefix + $0.uuidString.lowercased() }
        }
    }

    func matches(_ pane: WorkspacePaneState, resolvedHandlePaneID: UUID?) -> Bool {
        switch self {
        case .name(let name): return pane.targetName?.caseInsensitiveCompare(name) == .orderedSame
        case .handle: return resolvedHandlePaneID == pane.id
        }
    }
}

extension WorkspaceLayoutController {
    func pruneHandles(paneIDs: [UUID] = [], tabIDs: [UUID] = []) {
        if !paneIDs.isEmpty { paneHandles.remove(keys: paneIDs) }
        if !tabIDs.isEmpty { tabHandles.remove(keys: tabIDs) }
    }

    func paneHandle(for paneID: UUID) -> String? {
        guard let pane = tabs.lazy.compactMap({ $0.root.pane(id: paneID) }).first else { return nil }
        return pane.targetName ?? paneHandles.handle(for: pane.id)
    }

    func tabHandle(for tabID: UUID) -> String? {
        let hasTab = tabs.contains { $0.id == tabID }
        guard hasTab else { return nil }
        return tabHandles.handle(for: tabID)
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

    func findPane(matchingTarget rawTarget: String) -> (tabID: UUID, paneID: UUID)? {
        guard let target = PaneCommandTarget(rawTarget) else { return nil }
        return findPane(matching: target)
    }

    private func findPane(matching target: PaneCommandTarget) -> (tabID: UUID, paneID: UUID)? {
        let resolvedHandlePaneID = target.wireValue.flatMap { paneHandles.key(forHandle: $0) }
        func match(in tab: WorkspaceTab) -> UUID? {
            tab.root.allLeaves.first(where: { target.matches($0, resolvedHandlePaneID: resolvedHandlePaneID) })?.id
        }

        if let paneID = match(in: activeTab) {
            return (activeTab.id, paneID)
        }
        for tab in tabs where tab.id != activeTabID {
            if let paneID = match(in: tab) {
                return (tab.id, paneID)
            }
        }
        return nil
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
        disposition: OpenDisposition,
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

    /// Opens or reuses a pane for `workspace.open-uri`, returning the stable target handle
    /// (explicit `targetName` if provided, otherwise an opaque session handle).
    @discardableResult
    func openOrReuseTargetPane(
        selection: WorkspaceSidebarSelection,
        explicitTargetName: String?,
        disposition: OpenDisposition,
        widthSpec: SplitPaneSize?,
        rootContainerWidth: CGFloat,
        availableSize: CGSize? = nil,
        sourcePaneID: UUID? = nil,
        onPendingPaneCreated: (UUID) -> Void = { _ in }
    ) -> String? {
        let resolvedContainerSize = availableSize.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
            ?? CGSize(width: rootContainerWidth, height: 800)
        let target = PaneCommandTarget(explicitTargetName)
        if let target, let existing = findPane(matching: target) {
            if disposition != .backgroundTab && existing.tabID != activeTabID {
                selectTab(id: existing.tabID)
            }
            if !selection.isPendingURI {
                navigatePane(id: existing.paneID, to: selection)
            }
            if disposition != .backgroundTab {
                focusPane(id: existing.paneID)
            }
            if let explicitSize = widthSpec ?? disposition.splitSize {
                applySplitSize(
                    forPaneID: existing.paneID,
                    axis: disposition.splitDirection?.splitAxis ?? .vertical,
                    size: explicitSize,
                    rootContainerSize: resolvedContainerSize
                )
            }
            return target.wireValue
        }
        if case .handle? = target { return nil }

        let originalPaneID = sourcePaneID ?? activePaneID
        guard let resolvedPaneID = placeInWorkspace(
            selection, disposition: disposition, sourcePaneID: originalPaneID,
            availableSize: availableSize
        ) else { return nil }

        if let name = target?.name {
            updatePane(id: resolvedPaneID) { pane in
                pane.targetName = name
            }
            persistImmediately()
        }
        if let widthSpec {
            applySplitSize(
                forPaneID: resolvedPaneID,
                axis: disposition.splitDirection?.splitAxis ?? .vertical,
                size: widthSpec,
                rootContainerSize: resolvedContainerSize
            )
        }
        if selection.isPendingURI && resolvedPaneID != originalPaneID {
            onPendingPaneCreated(resolvedPaneID)
        }
        if let name = target?.name { return name }
        return paneHandles.handle(for: resolvedPaneID)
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
