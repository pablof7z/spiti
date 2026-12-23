import CoreGraphics
import Foundation
import SpitiPluginKit

/// Named pane target lookup, nested vertical-split width calculation, and pending-pane rollback
/// for `workspace.open-uri` and composite command pipelines.
enum PaneWidthSpec: Equatable, Sendable {
    case fraction(CGFloat)
    case pixels(CGFloat)

    static func parse(_ raw: String?) -> PaneWidthSpec? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else {
            return nil
        }
        let cleaned = trimmed.hasSuffix("px") ? String(trimmed.dropLast(2)) : trimmed
        guard let number = Double(cleaned), number > 0, number.isFinite else {
            return nil
        }
        if number < 1.0 {
            return .fraction(CGFloat(number))
        }
        return .pixels(CGFloat(number))
    }
}

extension SplitNode {
    /// Returns the split ID and whether `paneID` sits in `.first` or `.second` for the
    /// nearest enclosing `.vertical` split ancestor, along with that ancestor's effective
    /// pixel width derived by multiplying all enclosing `.vertical` split ratios from root.
    func nearestVerticalSplitAncestor(
        forPaneID targetPaneID: UUID,
        rootContainerWidth: CGFloat
    ) -> (splitID: UUID, isSecondChild: Bool, ancestorPixelWidth: CGFloat)? {
        func walk(
            _ node: SplitNode,
            currentWidth: CGFloat,
            best: (UUID, Bool, CGFloat)?
        ) -> (UUID, Bool, CGFloat)? {
            switch node {
            case .leaf(let pane):
                return pane.id == targetPaneID ? best : nil
            case .split(let id, let axis, let ratio, let first, let second):
                let firstWidth = axis == .vertical ? currentWidth * ratio : currentWidth
                let secondWidth = axis == .vertical ? currentWidth * (1 - ratio) : currentWidth
                let nextBestFirst: (UUID, Bool, CGFloat)? = axis == .vertical ? (id, false, currentWidth) : best
                if let found = walk(first, currentWidth: firstWidth, best: nextBestFirst) {
                    return found
                }
                let nextBestSecond: (UUID, Bool, CGFloat)? = axis == .vertical ? (id, true, currentWidth) : best
                return walk(second, currentWidth: secondWidth, best: nextBestSecond)
            }
        }
        return walk(self, currentWidth: rootContainerWidth, best: nil)
    }

    /// Computes the clamped split ratio (`0.15...0.85`) for a `.vertical` split so that the target child
    /// achieves `widthSpec` relative to its nearest `.vertical` ancestor's actual pixel width.
    static func clampedSplitRatio(
        widthSpec: PaneWidthSpec,
        ancestorPixelWidth: CGFloat,
        isSecondChild: Bool
    ) -> CGFloat {
        let desiredFraction: CGFloat
        switch widthSpec {
        case .fraction(let f):
            desiredFraction = f
        case .pixels(let px):
            if ancestorPixelWidth > 0 {
                desiredFraction = px / ancestorPixelWidth
            } else {
                desiredFraction = 0.4
            }
        }
        let clampedDesired = min(max(desiredFraction, 0.15), 0.85)
        let firstChildRatio = isSecondChild ? (1.0 - clampedDesired) : clampedDesired
        return min(max(firstChildRatio, 0.15), 0.85)
    }
}

extension WorkspaceLayoutController {
    /// Finds an existing pane matching `target` by explicit `targetName` (case-insensitive)
    /// or by anonymous `pane.id.uuidString`, preferring the active tab before scanning other tabs.
    func findPane(matchingTarget rawTarget: String) -> (tabID: UUID, paneID: UUID)? {
        let needle = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return nil }
        let uuidNeedle = UUID(uuidString: needle)

        func match(in tab: WorkspaceTab) -> UUID? {
            if let named = tab.root.allLeaves.first(where: {
                $0.targetName?.caseInsensitiveCompare(needle) == .orderedSame
            }) {
                return named.id
            }
            if let uuidNeedle,
               let byID = tab.root.allLeaves.first(where: { $0.id == uuidNeedle }) {
                return byID.id
            }
            return nil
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

    /// Applies `widthSpec` to the nearest enclosing `.vertical` split ancestor of `paneID`.
    func applyVerticalSplitWidth(
        forPaneID paneID: UUID,
        widthSpec: PaneWidthSpec,
        rootContainerWidth: CGFloat
    ) {
        guard let tabIndex = tabs.firstIndex(where: { $0.root.containsPane(id: paneID) }) else {
            return
        }
        guard let ancestor = tabs[tabIndex].root.nearestVerticalSplitAncestor(
            forPaneID: paneID,
            rootContainerWidth: rootContainerWidth
        ) else {
            return
        }
        let ratio = SplitNode.clampedSplitRatio(
            widthSpec: widthSpec,
            ancestorPixelWidth: ancestor.ancestorPixelWidth,
            isSecondChild: ancestor.isSecondChild
        )
        updateSplitRatio(splitID: ancestor.splitID, ratio: Double(ratio))
    }

    /// Opens or reuses a pane for `workspace.open-uri`, returning the stable target handle
    /// (explicit `targetName` if provided, otherwise the pane's UUID string).
    @discardableResult
    func openOrReuseTargetPane(
        selection: WorkspaceSidebarSelection,
        explicitTargetName: String?,
        disposition: OpenDisposition,
        widthSpec: PaneWidthSpec?,
        rootContainerWidth: CGFloat
    ) -> String {
        let trimmedTarget = explicitTargetName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyTarget = (trimmedTarget?.isEmpty == false) ? trimmedTarget : nil

        // 1. Reuse existing pane when `target` matches an open pane name or UUID.
        if let target = nonEmptyTarget, let existing = findPane(matchingTarget: target) {
            if existing.tabID != activeTabID {
                selectTab(id: existing.tabID)
            }
            navigatePane(id: existing.paneID, to: selection)
            if disposition != .backgroundTab {
                focusPane(id: existing.paneID)
            }
            if let widthSpec {
                applyVerticalSplitWidth(
                    forPaneID: existing.paneID,
                    widthSpec: widthSpec,
                    rootContainerWidth: rootContainerWidth
                )
            }
            return target
        }

        // 2. Otherwise open a new or current pane according to `disposition`.
        let resolvedPaneID: UUID
        switch disposition {
        case .currentPane, .externalApp:
            let paneID = activePaneID
            navigatePane(id: paneID, to: selection)
            resolvedPaneID = paneID
        case .split(let direction):
            let sourceID = activePaneID
            let didSplit = splitPane(
                id: sourceID,
                axis: direction.splitAxis,
                placement: direction.splitPlacement,
                opening: selection
            )
            if !didSplit {
                navigatePane(id: sourceID, to: selection)
            }
            resolvedPaneID = activePaneID
        case .newTab:
            _ = createTab(opening: selection)
            resolvedPaneID = activePaneID
        case .backgroundTab:
            let newTabID = createBackgroundTab(opening: selection)
            resolvedPaneID = tabs.first(where: { $0.id == newTabID })?.activePaneID ?? activePaneID
        case .newWindow:
            let paneID = activePaneID
            navigatePane(id: paneID, to: selection)
            resolvedPaneID = paneID
        }

        if let target = nonEmptyTarget {
            updatePane(id: resolvedPaneID) { pane in
                pane.targetName = target
            }
        }
        if let widthSpec {
            applyVerticalSplitWidth(
                forPaneID: resolvedPaneID,
                widthSpec: widthSpec,
                rootContainerWidth: rootContainerWidth
            )
        }
        return nonEmptyTarget ?? resolvedPaneID.uuidString
    }

    /// Closes any pane still showing `.pendingURI` created by a pipeline that failed or cancelled.
    func closePendingPanes(matchingTargets targets: [String]) {
        for target in targets {
            guard let found = findPane(matchingTarget: target),
                  let tab = tabs.first(where: { $0.id == found.tabID }),
                  let pane = tab.root.pane(id: found.paneID),
                  pane.selection.isPendingURI else {
                continue
            }
            closePane(id: found.paneID)
        }
    }
}
