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

/// Validates the wire values for Open URI before navigation can change pane state.
struct OpenURIArguments {
    let uri: String?
    let target: String?
    let disposition: OpenDisposition?
    let width: PaneWidthSpec?

    var hasPaneOptions: Bool { target != nil || width != nil }

    static var supportedDispositions: [OpenDisposition] {
        #if targetEnvironment(macCatalyst)
        OpenDisposition.wireDispositions
        #else
        [.currentPane]
        #endif
    }

    struct InvalidValue: LocalizedError {
        let parameter: String
        let expected: String

        var errorDescription: String? { "Invalid \(parameter): expected \(expected)." }
    }

    init(_ arguments: [String: CommandValue]) throws {
        func text(_ key: String) throws -> String? {
            guard let argument = arguments[key], argument != .null else { return nil }
            guard let value = argument.nonEmptyTrimmedString else {
                throw InvalidValue(parameter: key, expected: "nonempty text")
            }
            return value
        }

        uri = try text("uri")
        target = try text("target")
        if let requestedDisposition = try text("disposition") {
            guard let result = OpenDisposition(wireValue: requestedDisposition) else {
                throw InvalidValue(parameter: "disposition", expected: "a supported open disposition")
            }
            disposition = result
        } else {
            disposition = nil
        }

        if let rawWidth = arguments["width"], rawWidth != .null {
            let input: String?
            switch rawWidth {
            case .string, .int, .unsignedInt, .double:
                input = rawWidth.displayText
            default:
                input = nil
            }
            guard let value = PaneWidthSpec.parse(input) else {
                throw InvalidValue(parameter: "width", expected: "a positive fraction or pixel width")
            }
            width = value
        } else {
            width = nil
        }
    }
}

extension SplitNode {
    /// Returns the split ID and whether `paneID` sits in `.first` or `.second` for the
    /// nearest enclosing `.vertical` split ancestor, along with that ancestor's effective
    /// width as laid out by the enclosing vertical splits.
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
                let (firstWidth, secondWidth) = axis == .vertical
                    ? Self.resolvedChildLengths(totalLength: currentWidth, ratio: ratio, minChildLength: Self.minPaneWidth)
                    : (currentWidth, currentWidth)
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
            let usableWidth = ancestorPixelWidth - Self.dividerThickness
            if usableWidth > 0 {
                desiredFraction = px / usableWidth
            } else {
                desiredFraction = 0.4
            }
        }
        let firstChildRatio = isSecondChild ? (1.0 - desiredFraction) : desiredFraction
        return CGFloat(SplitNode.clampedRatio(Double(firstChildRatio)))
    }
}

enum PaneCommandTarget {
    case name(String)
    case handle(UUID?)

    private static let handlePrefix = "pane:"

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

    func matches(_ pane: WorkspacePaneState) -> Bool {
        switch self {
        case .name(let name): return pane.targetName?.caseInsensitiveCompare(name) == .orderedSame
        case .handle(let id): return id != nil && pane.commandTargetHandle == id
        }
    }
}

extension WorkspaceLayoutController {
    func canReuseEmptyPane(_ selection: WorkspaceSidebarSelection, opening target: WorkspaceSidebarSelection?) -> Bool {
        isSingleTabSinglePane && selection == .empty && target?.isPendingURI != true
    }

    func findPane(matchingTarget rawTarget: String) -> (tabID: UUID, paneID: UUID)? {
        guard let target = PaneCommandTarget(rawTarget) else { return nil }
        return findPane(matching: target)
    }

    private func findPane(matching target: PaneCommandTarget) -> (tabID: UUID, paneID: UUID)? {
        func match(in tab: WorkspaceTab) -> UUID? {
            tab.root.allLeaves.first(where: target.matches)?.id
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

    /// Returns the pane actually selected or created by the common in-workspace placement policy.
    func placeInWorkspace(
        _ selection: WorkspaceSidebarSelection,
        autoFocus: Bool = false,
        disposition: OpenDisposition,
        sourcePaneID: UUID?,
        availableSize: CGSize?
    ) -> UUID? {
        let paneID = sourcePaneID ?? activePaneID
        guard tabs.contains(where: { $0.root.containsPane(id: paneID) }) else { return nil }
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
        case .split(let direction):
            if !splitPane(
                id: paneID, direction: direction, opening: selection,
                autoFocus: autoFocus, availableSize: size
            ) {
                createTab(opening: selection, autoFocus: autoFocus)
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
        widthSpec: PaneWidthSpec?,
        rootContainerWidth: CGFloat,
        availableSize: CGSize? = nil,
        sourcePaneID: UUID? = nil,
        onPendingPaneCreated: (UUID) -> Void = { _ in }
    ) -> String? {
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
            if let widthSpec {
                applyVerticalSplitWidth(
                    forPaneID: existing.paneID,
                    widthSpec: widthSpec,
                    rootContainerWidth: rootContainerWidth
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
            applyVerticalSplitWidth(
                forPaneID: resolvedPaneID,
                widthSpec: widthSpec,
                rootContainerWidth: rootContainerWidth
            )
        }
        if selection.isPendingURI && resolvedPaneID != originalPaneID {
            onPendingPaneCreated(resolvedPaneID)
        }
        if let name = target?.name { return name }
        var handle = UUID()
        updatePane(id: resolvedPaneID) { pane in
            if let existing = pane.commandTargetHandle {
                handle = existing
            } else {
                pane.commandTargetHandle = handle
            }
        }
        return PaneCommandTarget.handle(handle).wireValue
    }

    /// Rolls back a pane created by the current command if it is still pending.
    func closePendingPane(id: UUID) {
        guard tabs.contains(where: { $0.root.pane(id: id)?.selection.isPendingURI == true }) else { return }
        closePane(id: id)
    }
}
