import Combine
import CoreGraphics
import Foundation
import SpitiPluginKit

@MainActor
final class WorkspaceLayoutController: ObservableObject {
    static let maxClosedHistoryCount = 25

    @Published private(set) var activeLayoutID: WorkspaceLayoutID
    @Published private(set) var tabs: [WorkspaceTab] { didSet { reconcileMountedTabs() } }
    @Published private(set) var activeTabID: UUID { didSet { reconcileMountedTabs() } }
    @Published private(set) var closedHistoryByLayout: [WorkspaceLayoutID: [ClosedWorkspaceEntry]] = [:]
    @Published var expandedNodeIDs: Set<String> = []
    var mountedTabMRU: [UUID] = []

    private let layoutStore: WorkspaceLayoutStore?
    private(set) var fallbackSelection: WorkspaceSidebarSelection
    private var paneFlushHandlers: [UUID: (token: UUID, handler: () -> Void)] = [:]
    private var debouncedSaveTask: Task<Void, Never>?
    private var lastPersistedSnapshot: WorkspaceLayoutSnapshot?
    var ratioSaveDebounceNanoseconds: UInt64 = 250_000_000
    var onPanesClosed: (([UUID]) -> Void)?
    var onDuplicatePluginPaneForSplit: ((UUID, PluginPaneDescriptor) -> PluginPaneDescriptor?)?

    init(
        layoutStore: WorkspaceLayoutStore? = nil,
        initialLayoutID: WorkspaceLayoutID? = nil,
        initialSelection: WorkspaceSidebarSelection = .empty,
        initialWebTitle: String? = nil,
        initialAutoFocus: Bool = false
    ) {
        self.layoutStore = layoutStore
        self.fallbackSelection = initialSelection
        let resolvedLayoutID = initialLayoutID ?? layoutStore?.loadActiveLayoutID() ?? .default
        self.activeLayoutID = resolvedLayoutID
        if let snapshot = layoutStore?.load(layoutID: resolvedLayoutID) {
            let restoredTabs = snapshot.tabs.map { $0.toWorkspaceTab() }
            if !restoredTabs.isEmpty {
                self.tabs = restoredTabs
                if restoredTabs.contains(where: { $0.id == snapshot.activeTabID }) {
                    self.activeTabID = snapshot.activeTabID
                } else {
                    self.activeTabID = restoredTabs[0].id
                }
                self.expandedNodeIDs = Set(snapshot.expandedNodeIDs)
                self.lastPersistedSnapshot = snapshot
                self.mountedTabMRU = [self.activeTabID]
                return
            }
        }
        let initialPane = WorkspacePaneState(
            selection: initialSelection,
            webTitle: initialWebTitle,
            pendingAutoFocusPath: initialAutoFocus ? initialSelection.activeNotePath : nil
        )
        let defaultTab = WorkspaceTab(root: .leaf(initialPane), activePaneID: initialPane.id)
        self.tabs = [defaultTab]
        self.activeTabID = defaultTab.id
        self.expandedNodeIDs = []
        self.mountedTabMRU = [defaultTab.id]
    }

    deinit {
        debouncedSaveTask?.cancel()
    }

    // MARK: - Derived State

    var activeTabIndex: Int {
        tabs.firstIndex(where: { $0.id == activeTabID }) ?? 0
    }

    var activeTab: WorkspaceTab {
        tabs[activeTabIndex]
    }

    var activePaneID: UUID {
        activeTab.activePaneID
    }

    var activePane: WorkspacePaneState {
        activeTab.activePane
    }

    var activeSelection: WorkspaceSidebarSelection {
        activePane.selection
    }

    var isSingleTabSinglePane: Bool {
        tabs.count == 1 && activeTab.paneCount == 1
    }

    var hasMultiplePanesInActiveTab: Bool {
        activeTab.paneCount > 1
    }

    var hasMultipleTabs: Bool {
        tabs.count > 1
    }

    var canGoBackInActivePane: Bool {
        activePane.canGoBack
    }

    var canGoForwardInActivePane: Bool {
        activePane.canGoForward
    }

    var canClosePaneOrTab: Bool {
        !isSingleTabSinglePane || activeSelection != .empty
    }

    var canReopenClosedTab: Bool {
        !(closedHistoryByLayout[activeLayoutID]?.isEmpty ?? true)
    }

    // MARK: - Flush Registration

    func registerFlushHandler(for paneID: UUID, token: UUID = UUID(), handler: @escaping () -> Void) {
        paneFlushHandlers[paneID] = (token: token, handler: handler)
    }

    func unregisterFlushHandler(for paneID: UUID, token: UUID? = nil) {
        if let token {
            guard paneFlushHandlers[paneID]?.token == token else { return }
        }
        paneFlushHandlers.removeValue(forKey: paneID)
    }

    func flushPane(id: UUID) {
        paneFlushHandlers[id]?.handler()
    }

    func flushAllPanes() {
        for entry in paneFlushHandlers.values {
            entry.handler()
        }
    }

    // MARK: - Pane & Split Operations

    @discardableResult
    func splitActivePane(
        axis: SplitAxis,
        placement: SplitPlacement = .after,
        opening target: WorkspaceSidebarSelection? = nil,
        autoFocus: Bool = false,
        availableSize: CGSize? = nil
    ) -> Bool {
        splitPane(id: activePaneID, axis: axis, placement: placement, opening: target, autoFocus: autoFocus, availableSize: availableSize)
    }

    @discardableResult
    func splitPane(
        id targetID: UUID,
        direction: SplitDirection,
        opening target: WorkspaceSidebarSelection? = nil,
        autoFocus: Bool = false,
        availableSize: CGSize? = nil
    ) -> Bool {
        splitPane(
            id: targetID,
            axis: direction.splitAxis,
            placement: direction.splitPlacement,
            opening: target,
            autoFocus: autoFocus,
            availableSize: availableSize
        )
    }

    @discardableResult
    func splitPane(
        id targetID: UUID,
        axis: SplitAxis,
        placement: SplitPlacement = .after,
        opening target: WorkspaceSidebarSelection? = nil,
        autoFocus: Bool = false,
        availableSize: CGSize? = nil
    ) -> Bool {
        let tabIdx = activeTabIndex
        guard let sourcePane = tabs[tabIdx].root.pane(id: targetID) else { return false }
        if isSingleTabSinglePane && sourcePane.selection == .empty {
            guard let target else { return false }
            navigatePane(id: sourcePane.id, to: target)
            if autoFocus, let notePath = target.activeNotePath {
                updatePane(id: sourcePane.id) { $0.pendingAutoFocusPath = notePath }
            }
            return true
        }
        if let availableSize,
           !tabs[tabIdx].root.canSplit(paneID: sourcePane.id, axis: axis, in: availableSize) {
            return false
        }
        flushPane(id: tabs[tabIdx].activePaneID)
        if sourcePane.id != tabs[tabIdx].activePaneID {
            flushPane(id: sourcePane.id)
        }
        let resolvedTarget: WorkspaceSidebarSelection = {
            if let target { return target }
            if case .newDraft = sourcePane.selection { return fallbackSelection }
            if case .pluginPane(let descriptor) = sourcePane.selection,
               let duplicated = onDuplicatePluginPaneForSplit?(sourcePane.id, descriptor) {
                return .pluginPane(duplicated)
            }
            return sourcePane.selection
        }()
        let autoFocusPath = autoFocus ? resolvedTarget.activeNotePath : nil
        let newPane = WorkspacePaneState(
            selection: resolvedTarget,
            pendingAutoFocusPath: autoFocusPath
        )
        tabs[tabIdx].root = tabs[tabIdx].root.splittingPane(
            id: sourcePane.id,
            axis: axis,
            placement: placement,
            newPane: newPane
        )
        tabs[tabIdx].activePaneID = newPane.id
        persistImmediately()
        return true
    }

    func focusPane(id: UUID) {
        let tabIdx = activeTabIndex
        guard tabs[tabIdx].root.containsPane(id: id) else { return }
        let previousID = tabs[tabIdx].activePaneID
        guard previousID != id else { return }
        flushPane(id: previousID)
        tabs[tabIdx].activePaneID = id
        persistImmediately()
    }

    @discardableResult
    func focusPane(in direction: SplitDirection, rects: [UUID: CGRect]) -> Bool {
        guard let neighborID = Self.spatialNeighbor(
            from: activePaneID,
            direction: direction,
            rects: rects
        ) else {
            return false
        }
        focusPane(id: neighborID)
        return true
    }

    static func spatialNeighbor(
        from paneID: UUID,
        direction: SplitDirection,
        rects: [UUID: CGRect]
    ) -> UUID? {
        guard let origin = rects[paneID] else { return nil }
        let epsilon: CGFloat = 1.0
        var bestID: UUID?
        var bestScore: (overlapping: Int, primaryGap: CGFloat, perpendicularDistance: CGFloat)?

        for (candidateID, rect) in rects where candidateID != paneID {
            let primaryGap: CGFloat
            let overlap: CGFloat
            let perpDistance: CGFloat

            switch direction {
            case .left:
                guard rect.maxX <= origin.minX + epsilon else { continue }
                primaryGap = max(0, origin.minX - rect.maxX)
                overlap = min(origin.maxY, rect.maxY) - max(origin.minY, rect.minY)
                perpDistance = abs(origin.midY - rect.midY)
            case .right:
                guard rect.minX >= origin.maxX - epsilon else { continue }
                primaryGap = max(0, rect.minX - origin.maxX)
                overlap = min(origin.maxY, rect.maxY) - max(origin.minY, rect.minY)
                perpDistance = abs(origin.midY - rect.midY)
            case .up:
                guard rect.maxY <= origin.minY + epsilon else { continue }
                primaryGap = max(0, origin.minY - rect.maxY)
                overlap = min(origin.maxX, rect.maxX) - max(origin.minX, rect.minX)
                perpDistance = abs(origin.midX - rect.midX)
            case .down:
                guard rect.minY >= origin.maxY - epsilon else { continue }
                primaryGap = max(0, rect.minY - origin.maxY)
                overlap = min(origin.maxX, rect.maxX) - max(origin.minX, rect.minX)
                perpDistance = abs(origin.midX - rect.midX)
            }

            // Prefer candidates whose perpendicular span overlaps the origin pane (0 beats 1).
            let score = (overlapping: overlap > epsilon ? 0 : 1, primaryGap: primaryGap, perpendicularDistance: perpDistance)
            if let currentBest = bestScore {
                if score.overlapping < currentBest.overlapping
                    || (score.overlapping == currentBest.overlapping && score.primaryGap < currentBest.primaryGap - epsilon)
                    || (score.overlapping == currentBest.overlapping
                        && abs(score.primaryGap - currentBest.primaryGap) <= epsilon
                        && score.perpendicularDistance < currentBest.perpendicularDistance) {
                    bestScore = score
                    bestID = candidateID
                }
            } else {
                bestScore = score
                bestID = candidateID
            }
        }
        return bestID
    }

    func updateSplitRatio(splitID: UUID, ratio: Double) {
        let tabIdx = activeTabIndex
        let updated = tabs[tabIdx].root.updatingRatio(splitID: splitID, ratio: ratio)
        guard updated != tabs[tabIdx].root else { return }
        tabs[tabIdx].root = updated
        scheduleDebouncedPersist()
    }

    @discardableResult
    func swapPanes(_ firstID: UUID, _ secondID: UUID) -> Bool {
        let tabIdx = activeTabIndex
        guard firstID != secondID,
              tabs[tabIdx].root.containsPane(id: firstID),
              tabs[tabIdx].root.containsPane(id: secondID) else {
            return false
        }
        flushPane(id: firstID)
        flushPane(id: secondID)
        tabs[tabIdx].root = tabs[tabIdx].root.swappingPanes(firstID, secondID)
        tabs[tabIdx].activePaneID = firstID
        persistImmediately()
        return true
    }

    @discardableResult
    func closePane(id: UUID) -> Bool {
        let tabIdx = activeTabIndex
        guard tabs[tabIdx].root.containsPane(id: id) else { return false }
        flushPane(id: id)
        unregisterFlushHandler(for: id)
        let tabID = tabs[tabIdx].id
        let result = tabs[tabIdx].root.removingPane(id: id)
        if let remaining = result.node {
            if let metadata = result.removedMetadata,
               let sanitizedPane = metadata.pane.sanitizedForClosedHistory() {
                pushClosedEntry(.pane(ClosedPaneSnapshot(
                    tabID: tabID,
                    pane: sanitizedPane,
                    siblingAnchorPaneID: metadata.siblingAnchorPaneID,
                    axis: metadata.axis,
                    placement: metadata.placement,
                    ratio: metadata.ratio
                )))
            }
            tabs[tabIdx].root = remaining
            if tabs[tabIdx].activePaneID == id {
                tabs[tabIdx].activePaneID = result.fallbackFocusID ?? remaining.firstLeafID
            }
            onPanesClosed?([id])
            persistImmediately()
            return true
        }
        // Removing the only pane in this tab: close the tab if another tab exists.
        if closeTab(id: tabID) {
            return true
        }
        if activeSelection != .empty {
            resetSinglePaneToEmpty(id: id)
            return true
        }
        return false
    }

    @discardableResult
    func closeActivePaneOrTab() -> Bool {
        if activeTab.paneCount > 1 {
            return closePane(id: activePaneID)
        }
        if tabs.count > 1 {
            return closeTab(id: activeTabID)
        }
        if activeSelection != .empty {
            resetSinglePaneToEmpty(id: activePaneID)
            return true
        }
        return false
    }

    private func resetSinglePaneToEmpty(id paneID: UUID) {
        let tabIdx = activeTabIndex
        flushPane(id: paneID)
        unregisterFlushHandler(for: paneID)
        if let sanitizedTab = tabs[tabIdx].sanitizedForClosedHistory() {
            pushClosedEntry(.tab(ClosedTabSnapshot(tab: sanitizedTab, index: tabIdx)))
        }
        tabs[tabIdx].root = tabs[tabIdx].root.updatingPane(id: paneID) { pane in
            pane.selection = .empty
            pane.webTitle = nil
            pane.detailNavPath = []
            pane.history = [WorkspaceHistoryEntry(selection: .empty)]
            pane.historyIndex = 0
            pane.pendingAutoFocusPath = nil
        }
        onPanesClosed?([paneID])
        persistImmediately()
    }

    // MARK: - Tab Operations

    @discardableResult
    func createTab(opening target: WorkspaceSidebarSelection? = nil, autoFocus: Bool = false) -> UUID {
        let resolvedTarget = target ?? fallbackSelection
        if isSingleTabSinglePane && activeSelection == .empty {
            let paneID = activePaneID
            navigatePane(id: paneID, to: resolvedTarget)
            if autoFocus, let notePath = resolvedTarget.activeNotePath {
                updatePane(id: paneID) { $0.pendingAutoFocusPath = notePath }
            }
            return activeTabID
        }
        flushPane(id: activePaneID)
        let autoFocusPath = autoFocus ? resolvedTarget.activeNotePath : nil
        let newTab = WorkspaceTab(selection: resolvedTarget, pendingAutoFocusPath: autoFocusPath)
        tabs.append(newTab)
        activeTabID = newTab.id
        persistImmediately()
        return newTab.id
    }

    @discardableResult
    func createBackgroundTab(opening target: WorkspaceSidebarSelection) -> UUID {
        if isSingleTabSinglePane && activeSelection == .empty {
            navigatePane(id: activePaneID, to: target)
            return activeTabID
        }
        let newTab = WorkspaceTab(selection: target)
        let insertIndex = min(activeTabIndex + 1, tabs.count)
        tabs.insert(newTab, at: insertIndex)
        persistImmediately()
        return newTab.id
    }

    func selectTab(id: UUID) {
        guard id != activeTabID, tabs.contains(where: { $0.id == id }) else { return }
        flushPane(id: activePaneID)
        activeTabID = id
        persistImmediately()
    }

    func selectTab(at index: Int) {
        guard index >= 0, index < tabs.count else { return }
        selectTab(id: tabs[index].id)
    }

    func selectAdjacentTab(delta: Int) {
        guard tabs.count > 1 else { return }
        let count = tabs.count
        let nextIndex = (activeTabIndex + delta % count + count) % count
        selectTab(id: tabs[nextIndex].id)
    }

    @discardableResult
    func closeTab(id: UUID) -> Bool {
        guard tabs.count > 1, let idx = tabs.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let closingTab = tabs[idx]
        let closingLeaves = closingTab.root.allLeaves
        for leaf in closingLeaves {
            flushPane(id: leaf.id)
            unregisterFlushHandler(for: leaf.id)
        }
        if let sanitizedTab = closingTab.sanitizedForClosedHistory() {
            pushClosedEntry(.tab(ClosedTabSnapshot(tab: sanitizedTab, index: idx)))
        }
        tabs.remove(at: idx)
        if activeTabID == id {
            let nextIdx = min(idx, tabs.count - 1)
            activeTabID = tabs[nextIdx].id
        }
        onPanesClosed?(closingLeaves.map(\.id))
        persistImmediately()
        return true
    }

    func closeOtherTabs(keeping id: UUID) {
        guard let keep = tabs.first(where: { $0.id == id }) else { return }
        var closedIDs: [UUID] = []
        var closedSnapshots: [ClosedTabSnapshot] = []
        for (idx, tab) in tabs.enumerated() where tab.id != id {
            for leaf in tab.root.allLeaves {
                flushPane(id: leaf.id)
                unregisterFlushHandler(for: leaf.id)
                closedIDs.append(leaf.id)
            }
            if let sanitizedTab = tab.sanitizedForClosedHistory() {
                closedSnapshots.append(ClosedTabSnapshot(tab: sanitizedTab, index: idx))
            }
        }
        if closedSnapshots.count == 1 {
            pushClosedEntry(.tab(closedSnapshots[0]))
        } else if closedSnapshots.count > 1 {
            pushClosedEntry(.tabBatch(closedSnapshots))
        }
        tabs = [keep]
        activeTabID = keep.id
        if !closedIDs.isEmpty {
            onPanesClosed?(closedIDs)
        }
        persistImmediately()
    }

    @discardableResult
    func reopenClosedTab() -> Bool {
        guard var stack = closedHistoryByLayout[activeLayoutID],
              let entry = stack.popLast() else {
            return false
        }
        if stack.isEmpty {
            closedHistoryByLayout.removeValue(forKey: activeLayoutID)
        } else {
            closedHistoryByLayout[activeLayoutID] = stack
        }

        flushPane(id: activePaneID)

        switch entry {
        case .tab(let snapshot):
            let restored = deduplicatingIDs(in: snapshot.tab)
            insertRestoredTab(restored, at: snapshot.index)
            activeTabID = restored.id

        case .pane(let snapshot):
            let restoredPane = deduplicatingID(in: snapshot.pane)
            if let tabIdx = tabs.firstIndex(where: { $0.id == snapshot.tabID }),
               tabs[tabIdx].root.containsPane(id: snapshot.siblingAnchorPaneID) {
                tabs[tabIdx].root = tabs[tabIdx].root.splittingPane(
                    id: snapshot.siblingAnchorPaneID,
                    axis: snapshot.axis,
                    placement: snapshot.placement,
                    newPane: restoredPane,
                    ratio: snapshot.ratio
                )
                tabs[tabIdx].activePaneID = restoredPane.id
                activeTabID = tabs[tabIdx].id
            } else {
                let fallbackTab = WorkspaceTab(root: .leaf(restoredPane), activePaneID: restoredPane.id)
                insertRestoredTab(fallbackTab, at: tabs.count)
                activeTabID = fallbackTab.id
            }

        case .tabBatch(let snapshots):
            guard !snapshots.isEmpty else { return false }
            let ordered = snapshots.sorted { $0.index < $1.index }
            var firstRestoredID: UUID?
            for snapshot in ordered {
                let restored = deduplicatingIDs(in: snapshot.tab)
                insertRestoredTab(restored, at: snapshot.index)
                if firstRestoredID == nil {
                    firstRestoredID = restored.id
                }
            }
            if let firstRestoredID {
                activeTabID = firstRestoredID
            }
        }

        persistImmediately()
        return true
    }

    private func pushClosedEntry(_ entry: ClosedWorkspaceEntry) {
        var stack = closedHistoryByLayout[activeLayoutID] ?? []
        stack.append(entry)
        if stack.count > Self.maxClosedHistoryCount {
            stack.removeFirst(stack.count - Self.maxClosedHistoryCount)
        }
        closedHistoryByLayout[activeLayoutID] = stack
    }

    private func insertRestoredTab(_ tab: WorkspaceTab, at preferredIndex: Int) {
        if isSingleTabSinglePane && activeSelection == .empty {
            tabs = [tab]
            return
        }
        let clampedIndex = min(max(0, preferredIndex), tabs.count)
        tabs.insert(tab, at: clampedIndex)
    }

    private func openPaneIDs() -> Set<UUID> {
        if isSingleTabSinglePane && activeSelection == .empty {
            return []
        }
        return Set(tabs.flatMap { $0.root.allLeaves.map(\.id) })
    }

    private func deduplicatingID(in pane: WorkspacePaneState) -> WorkspacePaneState {
        guard openPaneIDs().contains(pane.id) else { return pane }
        return WorkspacePaneState(
            id: UUID(),
            selection: pane.selection,
            webTitle: pane.webTitle,
            detailNavPath: pane.detailNavPath,
            history: pane.history,
            historyIndex: pane.historyIndex,
            pendingAutoFocusPath: pane.pendingAutoFocusPath
        )
    }

    private func deduplicatingIDs(in tab: WorkspaceTab) -> WorkspaceTab {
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
                pendingAutoFocusPath: pane.pendingAutoFocusPath
            )
        }
        return WorkspaceTab(id: resolvedTabID, root: resolvedRoot, activePaneID: resolvedActivePaneID)
    }

    // MARK: - Navigation & History

    func navigateActivePane(
        to selection: WorkspaceSidebarSelection,
        recordHistory: Bool = true
    ) {
        navigatePane(id: activePaneID, to: selection, recordHistory: recordHistory)
    }

    /// Reveals and focuses an existing tab and pane already displaying `target`, returning `true` if found.
    @discardableResult
    func revealSelectionIfOpen(_ target: WorkspaceSidebarSelection) -> Bool {
        let orderedIndices = [activeTabIndex] + tabs.indices.filter { $0 != activeTabIndex }
        for tabIdx in orderedIndices {
            let tab = tabs[tabIdx]
            let leaves = tab.root.allLeaves
            let orderedLeaves: [WorkspacePaneState] = {
                if let activeLeaf = leaves.first(where: { $0.id == tab.activePaneID }) {
                    return [activeLeaf] + leaves.filter { $0.id != tab.activePaneID }
                }
                return leaves
            }()
            if let match = orderedLeaves.first(where: { Self.selectionsMatch($0.selection, target) }) {
                if activeTabID != tab.id {
                    flushPane(id: activePaneID)
                    activeTabID = tab.id
                }
                if tabs[tabIdx].activePaneID != match.id {
                    flushPane(id: tabs[tabIdx].activePaneID)
                    tabs[tabIdx].activePaneID = match.id
                }
                if !match.detailNavPath.isEmpty {
                    tabs[tabIdx].root = tabs[tabIdx].root.updatingPane(id: match.id) { pane in
                        pane.detailNavPath = []
                    }
                }
                persistImmediately()
                return true
            }
        }
        return false
    }

    private static func selectionsMatch(
        _ lhs: WorkspaceSidebarSelection,
        _ rhs: WorkspaceSidebarSelection
    ) -> Bool {
        switch (lhs, rhs) {
        case (.note(let a), .note(let b)):
            return a.caseInsensitiveCompare(b) == .orderedSame
        case (.newDraft(let a), .newDraft(let b)):
            guard let pathA = a.explicitPath, let pathB = b.explicitPath else { return false }
            return pathA.caseInsensitiveCompare(pathB) == .orderedSame
        case (.pluginPane(let a), .pluginPane(let b)):
            return a.pluginID == b.pluginID && a.paneKind == b.paneKind && a.payloadJSON == b.payloadJSON
        default:
            return lhs == rhs
        }
    }

    func navigatePane(id paneID: UUID, to selection: WorkspaceSidebarSelection, recordHistory: Bool = true) {
        guard let tabIdx = tabIndex(containingPane: paneID) else { return }
        if tabs[tabIdx].activePaneID != paneID {
            flushPane(id: tabs[tabIdx].activePaneID)
            tabs[tabIdx].activePaneID = paneID
        } else {
            flushPane(id: paneID)
        }
        tabs[tabIdx].root = tabs[tabIdx].root.updatingPane(id: paneID) { $0.navigate(to: selection, recordHistory: recordHistory) }
        persistImmediately()
    }

    func updatePane(id paneID: UUID, inTab tabID: UUID? = nil, _ transform: (inout WorkspacePaneState) -> Void) {
        guard let tabIdx = tabIndex(containingPane: paneID, preferredTabID: tabID) else { return }
        tabs[tabIdx].root = tabs[tabIdx].root.updatingPane(id: paneID, transform)
    }

    func updateWebPane(id paneID: UUID, url: URL, title: String?) {
        guard let validURL = WorkspacePath.webURL(from: url.absoluteString) else { return }
        let normalizedURL = validURL.absoluteString
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTitle = (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil
        var changed = false
        for idx in tabs.indices where tabs[idx].root.containsPane(id: paneID) {
            tabs[idx].root = tabs[idx].root.updatingPane(id: paneID) { pane in
                guard pane.selection.isWeb else { return }
                let nextSelection = WorkspaceSidebarSelection.web(url: normalizedURL)
                if pane.selection != nextSelection {
                    pane.selection = nextSelection
                    pane.webTitle = normalizedTitle
                    if pane.historyIndex < pane.history.count, pane.history[pane.historyIndex].selection.isWeb {
                        pane.history[pane.historyIndex] = WorkspaceHistoryEntry(selection: nextSelection)
                    }
                    changed = true
                } else if pane.webTitle != normalizedTitle {
                    pane.webTitle = normalizedTitle
                    changed = true
                }
            }
        }
        if changed {
            scheduleDebouncedPersist()
        }
    }

    func updatePluginPane(id paneID: UUID, title: String?, payloadJSON: String?) {
        var changed = false
        for idx in tabs.indices where tabs[idx].root.containsPane(id: paneID) {
            tabs[idx].root = tabs[idx].root.updatingPane(id: paneID) { pane in
                guard case .pluginPane(let current) = pane.selection else { return }
                let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
                let nextTitle = (trimmedTitle?.isEmpty == false) ? trimmedTitle! : current.title
                let nextPayload = payloadJSON ?? current.payloadJSON
                let updated = PluginPaneDescriptor(
                    pluginID: current.pluginID,
                    paneKind: current.paneKind,
                    payloadJSON: nextPayload,
                    title: nextTitle,
                    systemImage: current.systemImage
                )
                if updated != current {
                    let nextSelection = WorkspaceSidebarSelection.pluginPane(updated)
                    pane.selection = nextSelection
                    if pane.historyIndex < pane.history.count, pane.history[pane.historyIndex].selection.isPluginPane {
                        pane.history[pane.historyIndex] = WorkspaceHistoryEntry(selection: nextSelection)
                    }
                    changed = true
                }
            }
        }
        if changed {
            scheduleDebouncedPersist()
        }
    }

    @discardableResult
    func goBackInActivePane() -> Bool {
        goBack(inPane: activePaneID)
    }

    @discardableResult
    func goBack(inPane paneID: UUID) -> Bool {
        let tabIdx = activeTabIndex
        guard tabs[tabIdx].root.containsPane(id: paneID) else { return false }
        flushPane(id: paneID)
        var didMove = false
        tabs[tabIdx].root = tabs[tabIdx].root.updatingPane(id: paneID) { pane in
            didMove = pane.goBack()
        }
        if didMove {
            persistImmediately()
        }
        return didMove
    }

    @discardableResult
    func goForwardInActivePane() -> Bool {
        goForward(inPane: activePaneID)
    }

    @discardableResult
    func goForward(inPane paneID: UUID) -> Bool {
        let tabIdx = activeTabIndex
        guard tabs[tabIdx].root.containsPane(id: paneID) else { return false }
        flushPane(id: paneID)
        var didMove = false
        tabs[tabIdx].root = tabs[tabIdx].root.updatingPane(id: paneID) { pane in
            didMove = pane.goForward()
        }
        if didMove {
            persistImmediately()
        }
        return didMove
    }

    // MARK: - Layout Switching & Deletion

    func setExpandedNodeIDs(_ updated: Set<String>) {
        guard expandedNodeIDs != updated else { return }
        expandedNodeIDs = updated
        scheduleDebouncedPersist()
    }

    /// Switches this window to `targetLayoutID`, flushing and persisting the outgoing layout
    /// without invoking `onPanesClosed` so background panes (such as web or terminal sessions)
    /// detach cleanly and reattach on return.
    func switchLayout(
        to targetLayoutID: WorkspaceLayoutID,
        fallbackSelection: WorkspaceSidebarSelection? = nil
    ) {
        let resolvedFallback = fallbackSelection ?? self.fallbackSelection
        guard targetLayoutID != activeLayoutID else { return }
        flushAllPanes()
        persistImmediately()
        paneFlushHandlers.removeAll()
        activeLayoutID = targetLayoutID
        lastPersistedSnapshot = nil
        layoutStore?.saveActiveLayoutID(targetLayoutID)

        if let snapshot = layoutStore?.load(layoutID: targetLayoutID) {
            let restoredTabs = snapshot.tabs.map { $0.toWorkspaceTab() }
            if !restoredTabs.isEmpty {
                mountedTabMRU = []
                tabs = restoredTabs
                activeTabID = restoredTabs.contains(where: { $0.id == snapshot.activeTabID })
                    ? snapshot.activeTabID
                    : restoredTabs[0].id
                expandedNodeIDs = Set(snapshot.expandedNodeIDs)
                lastPersistedSnapshot = snapshot
                return
            }
        }

        let initialPane = WorkspacePaneState(selection: resolvedFallback)
        let freshTab = WorkspaceTab(root: .leaf(initialPane), activePaneID: initialPane.id)
        mountedTabMRU = []
        tabs = [freshTab]
        activeTabID = freshTab.id
        expandedNodeIDs = []
        persistImmediately()
    }

    /// Deletes a non-default layout's local snapshot and invokes `onPanesClosed` with all leaf pane IDs
    /// (whether the layout is currently active or persisted on disk). If active, falls back to `.default`.
    @discardableResult
    func deleteLayout(id layoutID: WorkspaceLayoutID) -> Bool {
        guard !layoutID.isDefault else { return false }
        closedHistoryByLayout.removeValue(forKey: layoutID)
        let leafIDs: [UUID]
        if layoutID == activeLayoutID {
            flushAllPanes()
            leafIDs = tabs.flatMap { $0.root.allLeaves.map(\.id) }
            paneFlushHandlers.removeAll()
            layoutStore?.deleteSnapshot(for: layoutID)
            activeLayoutID = .default
            lastPersistedSnapshot = nil
            layoutStore?.saveActiveLayoutID(.default)
            if let snapshot = layoutStore?.load(layoutID: .default) {
                let restoredTabs = snapshot.tabs.map { $0.toWorkspaceTab() }
                if !restoredTabs.isEmpty {
                    mountedTabMRU = []
                    tabs = restoredTabs
                    activeTabID = restoredTabs.contains(where: { $0.id == snapshot.activeTabID })
                        ? snapshot.activeTabID
                        : restoredTabs[0].id
                    expandedNodeIDs = Set(snapshot.expandedNodeIDs)
                    lastPersistedSnapshot = snapshot
                }
            } else {
                let homeTab = WorkspaceTab(selection: fallbackSelection)
                mountedTabMRU = []
                tabs = [homeTab]
                activeTabID = homeTab.id
                expandedNodeIDs = []
                persistImmediately()
            }
        } else {
            leafIDs = layoutStore?.persistedLeafPaneIDs(for: layoutID) ?? []
            layoutStore?.deleteSnapshot(for: layoutID)
        }
        if !leafIDs.isEmpty {
            onPanesClosed?(leafIDs)
        }
        return true
    }

    // MARK: - Workspace Reconciliation (Move / Delete / Sanitize)

    func remapMovedPaths(_ pathMapping: [String: String]) {
        guard !pathMapping.isEmpty else { return }
        layoutStore?.remapMovedPaths(pathMapping, excludingLayoutID: activeLayoutID)
        let lowerMap = Dictionary(
            pathMapping.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )
        var changed = false
        for idx in tabs.indices {
            tabs[idx].root = tabs[idx].root.mappingLeaves { pane in
                let result = pane.remappingMovedPaths(lowerMap)
                if result.changed {
                    changed = true
                }
                return result.pane
            }
        }
        reconcileClosedHistory { entry in
            remapClosedEntry(entry, lowerMap: lowerMap)
        }
        if changed {
            persistImmediately()
        }
    }

    func handleDeletedNotes(_ deletedPaths: Set<String>) {
        guard !deletedPaths.isEmpty else { return }
        layoutStore?.handleDeletedNotes(
            deletedPaths,
            fallbackSelection: fallbackSelection,
            excludingLayoutID: activeLayoutID
        )
        let lowerDeleted = Set(deletedPaths.map { $0.lowercased() })
        var changed = false
        for idx in tabs.indices {
            tabs[idx].root = tabs[idx].root.mappingLeaves { pane in
                let result = pane.pruningDeletedNotes(lowerDeleted, fallbackSelection: fallbackSelection)
                if result.changed {
                    changed = true
                }
                return result.pane
            }
        }
        reconcileClosedHistory { entry in
            pruneDeletedNotesInClosedEntry(entry, lowerDeleted: lowerDeleted)
        }
        if changed {
            persistImmediately()
        }
    }

    func reconcileDeletedNotes(against store: WorkspaceStore) {
        var missingPaths = Set<String>()
        func collectMissing(from leaves: [WorkspacePaneState]) {
            for leaf in leaves {
                if case .note(let path) = leaf.selection,
                   !store.exists(path),
                   !store.pluginHost.isKnownVirtualOrUnavailablePath(path) {
                    missingPaths.insert(path)
                }
                for entry in leaf.history {
                    if case .note(let path) = entry.selection,
                       !store.exists(path),
                       !store.pluginHost.isKnownVirtualOrUnavailablePath(path) {
                        missingPaths.insert(path)
                    }
                }
            }
        }
        for tab in tabs {
            collectMissing(from: tab.root.allLeaves)
        }
        for stack in closedHistoryByLayout.values {
            for entry in stack {
                collectMissing(from: entry.allLeaves)
            }
        }
        if !missingPaths.isEmpty {
            handleDeletedNotes(missingPaths)
        }
    }

    func sanitizeAgainstStore(_ store: WorkspaceStore) {
        let fallback = store.defaultSelection
        fallbackSelection = fallback
        var changed = false
        for idx in tabs.indices {
            tabs[idx].root = tabs[idx].root.mappingLeaves { pane in
                var updated = pane
                switch pane.selection {
                case .empty:
                    if fallback != .empty {
                        updated.navigate(to: fallback, recordHistory: false)
                        changed = true
                    }
                case .note(let path):
                    if !store.exists(path) && !store.pluginHost.isKnownVirtualOrUnavailablePath(path) {
                        updated.navigate(to: fallback, recordHistory: false)
                        changed = true
                    }
                case .newDraft:
                    updated.navigate(to: fallback, recordHistory: false)
                    changed = true
                case .web(let url):
                    if WorkspacePath.browserPaneURL(from: url) == nil {
                        updated.navigate(to: fallback, recordHistory: false)
                        changed = true
                    }
                case .empty, .search, .pluginPane, .whatsNew, .pendingUpdates:
                    break
                }
                return updated
            }
        }
        reconcileDeletedNotes(against: store)
        if changed {
            persistImmediately()
        }
    }

    private func reconcileClosedHistory(_ transform: (ClosedWorkspaceEntry) -> ClosedWorkspaceEntry?) {
        guard !closedHistoryByLayout.isEmpty else { return }
        var updatedMap: [WorkspaceLayoutID: [ClosedWorkspaceEntry]] = [:]
        var changed = false
        for (layoutID, stack) in closedHistoryByLayout {
            let newStack = stack.compactMap(transform)
            if newStack != stack {
                changed = true
            }
            if !newStack.isEmpty {
                updatedMap[layoutID] = newStack
            }
        }
        if changed {
            closedHistoryByLayout = updatedMap
        }
    }

    private func remapClosedEntry(
        _ entry: ClosedWorkspaceEntry,
        lowerMap: [String: String]
    ) -> ClosedWorkspaceEntry {
        switch entry {
        case .tab(let snapshot):
            let updatedRoot = snapshot.tab.root.mappingLeaves { $0.remappingMovedPaths(lowerMap).pane }
            let updatedTab = WorkspaceTab(id: snapshot.tab.id, root: updatedRoot, activePaneID: snapshot.tab.activePaneID)
            return .tab(ClosedTabSnapshot(tab: updatedTab, index: snapshot.index))
        case .pane(let snapshot):
            let updatedPane = snapshot.pane.remappingMovedPaths(lowerMap).pane
            return .pane(ClosedPaneSnapshot(
                tabID: snapshot.tabID,
                pane: updatedPane,
                siblingAnchorPaneID: snapshot.siblingAnchorPaneID,
                axis: snapshot.axis,
                placement: snapshot.placement,
                ratio: snapshot.ratio
            ))
        case .tabBatch(let snapshots):
            let updated = snapshots.map { snapshot -> ClosedTabSnapshot in
                let updatedRoot = snapshot.tab.root.mappingLeaves { $0.remappingMovedPaths(lowerMap).pane }
                let updatedTab = WorkspaceTab(id: snapshot.tab.id, root: updatedRoot, activePaneID: snapshot.tab.activePaneID)
                return ClosedTabSnapshot(tab: updatedTab, index: snapshot.index)
            }
            return .tabBatch(updated)
        }
    }

    private func pruneDeletedNotesInClosedEntry(
        _ entry: ClosedWorkspaceEntry,
        lowerDeleted: Set<String>
    ) -> ClosedWorkspaceEntry? {
        func pruneTab(_ tab: WorkspaceTab) -> WorkspaceTab? {
            let prunedRoot = tab.root.mappingLeaves { pane in
                pane.pruningDeletedNotes(lowerDeleted, fallbackSelection: .empty).pane
            }
            let prunedTab = WorkspaceTab(id: tab.id, root: prunedRoot, activePaneID: tab.activePaneID)
            return prunedTab.sanitizedForClosedHistory()
        }

        switch entry {
        case .tab(let snapshot):
            guard let surviving = pruneTab(snapshot.tab) else { return nil }
            return .tab(ClosedTabSnapshot(tab: surviving, index: snapshot.index))
        case .pane(let snapshot):
            let pruned = snapshot.pane.pruningDeletedNotes(lowerDeleted, fallbackSelection: .empty)
            guard !pruned.selectionWasDeleted,
                  let surviving = pruned.pane.sanitizedForClosedHistory() else {
                return nil
            }
            return .pane(ClosedPaneSnapshot(
                tabID: snapshot.tabID,
                pane: surviving,
                siblingAnchorPaneID: snapshot.siblingAnchorPaneID,
                axis: snapshot.axis,
                placement: snapshot.placement,
                ratio: snapshot.ratio
            ))
        case .tabBatch(let snapshots):
            let surviving: [ClosedTabSnapshot] = snapshots.compactMap { snapshot in
                guard let tab = pruneTab(snapshot.tab) else { return nil }
                return ClosedTabSnapshot(tab: tab, index: snapshot.index)
            }
            if surviving.isEmpty { return nil }
            if surviving.count == 1 { return .tab(surviving[0]) }
            return .tabBatch(surviving)
        }
    }

    // MARK: - Persistence

    func currentSnapshot() -> WorkspaceLayoutSnapshot {
        let persistentTabs: [WorkspaceTab] = tabs.compactMap { tab in
            tab.strippingLeaves(where: { $0.selection.isTransientUpdatePane })
        }
        let resolvedTabs = persistentTabs.isEmpty ? tabs : persistentTabs
        let resolvedActiveID = resolvedTabs.contains(where: { $0.id == activeTabID })
            ? activeTabID
            : (resolvedTabs.first?.id ?? activeTabID)
        return WorkspaceLayoutSnapshot(
            activeTabID: resolvedActiveID,
            tabs: resolvedTabs.map { PersistedWorkspaceTab(from: $0) },
            expandedNodeIDs: expandedNodeIDs.sorted()
        )
    }

    func persistImmediately() {
        debouncedSaveTask?.cancel()
        debouncedSaveTask = nil
        guard let layoutStore else { return }
        let snapshot = currentSnapshot()
        guard snapshot != lastPersistedSnapshot else { return }
        if layoutStore.save(snapshot, layoutID: activeLayoutID) {
            lastPersistedSnapshot = snapshot
        }
    }

    private func scheduleDebouncedPersist() {
        guard layoutStore != nil else { return }
        if ratioSaveDebounceNanoseconds == 0 {
            persistImmediately()
            return
        }
        debouncedSaveTask?.cancel()
        let delay = ratioSaveDebounceNanoseconds
        debouncedSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.persistImmediately()
        }
    }
}
