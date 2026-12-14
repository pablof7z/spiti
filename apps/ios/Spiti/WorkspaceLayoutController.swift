import Combine
import CoreGraphics
import Foundation

@MainActor
final class WorkspaceLayoutController: ObservableObject {
    @Published private(set) var tabs: [WorkspaceTab]
    @Published private(set) var activeTabID: UUID

    private let layoutStore: WorkspaceLayoutStore?
    private var paneFlushHandlers: [UUID: () -> Void] = [:]
    private var debouncedSaveTask: Task<Void, Never>?
    private var lastPersistedSnapshot: WorkspaceLayoutSnapshot?
    var ratioSaveDebounceNanoseconds: UInt64 = 250_000_000

    init(
        layoutStore: WorkspaceLayoutStore? = nil,
        initialSelection: WorkspaceSidebarSelection = .home
    ) {
        self.layoutStore = layoutStore
        if let snapshot = layoutStore?.load() {
            let restoredTabs = snapshot.tabs.map { $0.toWorkspaceTab() }
            if !restoredTabs.isEmpty {
                self.tabs = restoredTabs
                if restoredTabs.contains(where: { $0.id == snapshot.activeTabID }) {
                    self.activeTabID = snapshot.activeTabID
                } else {
                    self.activeTabID = restoredTabs[0].id
                }
                self.lastPersistedSnapshot = snapshot
                return
            }
        }
        let defaultTab = WorkspaceTab(selection: initialSelection)
        self.tabs = [defaultTab]
        self.activeTabID = defaultTab.id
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
        !isSingleTabSinglePane
    }

    // MARK: - Flush Registration

    func registerFlushHandler(for paneID: UUID, handler: @escaping () -> Void) {
        paneFlushHandlers[paneID] = handler
    }

    func unregisterFlushHandler(for paneID: UUID) {
        paneFlushHandlers.removeValue(forKey: paneID)
    }

    func flushPane(id: UUID) {
        paneFlushHandlers[id]?()
    }

    func flushAllPanes() {
        for handler in paneFlushHandlers.values {
            handler()
        }
    }

    // MARK: - Pane & Split Operations

    @discardableResult
    func splitActivePane(
        axis: SplitAxis,
        opening target: WorkspaceSidebarSelection? = nil,
        availableSize: CGSize? = nil
    ) -> Bool {
        let tabIdx = activeTabIndex
        let currentPane = tabs[tabIdx].activePane
        if let availableSize,
           !tabs[tabIdx].root.canSplit(paneID: currentPane.id, axis: axis, in: availableSize) {
            return false
        }
        flushPane(id: currentPane.id)
        let resolvedTarget: WorkspaceSidebarSelection = {
            if let target { return target }
            if case .newDraft = currentPane.selection { return .home }
            return currentPane.selection
        }()
        let newPane = WorkspacePaneState(selection: resolvedTarget)
        tabs[tabIdx].root = tabs[tabIdx].root.splittingPane(
            id: currentPane.id,
            axis: axis,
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
    func closePane(id: UUID) -> Bool {
        let tabIdx = activeTabIndex
        guard tabs[tabIdx].root.containsPane(id: id) else { return false }
        flushPane(id: id)
        unregisterFlushHandler(for: id)
        let result = tabs[tabIdx].root.removingPane(id: id)
        if let remaining = result.node {
            tabs[tabIdx].root = remaining
            if tabs[tabIdx].activePaneID == id {
                tabs[tabIdx].activePaneID = result.fallbackFocusID ?? remaining.firstLeafID
            }
            persistImmediately()
            return true
        }
        // Removing the only pane in this tab: close the tab if another tab exists.
        return closeTab(id: tabs[tabIdx].id)
    }

    @discardableResult
    func closeActivePaneOrTab() -> Bool {
        if activeTab.paneCount > 1 {
            return closePane(id: activePaneID)
        }
        if tabs.count > 1 {
            return closeTab(id: activeTabID)
        }
        return false
    }

    // MARK: - Tab Operations

    @discardableResult
    func createTab(opening target: WorkspaceSidebarSelection = .home) -> UUID {
        flushPane(id: activePaneID)
        let newTab = WorkspaceTab(selection: target)
        tabs.append(newTab)
        activeTabID = newTab.id
        persistImmediately()
        return newTab.id
    }

    func selectTab(id: UUID) {
        guard id != activeTabID, tabs.contains(where: { $0.id == id }) else { return }
        flushPane(id: activePaneID)
        activeTabID = id
        persistImmediately()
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
        let closingLeaves = tabs[idx].root.allLeaves
        for leaf in closingLeaves {
            flushPane(id: leaf.id)
            unregisterFlushHandler(for: leaf.id)
        }
        tabs.remove(at: idx)
        if activeTabID == id {
            let nextIdx = min(idx, tabs.count - 1)
            activeTabID = tabs[nextIdx].id
        }
        persistImmediately()
        return true
    }

    func closeOtherTabs(keeping id: UUID) {
        guard let keep = tabs.first(where: { $0.id == id }) else { return }
        for tab in tabs where tab.id != id {
            for leaf in tab.root.allLeaves {
                flushPane(id: leaf.id)
                unregisterFlushHandler(for: leaf.id)
            }
        }
        tabs = [keep]
        activeTabID = keep.id
        persistImmediately()
    }

    // MARK: - Navigation & History

    func navigateActivePane(to selection: WorkspaceSidebarSelection, recordHistory: Bool = true) {
        navigatePane(id: activePaneID, to: selection, recordHistory: recordHistory)
    }

    func navigatePane(id paneID: UUID, to selection: WorkspaceSidebarSelection, recordHistory: Bool = true) {
        let tabIdx = activeTabIndex
        guard tabs[tabIdx].root.containsPane(id: paneID) else { return }
        if tabs[tabIdx].activePaneID != paneID {
            flushPane(id: tabs[tabIdx].activePaneID)
            tabs[tabIdx].activePaneID = paneID
        } else {
            flushPane(id: paneID)
        }
        tabs[tabIdx].root = tabs[tabIdx].root.updatingPane(id: paneID) { pane in
            pane.navigate(to: selection, recordHistory: recordHistory)
        }
        persistImmediately()
    }

    func updatePane(id paneID: UUID, _ transform: (inout WorkspacePaneState) -> Void) {
        let tabIdx = activeTabIndex
        guard tabs[tabIdx].root.containsPane(id: paneID) else { return }
        tabs[tabIdx].root = tabs[tabIdx].root.updatingPane(id: paneID, transform)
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

    // MARK: - Workspace Reconciliation (Move / Delete / Sanitize)

    func remapMovedPaths(_ pathMapping: [String: String]) {
        guard !pathMapping.isEmpty else { return }
        let lowerMap = Dictionary(
            pathMapping.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )
        var changed = false
        for idx in tabs.indices {
            tabs[idx].root = tabs[idx].root.mappingLeaves { pane in
                var updated = pane
                if case .note(let path) = pane.selection,
                   let remapped = lowerMap[path.lowercased()],
                   remapped != path {
                    updated.selection = .note(path: remapped)
                    changed = true
                }
                updated.history = pane.history.map { entry in
                    if case .note(let path) = entry,
                       let remapped = lowerMap[path.lowercased()] {
                        return .note(path: remapped)
                    }
                    return entry
                }
                return updated
            }
        }
        if changed {
            persistImmediately()
        }
    }

    func handleDeletedNotes(_ deletedPaths: Set<String>) {
        guard !deletedPaths.isEmpty else { return }
        let lowerDeleted = Set(deletedPaths.map { $0.lowercased() })
        var changed = false
        for idx in tabs.indices {
            tabs[idx].root = tabs[idx].root.mappingLeaves { pane in
                var updated = pane
                if case .note(let path) = pane.selection,
                   lowerDeleted.contains(path.lowercased()) {
                    updated.navigate(to: .home, recordHistory: false)
                    changed = true
                }
                return updated
            }
        }
        if changed {
            persistImmediately()
        }
    }

    func handleDeletedSavedView(id viewID: String) {
        var changed = false
        for idx in tabs.indices {
            tabs[idx].root = tabs[idx].root.mappingLeaves { pane in
                var updated = pane
                if case .savedView(let id) = pane.selection, id == viewID {
                    updated.navigate(to: .home, recordHistory: false)
                    changed = true
                }
                return updated
            }
        }
        if changed {
            persistImmediately()
        }
    }

    func handleAgentDisabled() {
        var changed = false
        for idx in tabs.indices {
            tabs[idx].root = tabs[idx].root.mappingLeaves { pane in
                var updated = pane
                if case .agent = pane.selection {
                    updated.navigate(to: .home, recordHistory: false)
                    changed = true
                }
                updated.history.removeAll { $0 == .agent }
                if updated.history.isEmpty {
                    updated.history = [.home]
                    updated.historyIndex = 0
                } else {
                    updated.historyIndex = min(updated.historyIndex, updated.history.count - 1)
                }
                return updated
            }
        }
        if changed {
            persistImmediately()
        }
    }

    func sanitizeAgainstStore(_ store: WorkspaceStore, agentEnabled: Bool) {
        var changed = false
        for idx in tabs.indices {
            tabs[idx].root = tabs[idx].root.mappingLeaves { pane in
                var updated = pane
                switch pane.selection {
                case .note(let path):
                    if !store.exists(path) {
                        updated.navigate(to: .home, recordHistory: false)
                        changed = true
                    }
                case .savedView(let id):
                    if store.savedView(id: id) == nil {
                        updated.navigate(to: .home, recordHistory: false)
                        changed = true
                    }
                case .agent:
                    if !agentEnabled {
                        updated.navigate(to: .home, recordHistory: false)
                        changed = true
                    }
                case .newDraft:
                    updated.navigate(to: .home, recordHistory: false)
                    changed = true
                case .home, .search:
                    break
                }
                return updated
            }
        }
        if changed {
            persistImmediately()
        }
    }

    // MARK: - Persistence

    func currentSnapshot() -> WorkspaceLayoutSnapshot {
        WorkspaceLayoutSnapshot(
            activeTabID: activeTabID,
            tabs: tabs.map { PersistedWorkspaceTab(from: $0) }
        )
    }

    func persistImmediately() {
        debouncedSaveTask?.cancel()
        debouncedSaveTask = nil
        guard let layoutStore else { return }
        let snapshot = currentSnapshot()
        guard snapshot != lastPersistedSnapshot else { return }
        if layoutStore.save(snapshot) {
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
