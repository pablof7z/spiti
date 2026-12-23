import SwiftUI
import UIKit

enum WorkspaceSidebarMode: Equatable {
    case fullSidebar
    case compactDrawer
    case pathMultiPicker
}

struct WorkspaceSidebarOutlineView: UIViewControllerRepresentable {
    var mode: WorkspaceSidebarMode = .fullSidebar
    var groupTitle: String = "Notes"
    let tree: [WorkspaceSidebarNode]
    var pinnedViewSummariesByPath: [String: ViewSidebarSummary] = [:]
    let pinnedItems: [WorkspaceEntrySummary]
    var assetRevisionTick: Int = 0
    var quickActionsRevisionTick: Int = 0
    var unseenPaths: Set<String> = []
    var recentlyOpenedAtByPath: [String: Date] = [:]
    var collapseWindowForDirectory: ((String) -> FolderCollapseWindow)? = nil
    var liveUpdatedAtForPath: ((String) -> Date?)? = nil
    var hasUnseenContacts: Bool = false
    var folderIconImage: ((String) -> UIImage?)? = nil
    var noteIconImage: ((String, String?) -> UIImage?)? = nil
    var quickActionsForPath: ((String) -> [ResolvedPathQuickAction])? = nil
    @Binding var selection: WorkspaceSidebarSelection?
    @Binding var expandedNodeIDs: Set<String>
    var scrollToSelectionToken: Int = 0
    var selectedFilterPaths: Set<String> = []
    var projectionKind: WorkspaceSidebarTree.SidebarProjectionKind = .vaultRoot(hoistRootPath: nil)
    var emptyRootsLayoutName: String? = nil
    var onAddRootsForEmptyLayout: (() -> Void)? = nil
    var onSwitchToDefaultLayout: (() -> Void)? = nil
    var customLayoutsForMenu: [WorkspaceLayoutDefinition] = []
    var onAddFolderToLayout: ((String, WorkspaceLayoutID) -> Void)? = nil
    var onOpenFolderInNewLayout: ((String) -> Void)? = nil
    var onToggleFilterPath: ((String) -> Void)? = nil
    var hoistRootPath: String? = nil
    var onSelectHoistRoot: ((String?) -> Void)? = nil
    let onSelect: (WorkspaceSidebarSelection) -> Void
    let onOpenPinned: (WorkspaceEntrySummary) -> Void
    let onSetPinned: (String, Bool) -> Void
    let onCreateNote: (String) -> Void
    var onCreateContact: ((String) -> Void)? = nil
    var onCreateView: ((String) -> Void)? = nil
    let onDeleteNotes: ([String]) -> Void
    let onMoveNode: (WorkspaceSidebarNode, String, String?) -> Void
    var onMarkSeen: (([String]) -> Void)? = nil
    var onOpenAppearance: ((String, String) -> Void)? = nil
    var onRunQuickAction: ((ResolvedPathQuickAction) -> Void)? = nil
    var onOpenWithDisposition: ((WorkspaceSidebarSelection, OpenDisposition) -> Void)? = nil
    var pathCatalog: LogicalPathCatalog? = nil
    var extraContentInsets: UIEdgeInsets = .zero
    #if targetEnvironment(macCatalyst)
    @Environment(\.navigationHoverPreview) private var hoverPreview
    #endif

    func makeUIViewController(context: Context) -> WorkspaceSidebarOutlineController {
        let controller = WorkspaceSidebarOutlineController()
        controller.onSelect = onSelect
        controller.onToggleFilterPath = onToggleFilterPath
        controller.onSelectHoistRoot = onSelectHoistRoot
        controller.onOpenPinned = onOpenPinned
        controller.onSetPinned = onSetPinned
        controller.onCreateNote = onCreateNote
        controller.onCreateContact = onCreateContact
        controller.onCreateView = onCreateView
        controller.onDeleteNotes = onDeleteNotes
        controller.onMoveNode = onMoveNode
        controller.onMarkSeen = onMarkSeen
        controller.onOpenAppearance = onOpenAppearance
        controller.onRunQuickAction = onRunQuickAction
        controller.onOpenWithDisposition = onOpenWithDisposition
        controller.pathCatalog = pathCatalog
        #if targetEnvironment(macCatalyst)
        controller.hoverPreview = hoverPreview
        #endif
        controller.onAddRootsForEmptyLayout = onAddRootsForEmptyLayout
        controller.onSwitchToDefaultLayout = onSwitchToDefaultLayout
        controller.onAddFolderToLayout = onAddFolderToLayout
        controller.onOpenFolderInNewLayout = onOpenFolderInNewLayout
        controller.customLayoutsForMenu = customLayoutsForMenu
        controller.onExpandedChange = { updated in
            if expandedNodeIDs != updated {
                expandedNodeIDs = updated
            }
        }
        controller.folderIconImage = folderIconImage
        controller.noteIconImage = noteIconImage
        controller.quickActionsForPath = quickActionsForPath
        controller.collapseWindowForDirectory = collapseWindowForDirectory
        controller.liveUpdatedAtForPath = liveUpdatedAtForPath
        controller.update(
            mode: mode,
            groupTitle: groupTitle,
            tree: tree,
            pinnedViewSummariesByPath: pinnedViewSummariesByPath,
            pinnedItems: pinnedItems,
            assetRevisionTick: assetRevisionTick,
            quickActionsRevisionTick: quickActionsRevisionTick,
            unseenPaths: unseenPaths,
            recentlyOpenedAtByPath: recentlyOpenedAtByPath,
            selection: selection,
            expandedNodeIDs: expandedNodeIDs,
            scrollToSelectionToken: scrollToSelectionToken,
            selectedFilterPaths: selectedFilterPaths,
            projectionKind: projectionKind,
            emptyRootsLayoutName: emptyRootsLayoutName,
            hoistRootPath: hoistRootPath,
            extraContentInsets: extraContentInsets
        )
        return controller
    }

    func updateUIViewController(_ controller: WorkspaceSidebarOutlineController, context: Context) {
        controller.onSelect = onSelect
        controller.onToggleFilterPath = onToggleFilterPath
        controller.onSelectHoistRoot = onSelectHoistRoot
        controller.onOpenPinned = onOpenPinned
        controller.onSetPinned = onSetPinned
        controller.onCreateNote = onCreateNote
        controller.onCreateContact = onCreateContact
        controller.onCreateView = onCreateView
        controller.onDeleteNotes = onDeleteNotes
        controller.onMoveNode = onMoveNode
        controller.onMarkSeen = onMarkSeen
        controller.onOpenAppearance = onOpenAppearance
        controller.onRunQuickAction = onRunQuickAction
        controller.onOpenWithDisposition = onOpenWithDisposition
        controller.pathCatalog = pathCatalog
        #if targetEnvironment(macCatalyst)
        controller.hoverPreview = hoverPreview
        #endif
        controller.onAddRootsForEmptyLayout = onAddRootsForEmptyLayout
        controller.onSwitchToDefaultLayout = onSwitchToDefaultLayout
        controller.onAddFolderToLayout = onAddFolderToLayout
        controller.onOpenFolderInNewLayout = onOpenFolderInNewLayout
        controller.customLayoutsForMenu = customLayoutsForMenu
        controller.folderIconImage = folderIconImage
        controller.noteIconImage = noteIconImage
        controller.quickActionsForPath = quickActionsForPath
        controller.collapseWindowForDirectory = collapseWindowForDirectory
        controller.liveUpdatedAtForPath = liveUpdatedAtForPath
        controller.onExpandedChange = { updated in
            if expandedNodeIDs != updated {
                expandedNodeIDs = updated
            }
        }
        controller.update(
            mode: mode,
            groupTitle: groupTitle,
            tree: tree,
            pinnedViewSummariesByPath: pinnedViewSummariesByPath,
            pinnedItems: pinnedItems,
            assetRevisionTick: assetRevisionTick,
            quickActionsRevisionTick: quickActionsRevisionTick,
            unseenPaths: unseenPaths,
            recentlyOpenedAtByPath: recentlyOpenedAtByPath,
            selection: selection,
            expandedNodeIDs: expandedNodeIDs,
            scrollToSelectionToken: scrollToSelectionToken,
            selectedFilterPaths: selectedFilterPaths,
            projectionKind: projectionKind,
            emptyRootsLayoutName: emptyRootsLayoutName,
            hoistRootPath: hoistRootPath,
            extraContentInsets: extraContentInsets
        )
    }
}

private final class ModifierFlagsTrackingGestureRecognizer: UIGestureRecognizer {
    var latestModifierFlags: UIKeyModifierFlags = []

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        latestModifierFlags = event.modifierFlags
        state = .failed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        latestModifierFlags = event.modifierFlags
        state = .failed
    }
}

enum WorkspaceSidebarDropTargetKind: Equatable {
    case topNonHome
    case home
    case pinnedSection
    case note(WorkspaceSidebarNode)
    case notesEmptyArea
    case outsideDropArea
}

enum WorkspaceSidebarDropPayload: Equatable {
    case notes([WorkspaceSidebarNode])
    case pinned([String])
}

enum WorkspaceSidebarDropDecision: Equatable {
    case pin(paths: [String])
    case unpin(paths: [String])
    case move(node: WorkspaceSidebarNode, toDirectory: String, targetNodeID: String?)
}

enum WorkspaceSidebarDropLogic {
    static func decide(
        payload: WorkspaceSidebarDropPayload,
        target: WorkspaceSidebarDropTargetKind,
        pinnedPathsLower: Set<String>,
        notesRootDirectory: String? = "",
        notesRootNodeID: String? = nil
    ) -> WorkspaceSidebarDropDecision? {
        switch payload {
        case .notes(let nodes):
            guard !nodes.isEmpty else { return nil }
            switch target {
            case .pinnedSection:
                var seen = Set<String>()
                let unpinned = nodes.map(\.notePath).filter { path in
                    let lower = path.lowercased()
                    return !pinnedPathsLower.contains(lower) && seen.insert(lower).inserted
                }
                return unpinned.isEmpty ? nil : .pin(paths: unpinned)

            case .home:
                guard nodes.count == 1, let source = nodes.first,
                      WorkspaceSidebarTree.canMove(node: source, toDirectory: "") else {
                    return nil
                }
                return .move(node: source, toDirectory: "", targetNodeID: nil)

            case .notesEmptyArea:
                guard let notesRootDirectory,
                      nodes.count == 1, let source = nodes.first,
                      WorkspaceSidebarTree.canMove(node: source, toDirectory: notesRootDirectory) else {
                    return nil
                }
                return .move(node: source, toDirectory: notesRootDirectory, targetNodeID: notesRootNodeID)

            case .note(let targetNode):
                guard nodes.count == 1, let source = nodes.first,
                      WorkspaceSidebarTree.canMove(node: source, toDirectory: targetNode.childDirectory) else {
                    return nil
                }
                return .move(node: source, toDirectory: targetNode.childDirectory, targetNodeID: targetNode.id)

            case .topNonHome, .outsideDropArea:
                return nil
            }

        case .pinned(let paths):
            var seen = Set<String>()
            let existingPinned = paths.filter { path in
                let lower = path.lowercased()
                return pinnedPathsLower.contains(lower) && seen.insert(lower).inserted
            }
            guard !existingPinned.isEmpty else { return nil }
            switch target {
            case .note, .notesEmptyArea:
                return .unpin(paths: existingPinned)
            case .home, .topNonHome, .pinnedSection, .outsideDropArea:
                return nil
            }
        }
    }
}

private enum SidebarDragItem {
    case note(WorkspaceSidebarNode)
    case pinned(String)
}

struct SidebarTreeGuideRow: Equatable {
    let itemIndex: Int
    let depth: Int
    let frame: CGRect
    let isSelected: Bool
}

struct SidebarTreeGuideSegment: Equatable {
    let level: Int
    let minY: CGFloat
    let maxY: CGFloat
}

struct SidebarTreeGuideMetrics: Equatable {
    let baseLeading: CGFloat
    let firstGuideOffsetFromLeading: CGFloat
    let indentStep: CGFloat
    let capInset: CGFloat
    let selectedCornerRadius: CGFloat

    var firstGuideX: CGFloat {
        baseLeading + firstGuideOffsetFromLeading
    }

    func unreadDotLeading(
        forDepth depth: Int,
        dotDiameter: CGFloat,
        gapToIcon: CGFloat = 5.5
    ) -> CGFloat {
        max(2, baseLeading + CGFloat(max(depth, 0)) * indentStep - gapToIcon - dotDiameter)
    }
}

enum SidebarTreeGuideGeometry {
    static func computeSegments(
        visibleRows: [SidebarTreeGuideRow],
        previousRowDepth: Int,
        nextRowDepth: Int,
        viewportMinY: CGFloat,
        viewportMaxY: CGFloat,
        capInset: CGFloat
    ) -> [SidebarTreeGuideSegment] {
        guard !visibleRows.isEmpty else { return [] }
        let sorted = visibleRows.sorted { $0.itemIndex < $1.itemIndex }
        let maxDepth = sorted.reduce(0) { max($0, $1.depth) }
        guard maxDepth > 0 else { return [] }

        var segments: [SidebarTreeGuideSegment] = []

        for level in 0..<maxDepth {
            var isOpen = false
            var runStartY: CGFloat = 0
            var runEndY: CGFloat = 0
            var runExtendsAbove = false
            var runExtendsBelow = false
            var lastItemIndex = -2

            func flushRun() {
                guard isOpen else { return }
                let rawStart = runExtendsAbove ? min(runStartY, viewportMinY) : runStartY
                let rawEnd = runExtendsBelow ? max(runEndY, viewportMaxY) : runEndY
                let topInset = runExtendsAbove ? 0 : capInset
                let bottomInset = runExtendsBelow ? 0 : capInset
                let insetStart = rawStart + topInset
                let insetEnd = rawEnd - bottomInset
                if insetEnd > insetStart {
                    segments.append(SidebarTreeGuideSegment(level: level, minY: insetStart, maxY: insetEnd))
                } else if rawEnd > rawStart {
                    segments.append(SidebarTreeGuideSegment(level: level, minY: rawStart, maxY: rawEnd))
                }
                isOpen = false
            }

            for (idx, row) in sorted.enumerated() {
                if row.depth > level {
                    if !isOpen || row.itemIndex != lastItemIndex + 1 {
                        flushRun()
                        isOpen = true
                        runStartY = row.frame.minY
                        runEndY = row.frame.maxY
                        runExtendsAbove = (idx == 0 && previousRowDepth > level)
                        runExtendsBelow = (idx == sorted.count - 1 && nextRowDepth > level)
                    } else {
                        runEndY = max(runEndY, row.frame.maxY)
                        if idx == sorted.count - 1 && nextRowDepth > level {
                            runExtendsBelow = true
                        }
                    }
                    lastItemIndex = row.itemIndex
                } else {
                    flushRun()
                }
            }
            flushRun()
        }

        return segments
    }
}

private final class SidebarTreeGuidesOverlayView: UIView {
    struct RenderState: Equatable {
        let segments: [SidebarTreeGuideSegment]
        let selectedRects: [CGRect]
        let selectedCornerRadius: CGFloat
        let referenceCellMinX: CGFloat
        let referenceCellMaxX: CGFloat
        let firstGuideX: CGFloat
        let guideStep: CGFloat
        let viewportOrigin: CGPoint
        let viewportSize: CGSize
        let interfaceStyle: UIUserInterfaceStyle
        let accessibilityContrast: UIAccessibilityContrast

        static let empty = RenderState(
            segments: [],
            selectedRects: [],
            selectedCornerRadius: 6,
            referenceCellMinX: 0,
            referenceCellMaxX: 0,
            firstGuideX: 0,
            guideStep: 18,
            viewportOrigin: .zero,
            viewportSize: .zero,
            interfaceStyle: .unspecified,
            accessibilityContrast: .unspecified
        )
    }

    private static let treeGuideColor = UIColor { traitCollection in
        let highContrast = (traitCollection.accessibilityContrast == .high)
        if traitCollection.userInterfaceStyle == .dark {
            return UIColor.white.withAlphaComponent(highContrast ? 0.24 : 0.11)
        } else {
            return UIColor.black.withAlphaComponent(highContrast ? 0.22 : 0.09)
        }
    }

    private static let selectedTreeGuideColor = UIColor { traits in
        let base = UIColor.label.resolvedColor(with: traits)
        let alpha: CGFloat = traits.accessibilityContrast == .high ? 0.22 : 0.14
        return base.withAlphaComponent(alpha)
    }

    private var renderState: RenderState = .empty

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
        layer.zPosition = 1
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(state: RenderState) {
        guard renderState != state else { return }
        renderState = state
        isHidden = state.segments.isEmpty
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard !renderState.segments.isEmpty, let ctx = UIGraphicsGetCurrentContext() else { return }
        let isRTL = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let scale = max(traitCollection.displayScale, 1)
        let lineWidth: CGFloat = 1.0

        let lineRects: [CGRect] = renderState.segments.compactMap { segment in
            let rawXInCollection = isRTL
                ? (renderState.referenceCellMaxX - renderState.firstGuideX - CGFloat(segment.level) * renderState.guideStep - lineWidth)
                : (renderState.referenceCellMinX + renderState.firstGuideX + CGFloat(segment.level) * renderState.guideStep)
            let localRawX = rawXInCollection - renderState.viewportOrigin.x
            let alignedX = (localRawX * scale).rounded() / scale
            let localMinY = ((segment.minY - renderState.viewportOrigin.y) * scale).rounded() / scale
            let localMaxY = ((segment.maxY - renderState.viewportOrigin.y) * scale).rounded() / scale
            let height = localMaxY - localMinY
            guard height > 0 else { return nil }
            return CGRect(x: alignedX, y: localMinY, width: lineWidth, height: height)
        }
        guard !lineRects.isEmpty else { return }

        let localSelectedRects = renderState.selectedRects.map {
            $0.offsetBy(dx: -renderState.viewportOrigin.x, dy: -renderState.viewportOrigin.y)
        }

        let normalColor = Self.treeGuideColor.resolvedColor(with: traitCollection)
        ctx.saveGState()
        if !localSelectedRects.isEmpty {
            let maskPath = UIBezierPath(rect: bounds)
            for selRect in localSelectedRects {
                maskPath.append(UIBezierPath(roundedRect: selRect, cornerRadius: renderState.selectedCornerRadius))
            }
            ctx.addPath(maskPath.cgPath)
            ctx.clip(using: .evenOdd)
        }
        ctx.setFillColor(normalColor.cgColor)
        for lineRect in lineRects {
            ctx.fill(lineRect)
        }
        ctx.restoreGState()

        if !localSelectedRects.isEmpty {
            ctx.saveGState()
            let selectedClipPath = UIBezierPath()
            for selRect in localSelectedRects {
                selectedClipPath.append(UIBezierPath(roundedRect: selRect, cornerRadius: renderState.selectedCornerRadius))
            }
            ctx.addPath(selectedClipPath.cgPath)
            ctx.clip()
            ctx.setFillColor(Self.selectedTreeGuideColor.cgColor)
            for lineRect in lineRects {
                ctx.fill(lineRect)
            }
            ctx.restoreGState()
        }
    }
}

private final class SidebarTreeCollectionView: UICollectionView {
    var onLayoutDidUpdate: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayoutDidUpdate?()
    }
}

private final class SidebarDisclosureButton: UIButton {
    var intrinsicSizeOverride: CGSize = CGSize(width: 24, height: 24) {
        didSet {
            if oldValue != intrinsicSizeOverride {
                invalidateIntrinsicContentSize()
            }
        }
    }

    override var intrinsicContentSize: CGSize { intrinsicSizeOverride }
}

final class WorkspaceSidebarTreeCell: UICollectionViewListCell {
    private let disclosureButton = SidebarDisclosureButton(type: .system)
    private var onDisclosureTap: (() -> Void)?
    private var hasDisclosureAccessory = false
    private var lastDisclosureButtonSize: CGSize = .zero

    private(set) var treeGuideDepth: Int = 0
    var hasTrailingDisclosureCaret: Bool { hasDisclosureAccessory }
    var disclosureButtonForTesting: UIButton? { hasDisclosureAccessory ? disclosureButton : nil }
    var unreadDotFrameForTesting: CGRect? { unreadDot.isHidden ? nil : unreadDot.frame }

    static let unreadDotDiameter = WorkspaceUnreadBadgeView.diameter

    private let unreadDot = WorkspaceUnreadBadgeView()
    private var unreadDotLeadingConstraint: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        disclosureButton.contentHorizontalAlignment = .trailing
        disclosureButton.addTarget(self, action: #selector(handleDisclosureTap), for: .touchUpInside)

        let dotDiameter = Self.unreadDotDiameter
        unreadDot.isHidden = true
        unreadDot.translatesAutoresizingMaskIntoConstraints = false
        // UIKit replaces the configured content view. Keep the dot in the cell's leading gutter for its nested level.
        addSubview(unreadDot)
        let leadingConstraint = unreadDot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5.5)
        unreadDotLeadingConstraint = leadingConstraint
        NSLayoutConstraint.activate([
            leadingConstraint,
            unreadDot.centerYAnchor.constraint(equalTo: centerYAnchor),
            unreadDot.widthAnchor.constraint(equalToConstant: dotDiameter),
            unreadDot.heightAnchor.constraint(equalTo: unreadDot.widthAnchor),
        ])
    }

    func setUnread(_ isUnread: Bool, leadingOffset: CGFloat? = nil) {
        if let leadingOffset, unreadDotLeadingConstraint?.constant != leadingOffset {
            unreadDotLeadingConstraint?.constant = leadingOffset
        }
        unreadDot.isHidden = !isUnread
        if isUnread {
            bringSubviewToFront(unreadDot)
        }
    }

    private let pickerCheckmarkView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode = .center
        iv.isUserInteractionEnabled = false
        iv.isAccessibilityElement = false
        return iv
    }()
    private struct DisclosureAccessoryKey: Equatable {
        let isVisible: Bool
        let isExpanded: Bool
        let title: String
        let notePath: String
        let isSelected: Bool
        let isAccessibility: Bool
    }

    private var isPickerAccessoryMode = false
    private var lastPickerSelected = false
    private var lastMatchingCount: Int?
    private var lastMatchingCountCategory: UIContentSizeCategory?
    private var lastDisclosureKey: DisclosureAccessoryKey?

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handleDisclosureTap() {
        onDisclosureTap?()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        treeGuideDepth = 0
        onDisclosureTap = nil
        hasDisclosureAccessory = false
        lastDisclosureButtonSize = .zero
        setUnread(false)
        isPickerAccessoryMode = false
        lastPickerSelected = false
        lastMatchingCount = nil
        lastMatchingCountCategory = nil
        lastDisclosureKey = nil
        accessories = []
        accessibilityValue = nil
        accessibilityCustomActions = nil
    }

    func setTreeGuideDepth(_ depth: Int) {
        treeGuideDepth = depth
    }

    func configureMatchingCount(_ count: Int?) {
        guard let count else {
            clearAccessories()
            return
        }
        let category = traitCollection.preferredContentSizeCategory
        if lastMatchingCount == count,
           lastMatchingCountCategory == category,
           !hasDisclosureAccessory,
           !isPickerAccessoryMode,
           !accessories.isEmpty {
            return
        }
        lastDisclosureKey = nil
        hasDisclosureAccessory = false
        isPickerAccessoryMode = false
        lastMatchingCount = count
        lastMatchingCountCategory = category

        let font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .monospacedDigitSystemFont(ofSize: 13, weight: .regular),
            compatibleWith: traitCollection
        )
        let options = UICellAccessory.LabelOptions(
            tintColor: .secondaryLabel,
            font: font,
            adjustsFontForContentSizeCategory: false
        )
        accessories = [.label(text: "\(count)", options: options)]
    }

    func clearAccessories() {
        if !hasDisclosureAccessory,
           !isPickerAccessoryMode,
           lastMatchingCount == nil,
           lastDisclosureKey == nil,
           accessories.isEmpty {
            onDisclosureTap = nil
            return
        }
        onDisclosureTap = nil
        hasDisclosureAccessory = false
        isPickerAccessoryMode = false
        lastMatchingCount = nil
        lastMatchingCountCategory = nil
        lastDisclosureKey = nil
        if !accessories.isEmpty {
            accessories = []
        }
    }

    func configurePickerAccessories(
        isSelected: Bool,
        hasChildren: Bool,
        isExpanded: Bool,
        title: String,
        notePath: String,
        isAccessibility: Bool,
        onDisclosureTap: @escaping () -> Void
    ) {
        let checkPointSize: CGFloat = isAccessibility ? 20 : 18
        let checkConfig = UIImage.SymbolConfiguration(pointSize: checkPointSize, weight: isSelected ? .semibold : .regular)
        let symbolName = isSelected ? "checkmark.circle.fill" : "circle"
        let tintColor = isSelected ? UIColor.label : UIColor.tertiaryLabel
        pickerCheckmarkView.image = UIImage(systemName: symbolName, withConfiguration: checkConfig)?
            .withTintColor(tintColor, renderingMode: .alwaysOriginal)
        let checkWidth: CGFloat = isAccessibility ? 28 : 24
        pickerCheckmarkView.frame = CGRect(x: 0, y: 0, width: checkWidth, height: checkWidth)

        var checkAccessoryConfig = UICellAccessory.CustomViewConfiguration(
            customView: pickerCheckmarkView,
            placement: .trailing(displayed: .always)
        )
        checkAccessoryConfig.maintainsFixedSize = true
        checkAccessoryConfig.reservedLayoutWidth = .custom(checkWidth)

        if hasChildren {
            self.onDisclosureTap = onDisclosureTap
            let pointSize: CGFloat
            let buttonSize: CGSize
            let trailingInset: CGFloat
            #if targetEnvironment(macCatalyst)
            if isAccessibility {
                pointSize = 14
                buttonSize = CGSize(width: 28, height: 28)
                trailingInset = 2
            } else {
                pointSize = 10
                buttonSize = CGSize(width: 20, height: 22)
                trailingInset = 2
            }
            #else
            if isAccessibility {
                pointSize = 16
                buttonSize = CGSize(width: 44, height: 44)
                trailingInset = 4
            } else {
                pointSize = 12
                buttonSize = CGSize(width: 44, height: 44)
                trailingInset = 4
            }
            #endif

            disclosureButton.intrinsicSizeOverride = buttonSize
            if disclosureButton.bounds.size != buttonSize {
                disclosureButton.bounds = CGRect(origin: .zero, size: buttonSize)
            }
            let caretConfigSym = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            let caretSymbol = isExpanded ? "chevron.down" : "chevron.forward"
            let caretColor = isSelected ? UIColor.secondaryLabel : UIColor.tertiaryLabel
            var btnConfig = UIButton.Configuration.plain()
            btnConfig.image = UIImage(systemName: caretSymbol, withConfiguration: caretConfigSym)?
                .withTintColor(caretColor, renderingMode: .alwaysOriginal)
            btnConfig.baseForegroundColor = caretColor
            btnConfig.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: trailingInset)
            disclosureButton.tintColor = caretColor
            disclosureButton.configuration = btnConfig
            disclosureButton.accessibilityIdentifier = "picker-disclosure-\(notePath)"
            disclosureButton.accessibilityLabel = isExpanded ? "Collapse \(title)" : "Expand \(title)"
            disclosureButton.accessibilityValue = isExpanded ? "Expanded" : "Collapsed"

            if !isPickerAccessoryMode || !hasDisclosureAccessory || lastDisclosureButtonSize != buttonSize || lastPickerSelected != isSelected {
                var caretAccessoryConfig = UICellAccessory.CustomViewConfiguration(
                    customView: disclosureButton,
                    placement: .trailing(displayed: .always)
                )
                caretAccessoryConfig.maintainsFixedSize = true
                caretAccessoryConfig.reservedLayoutWidth = .custom(buttonSize.width)
                accessories = [
                    .customView(configuration: checkAccessoryConfig),
                    .customView(configuration: caretAccessoryConfig),
                ]
                hasDisclosureAccessory = true
                lastDisclosureButtonSize = buttonSize
            }
        } else {
            self.onDisclosureTap = nil
            if !isPickerAccessoryMode || hasDisclosureAccessory || lastPickerSelected != isSelected {
                accessories = [.customView(configuration: checkAccessoryConfig)]
                hasDisclosureAccessory = false
            }
        }
        isPickerAccessoryMode = true
        lastPickerSelected = isSelected
    }

    func configureDisclosureCaret(
        isVisible: Bool,
        isExpanded: Bool,
        title: String,
        notePath: String,
        isSelected: Bool,
        isAccessibility: Bool,
        onTap: @escaping () -> Void
    ) {
        defer { isPickerAccessoryMode = false }
        guard isVisible else {
            clearAccessories()
            return
        }

        let nextKey = DisclosureAccessoryKey(
            isVisible: isVisible,
            isExpanded: isExpanded,
            title: title,
            notePath: notePath,
            isSelected: isSelected,
            isAccessibility: isAccessibility
        )
        if !isPickerAccessoryMode,
           lastMatchingCount == nil,
           lastDisclosureKey == nextKey {
            onDisclosureTap = onTap
            return
        }
        lastMatchingCount = nil
        lastMatchingCountCategory = nil
        lastDisclosureKey = nextKey

        let pointSize: CGFloat
        let buttonSize: CGSize
        let trailingInset: CGFloat
        #if targetEnvironment(macCatalyst)
        if isAccessibility {
            pointSize = 14
            buttonSize = CGSize(width: 28, height: 28)
            trailingInset = 2
        } else {
            pointSize = 10
            buttonSize = CGSize(width: 20, height: 22)
            trailingInset = 2
        }
        #else
        if isAccessibility {
            pointSize = 16
            buttonSize = CGSize(width: 44, height: 44)
            trailingInset = 4
        } else {
            pointSize = 12
            buttonSize = CGSize(width: 44, height: 44)
            trailingInset = 4
        }
        #endif

        let iconColor = isSelected ? UIColor.secondaryLabel : UIColor.tertiaryLabel
        onDisclosureTap = onTap
        disclosureButton.intrinsicSizeOverride = buttonSize
        if disclosureButton.bounds.size != buttonSize {
            disclosureButton.bounds = CGRect(origin: .zero, size: buttonSize)
        }
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        let symbolName = isExpanded ? "chevron.down" : "chevron.forward"
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbolName, withConfiguration: symbolConfig)?
            .withTintColor(iconColor, renderingMode: .alwaysOriginal)
        config.baseForegroundColor = iconColor
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: trailingInset)
        disclosureButton.tintColor = iconColor
        disclosureButton.configuration = config
        disclosureButton.accessibilityIdentifier = "sidebar-disclosure-\(notePath)"
        disclosureButton.accessibilityLabel = isExpanded ? "Collapse \(title)" : "Expand \(title)"
        disclosureButton.accessibilityValue = isExpanded ? "Expanded" : "Collapsed"

        var caretConfig = UICellAccessory.CustomViewConfiguration(
            customView: disclosureButton,
            placement: .trailing(displayed: .always)
        )
        caretConfig.maintainsFixedSize = true
        caretConfig.reservedLayoutWidth = .custom(buttonSize.width)

        let needsAccessoryRebuild = isPickerAccessoryMode
            || !hasDisclosureAccessory
            || lastDisclosureButtonSize != buttonSize

        if needsAccessoryRebuild {
            accessories = [.customView(configuration: caretConfig)]
            hasDisclosureAccessory = true
            lastDisclosureButtonSize = buttonSize
        }
    }
}

private struct SidebarHoistedRootHeader: Hashable {
    let groupTitle: String
    let title: String
    let notePath: String
    let icon: String?
    let iconImage: UIImage?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.groupTitle == rhs.groupTitle
            && lhs.title == rhs.title
            && lhs.notePath == rhs.notePath
            && lhs.icon == rhs.icon
            && (lhs.iconImage === rhs.iconImage)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(groupTitle)
        hasher.combine(title)
        hasher.combine(notePath)
        hasher.combine(icon)
        hasher.combine(iconImage.map(ObjectIdentifier.init))
    }
}

private struct SidebarBreadcrumbHeaderConfiguration: UIContentConfiguration, Hashable {
    let plainText: String?
    let plainSystemImage: String?
    let isAccentHighlighted: Bool
    let hoistedRoot: SidebarHoistedRootHeader?
    let leadingInset: CGFloat
    let isAccessibility: Bool
    let onDeHoist: () -> Void
    let onOpenHoistRoot: (String) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.plainText == rhs.plainText
            && lhs.plainSystemImage == rhs.plainSystemImage
            && lhs.isAccentHighlighted == rhs.isAccentHighlighted
            && lhs.hoistedRoot == rhs.hoistedRoot
            && abs(lhs.leadingInset - rhs.leadingInset) < 0.5
            && lhs.isAccessibility == rhs.isAccessibility
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(plainText)
        hasher.combine(plainSystemImage)
        hasher.combine(isAccentHighlighted)
        hasher.combine(hoistedRoot)
        hasher.combine(Int(leadingInset.rounded()))
        hasher.combine(isAccessibility)
    }

    func makeContentView() -> UIView & UIContentView {
        SidebarBreadcrumbHeaderContentView(configuration: self)
    }

    func updated(for state: UIConfigurationState) -> Self {
        self
    }
}

private final class SidebarBreadcrumbHeaderContentView: UIView, UIContentView {
    var configuration: UIContentConfiguration {
        didSet {
            guard let config = configuration as? SidebarBreadcrumbHeaderConfiguration else { return }
            apply(config)
        }
    }

    private let plainStackView = UIStackView()
    private let plainImageView = UIImageView()
    private let plainTitleLabel = UILabel()

    private let hoistedBreadcrumbStack = UIStackView()
    private let groupBreadcrumbButton = UIButton(type: .system)
    private let breadcrumbChevronImageView = UIImageView()
    private let hoistedRootButton = UIButton(type: .custom)
    private let hoistedContentStack = UIStackView()
    private let hoistedIconImageView = UIImageView()
    private let hoistedEmojiLabel = UILabel()
    private let hoistedTitleLabel = UILabel()

    private var plainLeadingConstraint: NSLayoutConstraint?
    private var hoistedLeadingConstraint: NSLayoutConstraint?
    private var hoistedIconWidthConstraint: NSLayoutConstraint?
    private var hoistedIconHeightConstraint: NSLayoutConstraint?
    private var lastAppliedConfig: SidebarBreadcrumbHeaderConfiguration?
    private var activeHoistRootPath: String?
    private var onDeHoist: (() -> Void)?
    private var onOpenHoistRoot: ((String) -> Void)?

    init(configuration: SidebarBreadcrumbHeaderConfiguration) {
        self.configuration = configuration
        super.init(frame: .zero)
        configureViews()
        apply(configuration)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureViews() {
        plainStackView.translatesAutoresizingMaskIntoConstraints = false
        plainStackView.axis = .horizontal
        plainStackView.alignment = .center
        plainStackView.spacing = 5
        plainImageView.contentMode = .scaleAspectFit
        plainImageView.isAccessibilityElement = false
        plainTitleLabel.adjustsFontForContentSizeCategory = true
        plainTitleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        plainStackView.addArrangedSubview(plainImageView)
        plainStackView.addArrangedSubview(plainTitleLabel)
        addSubview(plainStackView)

        hoistedBreadcrumbStack.translatesAutoresizingMaskIntoConstraints = false
        hoistedBreadcrumbStack.axis = .horizontal
        hoistedBreadcrumbStack.alignment = .center
        hoistedBreadcrumbStack.spacing = 4
        addSubview(hoistedBreadcrumbStack)

        groupBreadcrumbButton.translatesAutoresizingMaskIntoConstraints = false
        groupBreadcrumbButton.tintColor = .secondaryLabel
        groupBreadcrumbButton.titleLabel?.lineBreakMode = .byTruncatingTail
        groupBreadcrumbButton.titleLabel?.adjustsFontForContentSizeCategory = true
        groupBreadcrumbButton.contentHorizontalAlignment = .leading
        groupBreadcrumbButton.setContentHuggingPriority(.required, for: .horizontal)
        groupBreadcrumbButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        groupBreadcrumbButton.addTarget(self, action: #selector(handleDeHoistTap), for: .touchUpInside)
        groupBreadcrumbButton.accessibilityIdentifier = "sidebar-hoist-breadcrumb-root"
        #if targetEnvironment(macCatalyst)
        groupBreadcrumbButton.isPointerInteractionEnabled = true
        #endif

        breadcrumbChevronImageView.translatesAutoresizingMaskIntoConstraints = false
        breadcrumbChevronImageView.contentMode = .scaleAspectFit
        breadcrumbChevronImageView.tintColor = .tertiaryLabel
        breadcrumbChevronImageView.isAccessibilityElement = false
        breadcrumbChevronImageView.setContentHuggingPriority(.required, for: .horizontal)
        breadcrumbChevronImageView.setContentCompressionResistancePriority(.required, for: .horizontal)

        hoistedRootButton.translatesAutoresizingMaskIntoConstraints = false
        hoistedRootButton.addTarget(self, action: #selector(handleHoistedRootTap), for: .touchUpInside)
        hoistedRootButton.addTarget(self, action: #selector(handleHoistedTouchDown), for: [.touchDown, .touchDragEnter])
        hoistedRootButton.addTarget(self, action: #selector(handleHoistedTouchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        hoistedRootButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        #if targetEnvironment(macCatalyst)
        hoistedRootButton.isPointerInteractionEnabled = true
        #endif

        hoistedContentStack.translatesAutoresizingMaskIntoConstraints = false
        hoistedContentStack.axis = .horizontal
        hoistedContentStack.alignment = .center
        hoistedContentStack.spacing = 5
        hoistedContentStack.isUserInteractionEnabled = false

        hoistedIconImageView.translatesAutoresizingMaskIntoConstraints = false
        hoistedIconImageView.contentMode = .scaleAspectFit
        hoistedIconImageView.isAccessibilityElement = false
        hoistedIconImageView.setContentHuggingPriority(.required, for: .horizontal)
        hoistedIconImageView.setContentCompressionResistancePriority(.required, for: .horizontal)

        hoistedEmojiLabel.translatesAutoresizingMaskIntoConstraints = false
        hoistedEmojiLabel.isAccessibilityElement = false
        hoistedEmojiLabel.setContentHuggingPriority(.required, for: .horizontal)
        hoistedEmojiLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        hoistedTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        hoistedTitleLabel.textColor = .label
        hoistedTitleLabel.lineBreakMode = .byTruncatingTail
        hoistedTitleLabel.adjustsFontForContentSizeCategory = true
        hoistedTitleLabel.isAccessibilityElement = false
        hoistedTitleLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        hoistedContentStack.addArrangedSubview(hoistedIconImageView)
        hoistedContentStack.addArrangedSubview(hoistedEmojiLabel)
        hoistedContentStack.addArrangedSubview(hoistedTitleLabel)
        hoistedRootButton.addSubview(hoistedContentStack)

        hoistedBreadcrumbStack.addArrangedSubview(groupBreadcrumbButton)
        hoistedBreadcrumbStack.addArrangedSubview(breadcrumbChevronImageView)
        hoistedBreadcrumbStack.addArrangedSubview(hoistedRootButton)

        #if targetEnvironment(macCatalyst)
        let plainTopPad: CGFloat = 5
        let plainBottomPad: CGFloat = 2
        let hoistedTopPad: CGFloat = 6
        let hoistedBottomPad: CGFloat = 4
        #else
        let plainTopPad: CGFloat = 4
        let plainBottomPad: CGFloat = 4
        let hoistedTopPad: CGFloat = 6
        let hoistedBottomPad: CGFloat = 6
        #endif

        let plainLeading = plainStackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8)
        plainLeadingConstraint = plainLeading
        let hoistedLeading = hoistedBreadcrumbStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8)
        hoistedLeadingConstraint = hoistedLeading

        let iconWidth = hoistedIconImageView.widthAnchor.constraint(equalToConstant: 15)
        let iconHeight = hoistedIconImageView.heightAnchor.constraint(equalToConstant: 15)
        hoistedIconWidthConstraint = iconWidth
        hoistedIconHeightConstraint = iconHeight

        let plainBottom = plainStackView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -plainBottomPad)
        plainBottom.priority = .defaultHigh
        let hoistedBottom = hoistedBreadcrumbStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -hoistedBottomPad)
        hoistedBottom.priority = .defaultHigh

        NSLayoutConstraint.activate([
            plainLeading,
            plainStackView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            plainStackView.topAnchor.constraint(equalTo: topAnchor, constant: plainTopPad),
            plainBottom,

            hoistedLeading,
            hoistedBreadcrumbStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            hoistedBreadcrumbStack.topAnchor.constraint(equalTo: topAnchor, constant: hoistedTopPad),
            hoistedBottom,

            hoistedContentStack.leadingAnchor.constraint(equalTo: hoistedRootButton.leadingAnchor),
            hoistedContentStack.trailingAnchor.constraint(equalTo: hoistedRootButton.trailingAnchor),
            hoistedContentStack.topAnchor.constraint(equalTo: hoistedRootButton.topAnchor, constant: 2),
            hoistedContentStack.bottomAnchor.constraint(equalTo: hoistedRootButton.bottomAnchor, constant: -2),

            iconWidth,
            iconHeight,
        ])
    }

    @objc private func handleDeHoistTap() {
        onDeHoist?()
    }

    @objc private func handleHoistedRootTap() {
        guard let activeHoistRootPath else { return }
        onOpenHoistRoot?(activeHoistRootPath)
    }

    @objc private func handleHoistedTouchDown() {
        hoistedContentStack.alpha = 0.6
    }

    @objc private func handleHoistedTouchUp() {
        hoistedContentStack.alpha = 1.0
    }

    private func apply(_ config: SidebarBreadcrumbHeaderConfiguration) {
        onDeHoist = config.onDeHoist
        onOpenHoistRoot = config.onOpenHoistRoot
        activeHoistRootPath = config.hoistedRoot?.notePath
        plainLeadingConstraint?.constant = config.leadingInset
        hoistedLeadingConstraint?.constant = config.leadingInset

        if lastAppliedConfig == config {
            return
        }
        lastAppliedConfig = config

        let plainFont: UIFont
        let symbolConfig: UIImage.SymbolConfiguration
        #if targetEnvironment(macCatalyst)
        if !config.isAccessibility {
            plainFont = .systemFont(ofSize: 11, weight: .semibold)
            symbolConfig = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        } else {
            plainFont = UIFont.preferredFont(forTextStyle: .footnote)
            symbolConfig = UIImage.SymbolConfiguration(textStyle: .footnote)
        }
        #else
        plainFont = UIFont.preferredFont(forTextStyle: .footnote)
        symbolConfig = UIImage.SymbolConfiguration(textStyle: .footnote)
        #endif

        let showsHoistedRoot = config.hoistedRoot != nil && config.plainText == nil
        plainStackView.isHidden = showsHoistedRoot
        hoistedBreadcrumbStack.isHidden = !showsHoistedRoot

        if !showsHoistedRoot {
            let color: UIColor = config.isAccentHighlighted ? .spitiAccent : .secondaryLabel
            plainTitleLabel.text = config.plainText ?? "Notes"
            plainTitleLabel.font = plainFont
            plainTitleLabel.textColor = color
            if let systemImage = config.plainSystemImage {
                plainImageView.image = UIImage(systemName: systemImage, withConfiguration: symbolConfig)
                plainImageView.tintColor = color
                plainImageView.isHidden = false
            } else {
                plainImageView.image = nil
                plainImageView.isHidden = true
            }
            invalidateIntrinsicContentSize()
            setNeedsLayout()
            return
        }

        guard let hoistedRoot = config.hoistedRoot else { return }
        #if targetEnvironment(macCatalyst)
        let groupFont: UIFont = config.isAccessibility
            ? UIFont.preferredFont(forTextStyle: .footnote)
            : .systemFont(ofSize: 12, weight: .medium)
        let titleFont: UIFont = config.isAccessibility
            ? UIFont.preferredFont(forTextStyle: .subheadline)
            : .systemFont(ofSize: 13, weight: .semibold)
        let emojiFont: UIFont = config.isAccessibility
            ? UIFont.preferredFont(forTextStyle: .subheadline)
            : .systemFont(ofSize: 13)
        let chevronConfig = UIImage.SymbolConfiguration(pointSize: config.isAccessibility ? 11 : 9, weight: .semibold)
        let iconDimension: CGFloat = config.isAccessibility ? 18 : 15
        #else
        let groupFont = UIFont.preferredFont(forTextStyle: .footnote)
        let titleFont = UIFont.preferredFont(forTextStyle: .subheadline)
        let emojiFont = UIFont.preferredFont(forTextStyle: .subheadline)
        let chevronConfig = UIImage.SymbolConfiguration(textStyle: .caption2)
        let iconDimension: CGFloat = config.isAccessibility ? 20 : 16
        #endif

        var groupBtnConfig = UIButton.Configuration.plain()
        groupBtnConfig.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0)
        groupBtnConfig.baseForegroundColor = .secondaryLabel
        var groupTitleAttr = AttributedString(hoistedRoot.groupTitle)
        groupTitleAttr.font = groupFont
        groupBtnConfig.attributedTitle = groupTitleAttr
        groupBtnConfig.titleLineBreakMode = .byTruncatingTail
        groupBreadcrumbButton.configuration = groupBtnConfig
        groupBreadcrumbButton.accessibilityLabel = hoistedRoot.groupTitle
        groupBreadcrumbButton.accessibilityHint = "Show all top-level notes"

        breadcrumbChevronImageView.image = UIImage(systemName: "chevron.right", withConfiguration: chevronConfig)

        hoistedIconWidthConstraint?.constant = iconDimension
        hoistedIconHeightConstraint?.constant = iconDimension

        if let iconImage = hoistedRoot.iconImage {
            hoistedIconImageView.image = iconImage
            hoistedIconImageView.isHidden = false
            hoistedEmojiLabel.text = nil
            hoistedEmojiLabel.isHidden = true
        } else if let emoji = hoistedRoot.icon,
                  !emoji.isEmpty,
                  WorkspacePath.attachmentKind(for: emoji) != .image {
            hoistedIconImageView.image = nil
            hoistedIconImageView.isHidden = true
            hoistedEmojiLabel.text = emoji
            hoistedEmojiLabel.font = emojiFont
            hoistedEmojiLabel.isHidden = false
        } else {
            hoistedIconImageView.image = nil
            hoistedIconImageView.isHidden = true
            hoistedEmojiLabel.text = nil
            hoistedEmojiLabel.isHidden = true
        }

        hoistedTitleLabel.text = hoistedRoot.title
        hoistedTitleLabel.font = titleFont
        hoistedRootButton.accessibilityIdentifier = "sidebar-hoist-root-\(hoistedRoot.notePath)"
        hoistedRootButton.accessibilityLabel = hoistedRoot.title
        hoistedRootButton.accessibilityHint = "Open \(hoistedRoot.title)"
        hoistedRootButton.setTitle(nil, for: .normal)

        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }
}

final class WorkspaceSidebarOutlineController: UIViewController,
    UICollectionViewDelegate,
    UICollectionViewDragDelegate,
    UICollectionViewDropDelegate,
    UIGestureRecognizerDelegate {

    private enum Section: Int, Hashable {
        case top
        case pinned
        case notes
    }

    private enum RowID: Hashable {
        case pinned(String)
        case pinnedDropPlaceholder
        case note(String)
        case collapsedLeaves(parentKey: String, count: Int)
    }

    private var expandedCollapsedLeafParents: Set<String> = []
    private var recentlyOpenedAtByLowerPath: [String: Date] = [:]
    var collapseWindowForDirectory: ((String) -> FolderCollapseWindow)?
    var liveUpdatedAtForPath: ((String) -> Date?)?

    var onSelect: ((WorkspaceSidebarSelection) -> Void)?
    var onToggleFilterPath: ((String) -> Void)?
    var onSelectHoistRoot: ((String?) -> Void)?
    var onOpenPinned: ((WorkspaceEntrySummary) -> Void)?
    var onSetPinned: ((String, Bool) -> Void)?
    var onCreateNote: ((String) -> Void)?
    var onCreateContact: ((String) -> Void)?
    var onCreateView: ((String) -> Void)?
    var onDeleteNotes: (([String]) -> Void)?
    var onMoveNode: ((WorkspaceSidebarNode, String, String?) -> Void)?
    var onExpandedChange: ((Set<String>) -> Void)?
    var onMarkSeen: (([String]) -> Void)?
    var onOpenAppearance: ((String, String) -> Void)?
    var onRunQuickAction: ((ResolvedPathQuickAction) -> Void)?
    var onOpenWithDisposition: ((WorkspaceSidebarSelection, OpenDisposition) -> Void)?
    var pathCatalog: LogicalPathCatalog?
    #if targetEnvironment(macCatalyst)
    weak var hoverPreview: NavigationHoverPreviewController?
    private var hoverBridge: CollectionViewHoverBridge?
    #endif

    func splitMenuActions(for target: WorkspaceSidebarSelection) -> [UIMenuElement] {
        guard let onOpenWithDisposition else { return [] }
        #if targetEnvironment(macCatalyst)
        return WorkspaceNavigator.openDispositionContextActions(
            dispositions: [.split(.right), .split(.down), .newTab, .newWindow],
            surface: .sidebar,
            support: .allPaneTargets()
        ) { disposition in
            onOpenWithDisposition(target, disposition)
        }
        #else
        return []
        #endif
    }

    private var collectionView: SidebarTreeCollectionView!
    private var desiredExtraContentInsets: UIEdgeInsets = .zero
    private var hasSyncedInitialScrollOffset = false
    private let treeGuidesOverlay = SidebarTreeGuidesOverlayView()
    private var dataSource: UICollectionViewDiffableDataSource<Section, RowID>!
    private lazy var modifierTracker: ModifierFlagsTrackingGestureRecognizer = {
        let recognizer = ModifierFlagsTrackingGestureRecognizer(target: nil, action: nil)
        recognizer.delegate = self
        return recognizer
    }()
    private lazy var reselectTapRecognizer: UITapGestureRecognizer = {
        let recognizer = UITapGestureRecognizer(target: self, action: #selector(handleSidebarTap(_:)))
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = self
        return recognizer
    }()
    private var mode: WorkspaceSidebarMode = .fullSidebar
    private var groupTitle: String = "Notes"
    private var showsTopSection: Bool { false }
    private var isFlatForestMode: Bool {
        activeHoistContext == nil && !projectionKind.isCustomScoped && mode != .pathMultiPicker
    }
    private var selectedFilterPathsLower: Set<String> = []
    private var projectionKind: WorkspaceSidebarTree.SidebarProjectionKind = .vaultRoot(hoistRootPath: nil)
    private var emptyRootsLayoutName: String? = nil

    private var notesRootDestinationDirectory: String? {
        switch projectionKind {
        case .vaultRoot:
            return activeHoistContext?.childDirectory ?? ""
        case .singleRoot(let directory, _, _):
            return directory
        case .multiRoot, .missingRoots:
            return nil
        }
    }

    private var notesRootDestinationNodeID: String? {
        switch projectionKind {
        case .vaultRoot:
            return activeHoistContext?.rootNode.id
        case .singleRoot(_, let nodeID, _):
            return nodeID
        case .multiRoot, .missingRoots:
            return nil
        }
    }
    var onAddRootsForEmptyLayout: (() -> Void)?
    var onSwitchToDefaultLayout: (() -> Void)?
    var customLayoutsForMenu: [WorkspaceLayoutDefinition] = []
    var onAddFolderToLayout: ((String, WorkspaceLayoutID) -> Void)?
    var onOpenFolderInNewLayout: ((String) -> Void)?
    private var alreadySelectedNoteIDAtTouchDown: String?
    private var alreadySelectedRowAtTouchDown: RowID?

    private var currentTree: [WorkspaceSidebarNode] = []
    private var currentHoistRootPath: String?
    private var activeHoistContext: WorkspaceSidebarTree.HoistContext?
    private var fullTreeSystemImageByLowerPath: [String: String] = [:]
    private var pinnedViewSummariesByPath: [String: ViewSidebarSummary] = [:]
    private var currentPinnedItems: [WorkspaceEntrySummary] = []
    private var pinnedByPath: [String: WorkspaceEntrySummary] = [:]
    private var pinnedPathsLower: Set<String> = []
    private var currentAssetRevisionTick: Int = 0
    private var currentQuickActionsRevisionTick: Int = 0
    private var currentScrollToSelectionToken: Int = 0
    var folderIconImage: ((String) -> UIImage?)?
    var noteIconImage: ((String, String?) -> UIImage?)?
    var quickActionsForPath: ((String) -> [ResolvedPathQuickAction])?
    private var nodeByID: [String: WorkspaceSidebarNode] = [:]
    private var nodeIDByLowerPath: [String: String] = [:]
    private var parentIDByNodeID: [String: String] = [:]
    private var nodeIDByLowerChildDir: [String: String] = [:]
    private var depthByNodeID: [String: Int] = [:]
    private var currentSelection: WorkspaceSidebarSelection?
    private var lastSelectedPinnedPath: String?
    private var multiSelectedNoteIDs: Set<String> = []
    private var selectionAnchorNoteID: String?
    private var expandedNodeIDs: Set<String> = []
    private var unseenPathsLower: Set<String> = []
    private var unseenKindByNodeID: [String: SidebarUnseenKind] = [:]
    private var hasSubtreeUnseenNodeIDs: Set<String> = []
    var unseenKindByNodeIDForTesting: [String: SidebarUnseenKind] { unseenKindByNodeID }
    var activeHoistContextForTesting: WorkspaceSidebarTree.HoistContext? { activeHoistContext }
    var visibleNoteRowPathsForTesting: [String] {
        guard isViewLoaded, let dataSource else { return [] }
        return dataSource.snapshot(for: .notes).visibleItems.compactMap { row in
            guard case .note(let id) = row else { return nil }
            return nodeByID[id]?.notePath
        }
    }
    var notesSectionHeaderCellForTesting: UICollectionViewListCell? {
        guard isViewLoaded, let dataSource,
              let sectionIndex = dataSource.snapshot().indexOfSection(.notes) else { return nil }
        return collectionView.supplementaryView(
            forElementKind: UICollectionView.elementKindSectionHeader,
            at: IndexPath(item: 0, section: sectionIndex)
        ) as? UICollectionViewListCell
    }
    private var displayedTree: [WorkspaceSidebarNode] {
        activeHoistContext?.children ?? currentTree
    }
    private var highlightedDropRowID: RowID?
    private var isLocalNoteDragActive = false
    private var isShowingPinnedDropZone = false
    private var isPinnedSectionDropTargeted = false
    private var isNotesSectionUnpinTargeted = false
    private var isNotesSectionMoveTargeted = false
    private var isApplyingProgrammaticState = false

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        guard multiSelectedNoteIDs.count > 1 else { return nil }
        return [
            UIKeyCommand(
                input: "\u{8}",
                modifierFlags: .command,
                action: #selector(handleDeleteSelectedNotesShortcut)
            ),
            UIKeyCommand(
                input: UIKeyCommand.inputDelete,
                modifierFlags: [],
                action: #selector(handleDeleteSelectedNotesShortcut)
            ),
        ]
    }

    @objc private func handleDeleteSelectedNotesShortcut() {
        let paths = orderedSelectedNotePaths()
        guard !paths.isEmpty else { return }
        onDeleteNotes?(paths)
    }

    private func isTouchInsideControl(_ touch: UITouch) -> Bool {
        var candidate = touch.view
        while let current = candidate, current !== collectionView {
            if current is UIControl {
                return true
            }
            candidate = current.superview
        }
        return false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch
    ) -> Bool {
        if gestureRecognizer === reselectTapRecognizer {
            if mode == .pathMultiPicker {
                return false
            }
            if isTouchInsideControl(touch) {
                alreadySelectedNoteIDAtTouchDown = nil
                alreadySelectedRowAtTouchDown = nil
                return false
            }
            let location = touch.location(in: collectionView)
            if mode == .compactDrawer {
                alreadySelectedNoteIDAtTouchDown = nil
                if let indexPath = collectionView.indexPathForItem(at: location),
                   let itemID = dataSource.itemIdentifier(for: indexPath),
                   rowID(for: currentSelection) == itemID {
                    alreadySelectedRowAtTouchDown = itemID
                } else {
                    alreadySelectedRowAtTouchDown = nil
                }
            } else if multiSelectedNoteIDs.count <= 1,
               let indexPath = collectionView.indexPathForItem(at: location),
               let itemID = dataSource.itemIdentifier(for: indexPath),
               case .note(let id) = itemID,
               rowID(for: currentSelection) == .note(id),
               let node = nodeByID[id],
               !(node.children?.isEmpty ?? true) {
                alreadySelectedNoteIDAtTouchDown = id
                alreadySelectedRowAtTouchDown = nil
            } else {
                alreadySelectedNoteIDAtTouchDown = nil
                alreadySelectedRowAtTouchDown = nil
            }
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    @objc private func handleSidebarTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        defer {
            alreadySelectedNoteIDAtTouchDown = nil
            alreadySelectedRowAtTouchDown = nil
        }
        if mode == .compactDrawer {
            guard let targetRow = alreadySelectedRowAtTouchDown else { return }
            let location = recognizer.location(in: collectionView)
            guard let indexPath = collectionView.indexPathForItem(at: location),
                  let itemID = dataSource.itemIdentifier(for: indexPath),
                  itemID == targetRow else {
                return
            }
            switch itemID {
            case .note(let id):
                if let node = nodeByID[id] {
                    #if targetEnvironment(macCatalyst)
                let noteSel: WorkspaceSidebarSelection = .note(path: node.notePath)
                let disposition = resolvedSidebarDisposition(for: itemID)
                if disposition != .currentPane, let onOpenWithDisposition {
                    onOpenWithDisposition(noteSel, disposition)
                    return
                }
                #endif
                onSelect?(.note(path: node.notePath))
                }
            case .pinned(let path):
                if let entry = pinnedByPath[path] {
                    onOpenPinned?(entry)
                }
            default:
                break
            }
            return
        }
        guard let targetID = alreadySelectedNoteIDAtTouchDown else { return }
        let modifiers = modifierTracker.latestModifierFlags
        guard !modifiers.contains(.command), !modifiers.contains(.shift) else { return }
        guard multiSelectedNoteIDs.count <= 1 else { return }
        let location = recognizer.location(in: collectionView)
        guard let indexPath = collectionView.indexPathForItem(at: location),
              let itemID = dataSource.itemIdentifier(for: indexPath),
              case .note(let tappedID) = itemID,
              tappedID == targetID else {
            return
        }
        toggleExpansion(nodeID: targetID)
    }

    func handleTapOnAlreadySelectedNoteForTesting(nodeID: String) {
        guard let node = nodeByID[nodeID], !(node.children?.isEmpty ?? true) else { return }
        toggleExpansion(nodeID: nodeID)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        configureCollectionView()
        configureDataSource()
        applyExtraContentInsetsIfNeeded()
        applySnapshots(treeChanged: true, pinnedChanged: true)
        syncCollectionViewSelection()
        registerForTraitChanges(
            [UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self, UITraitPreferredContentSizeCategory.self]
        ) { (self: Self, _) in
            self.updateTreeGuidesOverlay()
            self.refreshSectionHeader(.notes)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        applyExtraContentInsetsIfNeeded()
    }

    private func applyExtraContentInsetsIfNeeded() {
        guard let collectionView else { return }
        let target = desiredExtraContentInsets
        let changed = abs(collectionView.contentInset.top - target.top) > 0.5
            || abs(collectionView.contentInset.bottom - target.bottom) > 0.5
        if changed {
            let wasAtTop = !hasSyncedInitialScrollOffset
                || collectionView.contentOffset.y <= -collectionView.adjustedContentInset.top + 1
            collectionView.contentInset.top = target.top
            collectionView.contentInset.bottom = target.bottom
            collectionView.verticalScrollIndicatorInsets.top = target.top
            collectionView.verticalScrollIndicatorInsets.bottom = target.bottom
            if wasAtTop {
                collectionView.contentOffset.y = -collectionView.adjustedContentInset.top
                hasSyncedInitialScrollOffset = true
            }
        }
    }

    func update(
        mode: WorkspaceSidebarMode = .fullSidebar,
        groupTitle: String = "Notes",
        tree: [WorkspaceSidebarNode],
        pinnedViewSummariesByPath: [String: ViewSidebarSummary] = [:],
        pinnedItems: [WorkspaceEntrySummary],
        assetRevisionTick: Int = 0,
        quickActionsRevisionTick: Int = 0,
        unseenPaths: Set<String> = [],
        recentlyOpenedAtByPath: [String: Date] = [:],
        selection: WorkspaceSidebarSelection?,
        expandedNodeIDs: Set<String>,
        scrollToSelectionToken: Int = 0,
        selectedFilterPaths: Set<String> = [],
        projectionKind: WorkspaceSidebarTree.SidebarProjectionKind = .vaultRoot(hoistRootPath: nil),
        emptyRootsLayoutName: String? = nil,
        hoistRootPath: String? = nil,
        extraContentInsets: UIEdgeInsets = .zero
    ) {
        let groupTitleChanged = (groupTitle != self.groupTitle)
        self.groupTitle = groupTitle
        let projectionKindChanged = (projectionKind != self.projectionKind)
        let emptyRootsChanged = (emptyRootsLayoutName != self.emptyRootsLayoutName)
        self.projectionKind = projectionKind
        self.emptyRootsLayoutName = emptyRootsLayoutName
        desiredExtraContentInsets = extraContentInsets
        applyExtraContentInsetsIfNeeded()
        let modeChanged = (mode != self.mode)
        self.mode = mode
        let assetsChanged = (assetRevisionTick != currentAssetRevisionTick)
        currentAssetRevisionTick = assetRevisionTick
        let quickActionsChanged = (quickActionsRevisionTick != currentQuickActionsRevisionTick)
        currentQuickActionsRevisionTick = quickActionsRevisionTick
        let nextUnseenLower = Set(unseenPaths.map { $0.lowercased() })
        let unseenChanged = (nextUnseenLower != self.unseenPathsLower)
        let nextRecentlyOpenedLower = Dictionary(
            recentlyOpenedAtByPath.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { max($0, $1) }
        )
        let recentlyOpenedChanged = (nextRecentlyOpenedLower != self.recentlyOpenedAtByLowerPath)
        let nextSelectedFilterPathsLower = Set(selectedFilterPaths.map { QuickOpenPathFormatting.normalizedFilterPath($0) })
        let selectedFilterPathsChanged = (nextSelectedFilterPathsLower != self.selectedFilterPathsLower)
        let nextHoistRootPath = (mode == .fullSidebar || mode == .compactDrawer) ? hoistRootPath : nil
        let nextHoistContext = nextHoistRootPath.flatMap {
            WorkspaceSidebarTree.hoistContext(forRootNotePath: $0, in: tree, groupTitle: groupTitle)
        }
        let hoistChanged = (nextHoistContext != activeHoistContext || nextHoistRootPath != currentHoistRootPath)
        let treeChanged = (tree != currentTree || assetsChanged || quickActionsChanged)
        let viewSummariesChanged = (pinnedViewSummariesByPath != self.pinnedViewSummariesByPath)
        let pinnedChanged = (pinnedItems != currentPinnedItems || assetsChanged || viewSummariesChanged)
        let expandedChanged = (expandedNodeIDs != self.expandedNodeIDs)
        let selectionChanged = (selection != currentSelection)
        let scrollRequested = (scrollToSelectionToken != currentScrollToSelectionToken)
        currentScrollToSelectionToken = scrollToSelectionToken

        guard modeChanged || groupTitleChanged || treeChanged || hoistChanged || pinnedChanged || expandedChanged || selectionChanged || unseenChanged || recentlyOpenedChanged || selectedFilterPathsChanged || scrollRequested || projectionKindChanged || emptyRootsChanged else { return }
        let previousUnseenByNode = unseenKindByNodeID
        let previousUnseenLower = self.unseenPathsLower
        let previousSelectedFilterPathsLower = self.selectedFilterPathsLower
        let previousNodeByID = nodeByID
        let previousDepthByNodeID = depthByNodeID
        let previousPinnedByPath = pinnedByPath
        let previousPinnedSummaries = self.pinnedViewSummariesByPath
        if treeChanged {
            currentTree = tree
            rebuildFullTreeSystemImageIndex(from: tree)
        }
        if hoistChanged {
            currentHoistRootPath = nextHoistRootPath
            activeHoistContext = nextHoistContext
        }
        if treeChanged || hoistChanged {
            rebuildNodeIndex(from: displayedTree)
            multiSelectedNoteIDs = multiSelectedNoteIDs.filter { nodeByID[$0] != nil }
        }
        if viewSummariesChanged {
            self.pinnedViewSummariesByPath = pinnedViewSummariesByPath
        }
        if pinnedChanged {
            currentPinnedItems = pinnedItems
            pinnedByPath = Dictionary(uniqueKeysWithValues: pinnedItems.map { ($0.path, $0) })
            pinnedPathsLower = Set(pinnedItems.map { $0.path.lowercased() })
            if !pinnedItems.isEmpty {
                isShowingPinnedDropZone = false
            }
        }
        currentSelection = selection
        self.expandedNodeIDs = expandedNodeIDs
        self.unseenPathsLower = nextUnseenLower
        self.recentlyOpenedAtByLowerPath = nextRecentlyOpenedLower
        self.selectedFilterPathsLower = nextSelectedFilterPathsLower
        if treeChanged || hoistChanged || expandedChanged {
            rebuildAllUnseenKinds()
        } else if unseenChanged {
            let changedPaths = previousUnseenLower.symmetricDifference(nextUnseenLower)
            if nextUnseenLower.isEmpty {
                unseenKindByNodeID.removeAll(keepingCapacity: true)
                hasSubtreeUnseenNodeIDs.removeAll(keepingCapacity: true)
            } else if changedPaths.count <= 32 {
                updateUnseenKindsIncrementally(changedPaths: changedPaths)
            } else {
                rebuildAllUnseenKinds()
            }
        }
        if selectionChanged {
            multiSelectedNoteIDs.removeAll()
            if case .note(let path) = selection {
                selectionAnchorNoteID = nodeIDByLowerPath[path.lowercased()]
            } else {
                selectionAnchorNoteID = nil
            }
        }

        if let pinnedPath = lastSelectedPinnedPath {
            let stillPinned = pinnedByPath[pinnedPath] != nil
            let stillMatchesSelection: Bool
            switch selection {
            case .note(let path):
                stillMatchesSelection = pinnedPath.caseInsensitiveCompare(path) == .orderedSame
            case .empty, .search, .newDraft, .web, .pluginPane, .whatsNew, .pendingUpdates, .none:
                stillMatchesSelection = false
            }
            if !stillPinned || (selectionChanged && !stillMatchesSelection) {
                lastSelectedPinnedPath = nil
            }
        }

        guard isViewLoaded else { return }
        if modeChanged {
            collectionView.allowsMultipleSelection = (mode == .fullSidebar)
            collectionView.dragInteractionEnabled = (mode == .fullSidebar)
        }
        let leafCollapseInputsChanged = (selectionChanged || unseenChanged || recentlyOpenedChanged)
            && (mode == .fullSidebar || mode == .compactDrawer)
        let displayedTreeChanged = treeChanged || hoistChanged
        if modeChanged || displayedTreeChanged || projectionKindChanged || emptyRootsChanged || pinnedChanged || expandedChanged || leafCollapseInputsChanged {
            var changedNodeIDs: [String] = []
            if displayedTreeChanged || projectionKindChanged {
                if assetsChanged || quickActionsChanged || modeChanged || hoistChanged || projectionKindChanged {
                    changedNodeIDs = Array(nodeByID.keys)
                } else {
                    for (nodeID, node) in nodeByID {
                        guard let prev = previousNodeByID[nodeID] else { continue }
                        if prev.title != node.title
                            || prev.icon != node.icon
                            || prev.iconKind != node.iconKind
                            || (prev.children?.count ?? 0) != (node.children?.count ?? 0)
                            || prev.notePath != node.notePath
                            || previousDepthByNodeID[nodeID] != depthByNodeID[nodeID] {
                            changedNodeIDs.append(nodeID)
                        }
                    }
                }
            }
            var changedPinnedPaths: [String] = []
            if pinnedChanged {
                if assetsChanged || modeChanged {
                    changedPinnedPaths = currentPinnedItems.map(\.path)
                } else {
                    for item in currentPinnedItems {
                        let lower = item.path.lowercased()
                        let prevItem = previousPinnedByPath[item.path]
                        let prevSummary = previousPinnedSummaries[lower]
                        let nextSummary = self.pinnedViewSummariesByPath[lower]
                        if prevItem != item || prevSummary != nextSummary {
                            changedPinnedPaths.append(item.path)
                        }
                    }
                }
            }
            applySnapshots(
                treeChanged: displayedTreeChanged || projectionKindChanged || emptyRootsChanged,
                pinnedChanged: pinnedChanged,
                expandedChanged: expandedChanged || modeChanged || leafCollapseInputsChanged || hoistChanged || projectionKindChanged,
                changedNodeIDs: changedNodeIDs,
                changedPinnedPaths: changedPinnedPaths
            )
            if hoistChanged || modeChanged || groupTitleChanged {
                refreshSectionHeader(.notes)
                collectionView.collectionViewLayout.invalidateLayout()
            }
        }
        if unseenChanged || expandedChanged {
            reconfigureUnseenRows(
                previousNodeKinds: previousUnseenByNode,
                previousUnseenLower: previousUnseenLower
            )
        }
        if selectedFilterPathsChanged && mode == .pathMultiPicker {
            reconfigureChangedFilterPickerRows(previous: previousSelectedFilterPathsLower)
        }
        syncCollectionViewSelection()
        if scrollRequested {
            scrollToSelectedRowIfNeeded()
        }
    }

    private func scrollToSelectedRowIfNeeded() {
        guard isViewLoaded,
              let targetRow = rowID(for: currentSelection),
              let targetIndexPath = dataSource.indexPath(for: targetRow) else {
            return
        }
        collectionView.layoutIfNeeded()
        collectionView.scrollToItem(at: targetIndexPath, at: .centeredVertically, animated: false)
    }

    private func reconfigureChangedFilterPickerRows(previous: Set<String>) {
        guard isViewLoaded, let dataSource else { return }
        let changedPaths = previous.symmetricDifference(selectedFilterPathsLower)
        guard !changedPaths.isEmpty else { return }
        var snapshot = dataSource.snapshot()
        var toReconfigure: [RowID] = []
        for (nodeID, node) in nodeByID {
            let normalized = QuickOpenPathFormatting.normalizedFilterPath(node.logicalPath)
            if changedPaths.contains(normalized) {
                let row = RowID.note(nodeID)
                if snapshot.indexOfItem(row) != nil {
                    toReconfigure.append(row)
                }
            }
        }
        guard !toReconfigure.isEmpty else { return }
        snapshot.reconfigureItems(toReconfigure)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func reconfigureUnseenRows(
        previousNodeKinds: [String: SidebarUnseenKind],
        previousUnseenLower: Set<String>
    ) {
        guard isViewLoaded, let dataSource else { return }
        var snapshot = dataSource.snapshot()
        var toReconfigure: [RowID] = []

        for item in currentPinnedItems {
            let key = item.path.lowercased()
            if previousUnseenLower.contains(key) != unseenPathsLower.contains(key) {
                let row = RowID.pinned(item.path)
                if snapshot.indexOfItem(row) != nil {
                    toReconfigure.append(row)
                }
            }
        }
        let candidateIDs = Set(previousNodeKinds.keys).union(unseenKindByNodeID.keys)
        for nodeID in candidateIDs {
            if (previousNodeKinds[nodeID] ?? .none) != (unseenKindByNodeID[nodeID] ?? .none) {
                let row = RowID.note(nodeID)
                if snapshot.indexOfItem(row) != nil {
                    toReconfigure.append(row)
                }
            }
        }
        guard !toReconfigure.isEmpty else { return }
        snapshot.reconfigureItems(toReconfigure)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func unseenKind(for itemID: RowID) -> SidebarUnseenKind {
        switch itemID {
        case .pinned(let path):
            if let summary = pinnedViewSummariesByPath[path.lowercased()] {
                if summary.view.showUnreadIndicator && summary.hasUnread {
                    return .descendant
                }
                return .none
            }
            return unseenPathsLower.contains(path.lowercased()) ? .direct : .none
        case .note(let id):
            return unseenKindByNodeID[id] ?? .none
        case .pinnedDropPlaceholder, .collapsedLeaves:
            return .none
        }
    }

    private func refreshUnseenKindsAfterExpansionChange() {
        let previous = unseenKindByNodeID
        rebuildAllUnseenKinds()
        reconfigureUnseenRows(
            previousNodeKinds: previous,
            previousUnseenLower: unseenPathsLower
        )
    }

    private func rebuildAllUnseenKinds() {
        unseenKindByNodeID.removeAll(keepingCapacity: true)
        hasSubtreeUnseenNodeIDs.removeAll(keepingCapacity: true)
        guard !unseenPathsLower.isEmpty else { return }

        @discardableResult
        func visit(_ node: WorkspaceSidebarNode) -> Bool {
            let lowerNotePath = node.notePath.lowercased()
            let isDirect = unseenPathsLower.contains(lowerNotePath)

            var hasVisibleChildUnseen = false
            if let children = node.children {
                for child in children {
                    if visit(child) {
                        hasVisibleChildUnseen = true
                    }
                }
            }

            let hasDirectHiddenChildUnseen = hasDirectHiddenUnseenChild(for: node, lowerNotePath: lowerNotePath)
            let hasAnyDescendantUnseen = hasVisibleChildUnseen || hasDirectHiddenChildUnseen

            let isNodeExpandedInView = !isFlatForestMode && expandedNodeIDs.contains(node.id)
            if isDirect {
                unseenKindByNodeID[node.id] = .direct
            } else if hasDirectHiddenChildUnseen || (hasAnyDescendantUnseen && !isNodeExpandedInView) {
                unseenKindByNodeID[node.id] = .descendant
            }
            let hasSubtreeUnseen = isDirect || hasAnyDescendantUnseen
            if hasSubtreeUnseen {
                hasSubtreeUnseenNodeIDs.insert(node.id)
            }
            return hasSubtreeUnseen
        }

        for node in displayedTree {
            visit(node)
        }
    }

    private func updateUnseenKindsIncrementally(changedPaths: Set<String>) {
        var affectedNodeIDs = Set<String>()

        func addWithAncestors(_ startID: String) {
            var current: String? = startID
            while let id = current, affectedNodeIDs.insert(id).inserted {
                current = parentIDByNodeID[id]
            }
        }

        for path in changedPaths {
            if let directID = nodeIDByLowerPath[path] {
                addWithAncestors(directID)
            }
            var dir = path
            while let slash = dir.lastIndex(of: "/") {
                dir = String(dir[..<slash])
                if dir.isEmpty { break }
                if let ownerID = nodeIDByLowerChildDir[dir] {
                    addWithAncestors(ownerID)
                }
            }
        }

        guard !affectedNodeIDs.isEmpty else { return }
        let ordered = affectedNodeIDs.sorted { (depthByNodeID[$0] ?? 0) > (depthByNodeID[$1] ?? 0) }
        for nodeID in ordered {
            guard let node = nodeByID[nodeID] else { continue }
            let lowerNotePath = node.notePath.lowercased()
            let isDirect = unseenPathsLower.contains(lowerNotePath)
            let hasVisibleChildUnseen = (node.children ?? []).contains { hasSubtreeUnseenNodeIDs.contains($0.id) }
            let hasDirectHiddenChildUnseen = hasDirectHiddenUnseenChild(for: node, lowerNotePath: lowerNotePath)
            let hasAnyDescendantUnseen = hasVisibleChildUnseen || hasDirectHiddenChildUnseen

            if isDirect {
                unseenKindByNodeID[nodeID] = .direct
            } else if hasDirectHiddenChildUnseen || (hasAnyDescendantUnseen && !expandedNodeIDs.contains(nodeID)) {
                unseenKindByNodeID[nodeID] = .descendant
            } else {
                unseenKindByNodeID.removeValue(forKey: nodeID)
            }

            if isDirect || hasAnyDescendantUnseen {
                hasSubtreeUnseenNodeIDs.insert(nodeID)
            } else {
                hasSubtreeUnseenNodeIDs.remove(nodeID)
            }
        }
    }

    private func hasDirectHiddenUnseenChild(for node: WorkspaceSidebarNode, lowerNotePath: String) -> Bool {
        let prefix = node.childDirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        guard !prefix.isEmpty else { return false }
        let dirPrefix = "\(prefix)/"
        let visibleChildren = node.children ?? []
        return unseenPathsLower.contains { path in
            guard path != lowerNotePath, path.hasPrefix(dirPrefix) else { return false }
            return !visibleChildren.contains { child in
                let childNote = child.notePath.lowercased()
                if path == childNote { return true }
                let childDir = child.childDirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
                return !childDir.isEmpty && path.hasPrefix("\(childDir)/")
            }
        }
    }

    private func rebuildFullTreeSystemImageIndex(from nodes: [WorkspaceSidebarNode]) {
        fullTreeSystemImageByLowerPath.removeAll(keepingCapacity: true)
        func visit(_ list: [WorkspaceSidebarNode]) {
            for node in list {
                fullTreeSystemImageByLowerPath[node.notePath.lowercased()] = node.systemImage
                if let children = node.children {
                    visit(children)
                }
            }
        }
        visit(nodes)
    }

    private func rebuildNodeIndex(from nodes: [WorkspaceSidebarNode]) {
        nodeByID.removeAll(keepingCapacity: true)
        nodeIDByLowerPath.removeAll(keepingCapacity: true)
        parentIDByNodeID.removeAll(keepingCapacity: true)
        nodeIDByLowerChildDir.removeAll(keepingCapacity: true)
        depthByNodeID.removeAll(keepingCapacity: true)
        func visit(_ list: [WorkspaceSidebarNode], parentID: String?, depth: Int) {
            for node in list {
                nodeByID[node.id] = node
                nodeIDByLowerPath[node.notePath.lowercased()] = node.id
                if let parentID {
                    parentIDByNodeID[node.id] = parentID
                }
                let childDir = node.childDirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
                if !childDir.isEmpty {
                    nodeIDByLowerChildDir[childDir] = node.id
                }
                depthByNodeID[node.id] = depth
                if let children = node.children {
                    visit(children, parentID: node.id, depth: depth + 1)
                }
            }
        }
        visit(nodes, parentID: nil, depth: 0)
    }

    private func section(forIndex sectionIndex: Int) -> Section? {
        guard let dataSource else { return nil }
        let sections = dataSource.snapshot().sectionIdentifiers
        guard sectionIndex >= 0, sectionIndex < sections.count else { return nil }
        return sections[sectionIndex]
    }

    private func configureCollectionView() {
        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, layoutEnvironment in
            let sectionKind = self?.section(forIndex: sectionIndex)
            var config = UICollectionLayoutListConfiguration(appearance: .sidebar)
            config.backgroundColor = .clear
            config.showsSeparators = false
            switch sectionKind {
            case .pinned:
                config.headerMode = .supplementary
            case .notes:
                config.headerMode = (self?.mode == .pathMultiPicker) ? .none : .supplementary
            case .top, .none:
                config.headerMode = .none
            }
            let section = NSCollectionLayoutSection.list(using: config, layoutEnvironment: layoutEnvironment)
            #if targetEnvironment(macCatalyst)
            let isAccessibility = self?.traitCollection.preferredContentSizeCategory.isAccessibilityCategory ?? false
            if !isAccessibility {
                section.interGroupSpacing = 1
                switch sectionKind {
                case .top:
                    section.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 8, trailing: 8)
                case .pinned:
                    section.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 8, bottom: 8, trailing: 8)
                case .notes, .none:
                    section.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 8, bottom: 12, trailing: 8)
                }
            }
            #endif
            return section
        }

        collectionView = SidebarTreeCollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = (mode == .fullSidebar)
        collectionView.allowsSelection = true
        collectionView.allowsMultipleSelection = (mode == .fullSidebar)
        collectionView.alwaysBounceVertical = true
        collectionView.topEdgeEffect.style = .soft
        collectionView.bottomEdgeEffect.style = .soft
        collectionView.addGestureRecognizer(modifierTracker)
        collectionView.addGestureRecognizer(reselectTapRecognizer)
        #if targetEnvironment(macCatalyst)
        if mode == .fullSidebar {
            let bridgeID = ObjectIdentifier(self)
            hoverBridge = CollectionViewHoverBridge(
                collectionView: collectionView,
                resolveTarget: { [weak self] indexPath in
                    guard let self,
                          let catalog = pathCatalog,
                          let itemID = dataSource?.itemIdentifier(for: indexPath) else { return nil }
                    return hoverTarget(for: itemID, bridgeID: bridgeID, catalog: catalog)
                },
                onHoverTargetChange: { [weak self] target, previousID in
                    guard let self else { return }
                    if let target {
                        hoverPreview?.beginHover(target)
                    } else if let previousID {
                        hoverPreview?.endHover(id: previousID)
                    }
                }
            )
        }
        #endif
        collectionView.addSubview(treeGuidesOverlay)
        collectionView.onLayoutDidUpdate = { [weak self] in
            self?.updateTreeGuidesOverlay()
        }
        view.addSubview(collectionView)
        setContentScrollView(collectionView, for: .all)
    }

    static func treeGuideMetrics(
        isAccessibility: Bool,
        fallbackBaseLeading: CGFloat = 10,
        showsUnreadColumn: Bool = false
    ) -> SidebarTreeGuideMetrics {
        #if targetEnvironment(macCatalyst)
        if !isAccessibility {
            return SidebarTreeGuideMetrics(
                baseLeading: showsUnreadColumn ? 18 : 6,
                firstGuideOffsetFromLeading: 8.5,
                indentStep: showsUnreadColumn ? 26 : 18,
                capInset: 2,
                selectedCornerRadius: 6
            )
        } else {
            return SidebarTreeGuideMetrics(
                baseLeading: showsUnreadColumn ? max(18, fallbackBaseLeading) : fallbackBaseLeading,
                firstGuideOffsetFromLeading: 11.5,
                indentStep: showsUnreadColumn ? 30 : 22,
                capInset: 3,
                selectedCornerRadius: 6
            )
        }
        #else
        if !isAccessibility {
            return SidebarTreeGuideMetrics(
                baseLeading: showsUnreadColumn ? 20 : 16,
                firstGuideOffsetFromLeading: 10.5,
                indentStep: showsUnreadColumn ? 28 : 20,
                capInset: 4,
                selectedCornerRadius: 10
            )
        } else {
            return SidebarTreeGuideMetrics(
                baseLeading: showsUnreadColumn ? 20 : 16,
                firstGuideOffsetFromLeading: 10.5,
                indentStep: showsUnreadColumn ? 30 : 22,
                capInset: 4,
                selectedCornerRadius: 10
            )
        }
        #endif
    }

    private func treeGuideDepth(for itemID: RowID) -> Int? {
        switch itemID {
        case .note(let nodeID):
            return depthByNodeID[nodeID] ?? 0
        case .collapsedLeaves(let parentKey, _):
            return (depthByNodeID[parentKey] ?? -1) + 1
        case .pinned, .pinnedDropPlaceholder:
            return nil
        }
    }

    private func updateTreeGuidesOverlay() {
        guard isViewLoaded, let dataSource else { return }
        treeGuidesOverlay.frame = collectionView.bounds

        let snapshot = dataSource.snapshot()
        guard let notesSectionIndex = snapshot.indexOfSection(.notes) else {
            treeGuidesOverlay.update(state: .empty)
            return
        }

        let visibleNotesIndexPaths = collectionView.indexPathsForVisibleItems
            .filter { $0.section == notesSectionIndex }
            .sorted { $0.item < $1.item }

        guard !visibleNotesIndexPaths.isEmpty else {
            treeGuidesOverlay.update(state: .empty)
            return
        }

        let isAccessibility = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let defaultLeading = UIListContentConfiguration.sidebarCell().directionalLayoutMargins.leading
        let metrics = Self.treeGuideMetrics(
            isAccessibility: isAccessibility,
            fallbackBaseLeading: defaultLeading,
            showsUnreadColumn: mode != .pathMultiPicker
        )

        var rows: [SidebarTreeGuideRow] = []
        var selectedRects: [CGRect] = []
        var referenceCellFrame: CGRect?

        for indexPath in visibleNotesIndexPaths {
            guard let itemID = dataSource.itemIdentifier(for: indexPath),
                  let depth = treeGuideDepth(for: itemID),
                  let cell = collectionView.cellForItem(at: indexPath) else {
                continue
            }
            let frame = cell.frame
            if referenceCellFrame == nil {
                referenceCellFrame = frame
            }
            let isDropTarget = (highlightedDropRowID == itemID)
            let isSelected = cell.isSelected && !isDropTarget
            rows.append(SidebarTreeGuideRow(itemIndex: indexPath.item, depth: depth, frame: frame, isSelected: isSelected))
            if isSelected {
                selectedRects.append(frame)
            }
        }

        guard let refFrame = referenceCellFrame, !rows.isEmpty else {
            treeGuidesOverlay.update(state: .empty)
            return
        }

        let totalNotesCount = collectionView.numberOfItems(inSection: notesSectionIndex)
        let firstItem = rows.first!.itemIndex
        let lastItem = rows.last!.itemIndex

        let previousDepth: Int = {
            guard firstItem > 0,
                  let prevItem = dataSource.itemIdentifier(for: IndexPath(item: firstItem - 1, section: notesSectionIndex)),
                  let depth = treeGuideDepth(for: prevItem) else {
                return 0
            }
            return depth
        }()

        let nextDepth: Int = {
            guard lastItem + 1 < totalNotesCount,
                  let nextItem = dataSource.itemIdentifier(for: IndexPath(item: lastItem + 1, section: notesSectionIndex)),
                  let depth = treeGuideDepth(for: nextItem) else {
                return 0
            }
            return depth
        }()

        let segments = SidebarTreeGuideGeometry.computeSegments(
            visibleRows: rows,
            previousRowDepth: previousDepth,
            nextRowDepth: nextDepth,
            viewportMinY: collectionView.bounds.minY,
            viewportMaxY: collectionView.bounds.maxY,
            capInset: metrics.capInset
        )

        let state = SidebarTreeGuidesOverlayView.RenderState(
            segments: segments,
            selectedRects: selectedRects,
            selectedCornerRadius: metrics.selectedCornerRadius,
            referenceCellMinX: refFrame.minX,
            referenceCellMaxX: refFrame.maxX,
            firstGuideX: metrics.firstGuideX,
            guideStep: metrics.indentStep,
            viewportOrigin: collectionView.bounds.origin,
            viewportSize: collectionView.bounds.size,
            interfaceStyle: traitCollection.userInterfaceStyle,
            accessibilityContrast: traitCollection.accessibilityContrast
        )
        treeGuidesOverlay.update(state: state)
    }

    private func configureDataSource() {
        let cellRegistration = UICollectionView.CellRegistration<WorkspaceSidebarTreeCell, RowID> { [weak self] cell, _, itemID in
            self?.configureCell(cell, for: itemID)
        }

        let headerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] headerView, _, indexPath in
            let sectionKind = self?.section(forIndex: indexPath.section)
            switch sectionKind {
            case .pinned:
                headerView.accessibilityIdentifier = "sidebar-section-pinned"
            default:
                headerView.accessibilityIdentifier = "sidebar-section-notes"
            }
            headerView.configurationUpdateHandler = { [weak self] cell, state in
                guard let self, let headerCell = cell as? UICollectionViewListCell else { return }
                let isPinnedHeader = (sectionKind == .pinned)
                let isPinnedTargeted = isPinnedHeader && self.isPinnedSectionDropTargeted
                let isUnpinTargeted = (sectionKind == .notes) && self.isNotesSectionUnpinTargeted
                let isMoveTargeted = (sectionKind == .notes) && self.isNotesSectionMoveTargeted
                let isAccessibility = self.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
                let accent = UIColor.spitiAccent
                let metrics = Self.treeGuideMetrics(
                    isAccessibility: isAccessibility,
                    fallbackBaseLeading: UIListContentConfiguration.sidebarCell().directionalLayoutMargins.leading,
                    showsUnreadColumn: true
                )

                if sectionKind == .notes {
                    let hoistedRoot: SidebarHoistedRootHeader? = (!isUnpinTargeted ? self.activeHoistContext : nil).map { context in
                        SidebarHoistedRootHeader(
                            groupTitle: context.groupTitle,
                            title: context.rootNode.title,
                            notePath: context.rootNode.notePath,
                            icon: context.rootNode.icon,
                            iconImage: self.noteIconImage?(context.rootNode.notePath, context.rootNode.icon)
                        )
                    }
                    headerCell.contentConfiguration = SidebarBreadcrumbHeaderConfiguration(
                        plainText: hoistedRoot == nil ? (isUnpinTargeted ? "Drop to unpin" : "Notes") : nil,
                        plainSystemImage: isUnpinTargeted ? "pin.slash" : nil,
                        isAccentHighlighted: isUnpinTargeted,
                        hoistedRoot: hoistedRoot,
                        leadingInset: metrics.baseLeading,
                        isAccessibility: isAccessibility,
                        onDeHoist: { [weak self] in
                            self?.onSelectHoistRoot?(nil)
                        },
                        onOpenHoistRoot: { [weak self] rootNotePath in
                            self?.onSelect?(.note(path: rootNotePath))
                        }
                    )
                } else {
                    var content = UIListContentConfiguration.sidebarHeader()
                    if isPinnedTargeted {
                        content.text = self.currentPinnedItems.isEmpty ? "Pinned" : "Pinned — Drop to pin"
                        content.image = UIImage(systemName: "pin.fill")
                    } else {
                        content.text = "Pinned"
                        content.image = nil
                    }

                    #if targetEnvironment(macCatalyst)
                    if !isAccessibility {
                        content.textProperties.font = .systemFont(ofSize: 11, weight: .semibold)
                        content.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
                            pointSize: 11,
                            weight: .semibold
                        )
                        content.imageToTextPadding = 5
                        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 2, trailing: 8)
                    }
                    #endif

                    content.directionalLayoutMargins.leading = metrics.baseLeading

                    if isPinnedTargeted {
                        content.textProperties.color = accent
                        content.imageProperties.tintColor = accent
                    }
                    headerCell.contentConfiguration = content
                }

                var bg = UIBackgroundConfiguration.clear().updated(for: state)
                #if targetEnvironment(macCatalyst)
                bg.cornerRadius = 6
                #else
                bg.cornerRadius = 8
                #endif
                if (isPinnedTargeted && !self.currentPinnedItems.isEmpty) || isUnpinTargeted || isMoveTargeted {
                    bg.backgroundColor = accent.withAlphaComponent(0.14)
                    bg.strokeColor = accent
                    bg.strokeWidth = 1.25
                } else {
                    bg.backgroundColor = .clear
                    bg.strokeWidth = 0
                }
                headerCell.backgroundConfiguration = bg
            }
            headerView.setNeedsUpdateConfiguration()
        }

        dataSource = UICollectionViewDiffableDataSource<Section, RowID>(
            collectionView: collectionView
        ) { collectionView, indexPath, itemID in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: itemID)
        }

        dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
            guard kind == UICollectionView.elementKindSectionHeader else { return nil }
            return collectionView.dequeueConfiguredReusableSupplementary(using: headerRegistration, for: indexPath)
        }

        dataSource.sectionSnapshotHandlers.willExpandItem = { [weak self] item in
            guard let self, case .note(let id) = item else { return }
            if self.expandedNodeIDs.insert(id).inserted {
                self.onExpandedChange?(self.expandedNodeIDs)
                self.refreshUnseenKindsAfterExpansionChange()
            }
        }
        dataSource.sectionSnapshotHandlers.willCollapseItem = { [weak self] item in
            guard let self, case .note(let id) = item else { return }
            if self.expandedNodeIDs.remove(id) != nil {
                self.onExpandedChange?(self.expandedNodeIDs)
                self.refreshUnseenKindsAfterExpansionChange()
            }
        }
    }

    private func configureCell(_ cell: WorkspaceSidebarTreeCell, for itemID: RowID) {
        let title: String
        let systemImage: String?
        let icon: String?
        let customIconImage: UIImage?
        let accessibilityID: String
        let hasChildren: Bool
        let childCount: Int
        let depth: Int

        switch itemID {
        case .pinned(let path):
            let entry = pinnedByPath[path]
            let viewSummary = pinnedViewSummariesByPath[path.lowercased()]
            title = viewSummary?.view.title ?? entry?.title ?? WorkspacePath.displayName(for: path)
            icon = viewSummary?.view.emojiIcon ?? entry?.icon
            customIconImage = (viewSummary != nil) ? nil : noteIconImage?(path, entry?.icon)
            if let viewSummary {
                systemImage = viewSummary.view.systemIcon
            } else if let icon = entry?.documentKind.typeSpecificSystemIcon {
                systemImage = icon
            } else if let nodeID = nodeIDByLowerPath[path.lowercased()], let node = nodeByID[nodeID] {
                systemImage = node.systemImage
            } else if let fullTreeImage = fullTreeSystemImageByLowerPath[path.lowercased()] {
                systemImage = fullTreeImage
            } else {
                systemImage = "pin"
            }
            accessibilityID = "sidebar-pinned-\(path)"
            hasChildren = false
            childCount = 0
            depth = 0
        case .pinnedDropPlaceholder:
            title = "Drop to pin"
            systemImage = "pin"
            icon = nil
            customIconImage = nil
            accessibilityID = "sidebar-pinned-drop-zone"
            hasChildren = false
            childCount = 0
            depth = 0
        case .collapsedLeaves(let parentKey, let count):
            title = "\(count) more"
            systemImage = "ellipsis"
            icon = nil
            customIconImage = nil
            accessibilityID = "sidebar-collapsed-leaves-\(parentKey)"
            hasChildren = false
            childCount = 0
            depth = (depthByNodeID[parentKey] ?? -1) + 1
        case .note(let id):
            let node = nodeByID[id]
            title = node?.title ?? ""
            systemImage = node?.sidebarSystemImage
            icon = node?.icon
            if let node {
                if let explicit = noteIconImage?(node.notePath, node.icon) {
                    customIconImage = explicit
                } else if node.icon == nil && node.isDirectory {
                    customIconImage = folderIconImage?(node.childDirectory)
                } else {
                    customIconImage = nil
                }
            } else {
                customIconImage = nil
            }
            accessibilityID = "sidebar-note-\(node?.notePath ?? id)"
            childCount = node?.children?.count ?? 0
            hasChildren = childCount > 0
            depth = depthByNodeID[id] ?? 0
        }

        cell.accessibilityIdentifier = accessibilityID
        let isAccessibilityInitial = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let initialDefaultLeading = UIListContentConfiguration.sidebarCell().directionalLayoutMargins.leading
        cell.indentationWidth = Self.treeGuideMetrics(
            isAccessibility: isAccessibilityInitial,
            fallbackBaseLeading: initialDefaultLeading,
            showsUnreadColumn: mode != .pathMultiPicker
        ).indentStep

        cell.configurationUpdateHandler = { [weak self] cell, state in
            guard let self, let listCell = cell as? WorkspaceSidebarTreeCell else { return }
            let isAccessibility = self.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            let isPlaceholder = (itemID == .pinnedDropPlaceholder)
            let isPinnedRow = {
                if case .pinned = itemID { return true }
                return false
            }()
            let isDropTarget = (self.highlightedDropRowID == itemID)
                || (isPlaceholder && self.isPinnedSectionDropTargeted)
            let isPinnedSectionAmbientTarget = isPinnedRow && self.isPinnedSectionDropTargeted
            let isSelected = state.isSelected && !isPlaceholder

            var content = UIListContentConfiguration.sidebarCell().updated(for: state)
            let metrics = Self.treeGuideMetrics(
                isAccessibility: isAccessibility,
                fallbackBaseLeading: content.directionalLayoutMargins.leading,
                showsUnreadColumn: self.mode != .pathMultiPicker
            )
            listCell.indentationWidth = metrics.indentStep

            content.text = title
            let effectiveSystemImage: String? = (isPlaceholder && self.isPinnedSectionDropTargeted) ? "pin.fill" : systemImage
            if let customIconImage {
                content.image = Self.scaledSidebarIcon(customIconImage, pointSize: isAccessibility ? 20 : 16)
            } else if let icon, WorkspacePath.attachmentKind(for: icon) != .image {
                content.image = Self.emojiImage(icon, pointSize: isAccessibility ? 20 : 15)
            } else if let effectiveSystemImage {
                content.image = UIImage(systemName: effectiveSystemImage)
            } else {
                content.image = nil
            }
            let hasImage = (content.image != nil)
            let allowsMultilineTitle = (self.mode == .pathMultiPicker) && isAccessibility
            content.textProperties.numberOfLines = allowsMultilineTitle ? 3 : 1
            content.textProperties.lineBreakMode = .byTruncatingTail

            #if targetEnvironment(macCatalyst)
            if !isAccessibility {
                content.axesPreservingSuperviewLayoutMargins = []
                content.directionalLayoutMargins = NSDirectionalEdgeInsets(
                    top: 3,
                    leading: metrics.baseLeading,
                    bottom: 3,
                    trailing: hasChildren ? 4 : 8
                )
                content.imageToTextPadding = hasImage ? 6 : 0
                let isEmphasized = isSelected || (isPlaceholder && self.isPinnedSectionDropTargeted)
                content.textProperties.font = .systemFont(ofSize: 13, weight: isEmphasized ? .medium : .regular)
                content.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
                    pointSize: 13,
                    weight: isEmphasized ? .medium : .regular
                )
                content.imageProperties.reservedLayoutSize = hasImage ? CGSize(width: 18, height: 18) : .zero
            } else {
                content.directionalLayoutMargins.leading = metrics.baseLeading
                content.imageToTextPadding = hasImage ? content.imageToTextPadding : 0
                content.imageProperties.reservedLayoutSize = hasImage ? CGSize(width: 24, height: 24) : .zero
            }
            #else
            content.directionalLayoutMargins.leading = metrics.baseLeading
            content.directionalLayoutMargins.trailing = hasChildren ? 4 : (isAccessibility ? 12 : 10)
            if self.mode != .pathMultiPicker {
                content.imageToTextPadding = hasImage ? 8 : 0
                let iconSize: CGFloat = isAccessibility ? 28 : 24
                content.imageProperties.reservedLayoutSize = hasImage ? CGSize(width: iconSize, height: iconSize) : .zero
            } else {
                content.imageToTextPadding = hasImage ? content.imageToTextPadding : 0
                content.imageProperties.reservedLayoutSize = hasImage ? CGSize(width: 22, height: 22) : .zero
            }
            #endif

            let isHiddenNoteRow: Bool = {
                if case .note(let nodeID) = itemID {
                    return self.nodeByID[nodeID]?.isHidden ?? false
                }
                return false
            }()
            let isArchivedNoteRow: Bool = {
                if case .note(let nodeID) = itemID {
                    return self.nodeByID[nodeID]?.isArchived ?? false
                }
                return false
            }()
            let isCollapsedLeavesRow: Bool = {
                if case .collapsedLeaves = itemID { return true }
                return false
            }()

            let accent = UIColor.spitiAccent
            if isPlaceholder {
                content.textProperties.color = self.isPinnedSectionDropTargeted ? accent : .secondaryLabel
                content.imageProperties.tintColor = self.isPinnedSectionDropTargeted ? accent : .secondaryLabel
            } else if isCollapsedLeavesRow {
                content.textProperties.color = .secondaryLabel
                content.textProperties.font = UIFont.preferredFont(forTextStyle: .footnote)
                content.imageProperties.tintColor = .tertiaryLabel
            } else if isHiddenNoteRow || isArchivedNoteRow {
                content.textProperties.color = isSelected ? .label : .secondaryLabel
                content.textProperties.colorTransformer = nil
                content.imageProperties.tintColor = isSelected ? .secondaryLabel : .tertiaryLabel
                content.imageProperties.tintColorTransformer = nil
            } else if isSelected {
                content.textProperties.color = .label
                content.textProperties.colorTransformer = nil
                content.imageProperties.tintColor = .label
                content.imageProperties.tintColorTransformer = nil
            } else {
                content.imageProperties.tintColor = .secondaryLabel
            }
            listCell.contentConfiguration = content

            var bg = UIBackgroundConfiguration.listSidebarCell().updated(for: state)
            let isPickerSelected: Bool = {
                guard self.mode == .pathMultiPicker,
                      case .note(let nodeID) = itemID,
                      let node = self.nodeByID[nodeID] else { return false }
                return self.selectedFilterPathsLower.contains(
                    QuickOpenPathFormatting.normalizedFilterPath(node.logicalPath)
                )
            }()

            if isPickerSelected {
                bg.visualEffect = nil
                bg.backgroundColorTransformer = nil
                bg.backgroundColor = .secondarySystemFill
                bg.strokeWidth = 0
            } else if isDropTarget {
                bg.visualEffect = nil
                bg.backgroundColorTransformer = nil
                bg.backgroundColor = accent.withAlphaComponent(0.18)
                bg.strokeColor = accent
                bg.strokeWidth = 1.5
            } else if isPlaceholder {
                bg.visualEffect = nil
                bg.backgroundColorTransformer = nil
                bg.backgroundColor = accent.withAlphaComponent(0.06)
                bg.strokeColor = accent.withAlphaComponent(0.35)
                bg.strokeWidth = 1.0
            } else if isPinnedSectionAmbientTarget {
                bg.visualEffect = nil
                bg.backgroundColorTransformer = nil
                bg.backgroundColor = accent.withAlphaComponent(0.10)
                bg.strokeWidth = 0
            } else if isSelected {
                bg.visualEffect = nil
                bg.backgroundColorTransformer = nil
                bg.backgroundColor = .secondarySystemFill
                bg.strokeWidth = 0
            } else if state.isHighlighted {
                bg.visualEffect = nil
                bg.backgroundColorTransformer = nil
                bg.backgroundColor = .tertiarySystemFill
                bg.strokeWidth = 0
            }
            listCell.backgroundConfiguration = bg
            let currentDepth: Int = {
                switch itemID {
                case .note(let id):
                    return self.depthByNodeID[id] ?? depth
                case .collapsedLeaves(let parentKey, _):
                    return (self.depthByNodeID[parentKey] ?? -1) + 1
                case .pinned, .pinnedDropPlaceholder:
                    return 0
                }
            }()
            listCell.setTreeGuideDepth(currentDepth)

            let rowUnseenKind = self.mode == .pathMultiPicker ? .none : self.unseenKind(for: itemID)
            let unreadDotLeading = metrics.unreadDotLeading(
                forDepth: currentDepth,
                dotDiameter: WorkspaceSidebarTreeCell.unreadDotDiameter
            )
            listCell.setUnread(rowUnseenKind != .none, leadingOffset: unreadDotLeading)
            let unseenAccessibilitySuffix: String? = switch rowUnseenKind {
            case .none: nil
            case .direct: "Unread changes"
            case .descendant: "Contains unread changes"
            }

            if case .note(let nodeID) = itemID {
                let notePath = self.nodeByID[nodeID]?.notePath ?? nodeID
                let isExpanded = self.expandedNodeIDs.contains(nodeID)
                if self.mode == .pathMultiPicker {
                    listCell.configurePickerAccessories(
                        isSelected: isPickerSelected,
                        hasChildren: hasChildren,
                        isExpanded: isExpanded,
                        title: title,
                        notePath: notePath,
                        isAccessibility: isAccessibility
                    ) { [weak self] in
                        self?.toggleExpansion(nodeID: nodeID)
                    }
                    var valueParts: [String] = [isPickerSelected ? "Selected" : "Not selected"]
                    if hasChildren {
                        let stateText = isExpanded ? "Expanded" : "Collapsed"
                        valueParts.append("Level \(depth + 1), \(stateText)")
                    } else if depth > 0 {
                        valueParts.append("Level \(depth + 1)")
                    }
                    listCell.accessibilityValue = valueParts.joined(separator: ", ")
                    listCell.accessibilityTraits = isPickerSelected ? [.button, .selected] : [.button]
                    if hasChildren {
                        listCell.accessibilityCustomActions = [
                            UIAccessibilityCustomAction(name: isExpanded ? "Collapse" : "Expand") { [weak self] _ in
                                self?.toggleExpansion(nodeID: nodeID)
                                return true
                            }
                        ]
                    } else {
                        listCell.accessibilityCustomActions = nil
                    }
                } else {
                    let rowQuickActions = self.quickActionsForPath?(notePath) ?? []
                    let showsDisclosure = hasChildren && !self.isFlatForestMode
                    listCell.configureDisclosureCaret(
                        isVisible: showsDisclosure,
                        isExpanded: isExpanded,
                        title: title,
                        notePath: notePath,
                        isSelected: isSelected && !isDropTarget,
                        isAccessibility: isAccessibility
                    ) { [weak self] in
                        self?.toggleExpansion(nodeID: nodeID)
                    }

                    var valueParts: [String] = []
                    if showsDisclosure {
                        let stateText = isExpanded ? "Expanded" : "Collapsed"
                        let countText = childCount == 1 ? "1 item" : "\(childCount) items"
                        valueParts.append("Level \(depth + 1), \(stateText), \(countText)")
                    } else if depth > 0 {
                        valueParts.append("Level \(depth + 1)")
                    }
                    if let unseenAccessibilitySuffix {
                        valueParts.append(unseenAccessibilitySuffix)
                    }
                    if isHiddenNoteRow {
                        valueParts.append("Hidden")
                    }
                    if isArchivedNoteRow {
                        valueParts.append("Archived")
                    }
                    listCell.accessibilityValue = valueParts.isEmpty ? nil : valueParts.joined(separator: ", ")

                    var customActions: [UIAccessibilityCustomAction] = []
                    if let onRunQuickAction = self.onRunQuickAction {
                        for resolved in rowQuickActions {
                            customActions.append(
                                UIAccessibilityCustomAction(name: resolved.action.name) { _ in
                                    onRunQuickAction(resolved)
                                    return true
                                }
                            )
                        }
                    }
                    if hasChildren {
                        customActions.append(
                            UIAccessibilityCustomAction(name: isExpanded ? "Collapse" : "Expand") { [weak self] _ in
                                self?.toggleExpansion(nodeID: nodeID)
                                return true
                            }
                        )
                    }
                    if let node = self.nodeByID[nodeID] {
                        let subtreeUnseen = WorkspaceSidebarTree.unseenSubtreePaths(for: node, in: self.unseenPathsLower)
                        if rowUnseenKind == .direct {
                            customActions.append(
                                UIAccessibilityCustomAction(name: "Mark as Seen") { [weak self] _ in
                                    self?.onMarkSeen?([node.notePath])
                                    return true
                                }
                            )
                        }
                        if subtreeUnseen.count > (rowUnseenKind == .direct ? 1 : 0) {
                            customActions.append(
                                UIAccessibilityCustomAction(name: "Mark All as Seen") { [weak self] _ in
                                    self?.onMarkSeen?(subtreeUnseen)
                                    return true
                                }
                            )
                        }
                    }
                    listCell.accessibilityCustomActions = customActions.isEmpty ? nil : customActions
                }
            } else if case .pinned(let path) = itemID, let summary = self.pinnedViewSummariesByPath[path.lowercased()] {
                let matchingCount = summary.view.showMatchingCount ? summary.matchingCount : nil
                listCell.configureMatchingCount(matchingCount)
                var parts: [String] = []
                if let matchingCount {
                    parts.append("\(matchingCount) items")
                }
                if let unseenAccessibilitySuffix {
                    parts.append(unseenAccessibilitySuffix)
                }
                listCell.accessibilityValue = parts.isEmpty ? nil : parts.joined(separator: ", ")
                listCell.accessibilityCustomActions = nil
            } else {
                listCell.clearAccessories()
                listCell.accessibilityValue = unseenAccessibilitySuffix
                if rowUnseenKind == .direct {
                    let markPath: String? = switch itemID {
                    case .pinned(let path): path
                    default: nil
                    }
                    if let markPath {
                        listCell.accessibilityCustomActions = [
                            UIAccessibilityCustomAction(name: "Mark as Seen") { [weak self] _ in
                                self?.onMarkSeen?([markPath])
                                return true
                            },
                        ]
                    } else {
                        listCell.accessibilityCustomActions = nil
                    }
                } else {
                    listCell.accessibilityCustomActions = nil
                }
            }
        }
        cell.setNeedsUpdateConfiguration()
    }

    private static func emojiImage(_ icon: String, pointSize: CGFloat) -> UIImage {
        let text = icon as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: pointSize)]
        let measured = text.size(withAttributes: attributes)
        let size = CGSize(width: ceil(measured.width), height: ceil(measured.height))
        return UIGraphicsImageRenderer(size: size).image { _ in
            text.draw(at: .zero, withAttributes: attributes)
        }.withRenderingMode(.alwaysOriginal)
    }

    private static func scaledSidebarIcon(_ image: UIImage, pointSize: CGFloat) -> UIImage {
        let targetSize = CGSize(width: pointSize, height: pointSize)
        let src = image.size
        guard src.width > 0, src.height > 0 else {
            return image.withRenderingMode(.alwaysOriginal)
        }
        let scale = min(targetSize.width / src.width, targetSize.height / src.height)
        let drawSize = CGSize(width: src.width * scale, height: src.height * scale)
        let origin = CGPoint(
            x: (targetSize.width - drawSize.width) / 2,
            y: (targetSize.height - drawSize.height) / 2
        )
        return UIGraphicsImageRenderer(size: targetSize).image { _ in
            image.draw(in: CGRect(origin: origin, size: drawSize))
        }.withRenderingMode(.alwaysOriginal)
    }

    private func toggleExpansion(nodeID: String) {
        if expandedNodeIDs.contains(nodeID) {
            expandedNodeIDs.remove(nodeID)
        } else {
            expandedNodeIDs.insert(nodeID)
        }
        onExpandedChange?(expandedNodeIDs)
        unseenKindByNodeID = WorkspaceSidebarTree.unseenKindByNodeID(
            in: displayedTree,
            unseenPaths: unseenPathsLower,
            expandedNodeIDs: expandedNodeIDs
        )
        isApplyingProgrammaticState = true
        applyNotesSectionSnapshot()
        isApplyingProgrammaticState = false
        syncCollectionViewSelection()
        if let indexPath = dataSource.indexPath(for: .note(nodeID)),
           let cell = collectionView.cellForItem(at: indexPath) {
            cell.setNeedsUpdateConfiguration()
        }
        updateTreeGuidesOverlay()
    }

    private var shouldShowPinnedSection: Bool {
        guard mode == .fullSidebar || mode == .compactDrawer else { return false }
        return !currentPinnedItems.isEmpty || isShowingPinnedDropZone
    }

    private func isPathPinned(_ path: String) -> Bool {
        pinnedPathsLower.contains(path.lowercased())
    }

    private func setShowingPinnedDropZone(_ showing: Bool, animated: Bool) {
        guard isShowingPinnedDropZone != showing else { return }
        isShowingPinnedDropZone = showing
        guard isViewLoaded else { return }
        syncPinnedSectionOnly(animated: animated)
    }

    private func syncPinnedSectionOnly(animated: Bool) {
        isApplyingProgrammaticState = true
        defer { isApplyingProgrammaticState = false }

        let showPinned = shouldShowPinnedSection
        var mainSnapshot = dataSource.snapshot()
        if showPinned && !mainSnapshot.sectionIdentifiers.contains(.pinned) {
            if mainSnapshot.sectionIdentifiers.contains(.top) {
                mainSnapshot.insertSections([.pinned], afterSection: .top)
            } else if mainSnapshot.sectionIdentifiers.contains(.notes) {
                mainSnapshot.insertSections([.pinned], beforeSection: .notes)
            } else {
                mainSnapshot.appendSections([.pinned])
            }
            dataSource.apply(mainSnapshot, animatingDifferences: animated)
        } else if !showPinned && mainSnapshot.sectionIdentifiers.contains(.pinned) {
            mainSnapshot.deleteSections([.pinned])
            dataSource.apply(mainSnapshot, animatingDifferences: animated)
            return
        }

        if showPinned {
            var pinnedSnapshot = NSDiffableDataSourceSectionSnapshot<RowID>()
            if currentPinnedItems.isEmpty {
                pinnedSnapshot.append([.pinnedDropPlaceholder])
            } else {
                pinnedSnapshot.append(currentPinnedItems.map { RowID.pinned($0.path) })
            }
            dataSource.apply(pinnedSnapshot, to: .pinned, animatingDifferences: animated)
        }
    }

    private func applySnapshots(
        treeChanged: Bool,
        pinnedChanged: Bool,
        expandedChanged: Bool = true,
        changedNodeIDs: [String]? = nil,
        changedPinnedPaths: [String]? = nil
    ) {
        isApplyingProgrammaticState = true
        defer { isApplyingProgrammaticState = false }

        let showPinned = shouldShowPinnedSection
        var desiredSections: [Section] = []
        if showsTopSection { desiredSections.append(.top) }
        if showPinned { desiredSections.append(.pinned) }
        desiredSections.append(.notes)

        var mainSnapshot = dataSource.snapshot()
        var sectionsReset = false
        if mainSnapshot.sectionIdentifiers.isEmpty {
            mainSnapshot.appendSections(desiredSections)
            dataSource.apply(mainSnapshot, animatingDifferences: false)
            sectionsReset = true
        } else if mainSnapshot.sectionIdentifiers != desiredSections {
            mainSnapshot.deleteAllItems()
            mainSnapshot.appendSections(desiredSections)
            dataSource.apply(mainSnapshot, animatingDifferences: false)
            sectionsReset = true
        }

        if showsTopSection && (sectionsReset || treeChanged) {
            let topSnapshot = NSDiffableDataSourceSectionSnapshot<RowID>()
            dataSource.apply(topSnapshot, to: .top, animatingDifferences: false)
        }

        if showPinned && (sectionsReset || pinnedChanged) {
            var pinnedSnapshot = NSDiffableDataSourceSectionSnapshot<RowID>()
            if currentPinnedItems.isEmpty {
                pinnedSnapshot.append([.pinnedDropPlaceholder])
            } else {
                pinnedSnapshot.append(currentPinnedItems.map { RowID.pinned($0.path) })
            }
            dataSource.apply(pinnedSnapshot, to: .pinned, animatingDifferences: false)
        }

        if sectionsReset || treeChanged || expandedChanged {
            applyNotesSectionSnapshot()
        }

        if treeChanged || pinnedChanged {
            var itemsToReconfigure: [RowID] = []
            if pinnedChanged {
                let pathsToReconfigure = changedPinnedPaths ?? currentPinnedItems.map(\.path)
                itemsToReconfigure.append(contentsOf: pathsToReconfigure.map { RowID.pinned($0) })
            }
            if treeChanged {
                let nodesToReconfigure = changedNodeIDs ?? Array(nodeByID.keys)
                itemsToReconfigure.append(contentsOf: nodesToReconfigure.map { RowID.note($0) })
            }
            if !itemsToReconfigure.isEmpty {
                var current = dataSource.snapshot()
                let existing = itemsToReconfigure.filter { current.indexOfItem($0) != nil }
                if !existing.isEmpty {
                    current.reconfigureItems(existing)
                    dataSource.apply(current, animatingDifferences: false)
                }
            }
        }
    }

    private func activeSelectedNotePathsLower() -> Set<String> {
        var active: Set<String> = []
        if case .note(let path) = currentSelection {
            active.insert(path.lowercased())
        }
        return active
    }

    private func applyNotesSectionSnapshot() {
        var notesSnapshot = NSDiffableDataSourceSectionSnapshot<RowID>()
        let nodesToShow = displayedTree
        if !nodesToShow.isEmpty {
            let shouldCollapseLeaves = (mode == .fullSidebar || mode == .compactDrawer)
            let activePaths = activeSelectedNotePathsLower()
            func appendNodes(_ nodes: [WorkspaceSidebarNode], to parent: RowID?, parentKey: String, directory: String) {
                let displayNodes: [WorkspaceSidebarNode]
                let collapsedCount: Int
                let allowLeafCollapse = shouldCollapseLeaves && !(projectionKind == .multiRoot && parent == nil)
                if allowLeafCollapse {
                    let window = collapseWindowForDirectory?(directory) ?? .default
                    let partition = WorkspaceSidebarTree.partitionSiblingsForDisplay(
                        nodes,
                        isExpanded: expandedCollapsedLeafParents.contains(parentKey),
                        collapseWindow: window,
                        activeNotePaths: activePaths,
                        recentlyOpenedAtByPath: recentlyOpenedAtByLowerPath,
                        unseenPaths: unseenPathsLower,
                        liveUpdatedAtForPath: liveUpdatedAtForPath
                    )
                    displayNodes = partition.visibleNodes
                    collapsedCount = partition.collapsedCount
                } else {
                    displayNodes = nodes
                    collapsedCount = 0
                }

                var ids = displayNodes.map { RowID.note($0.id) }
                if collapsedCount > 0 {
                    ids.append(.collapsedLeaves(parentKey: parentKey, count: collapsedCount))
                }
                notesSnapshot.append(ids, to: parent)
                if !isFlatForestMode {
                    for node in displayNodes {
                        if let children = node.children, !children.isEmpty {
                            let rowID = RowID.note(node.id)
                            appendNodes(children, to: rowID, parentKey: node.id, directory: node.childDirectory)
                            if expandedNodeIDs.contains(node.id) {
                                notesSnapshot.expand([rowID])
                            }
                        }
                    }
                }
            }
            let rootKey = notesRootDestinationNodeID ?? "__root__"
            let rootDirectory = notesRootDestinationDirectory ?? ""
            appendNodes(nodesToShow, to: nil, parentKey: rootKey, directory: rootDirectory)
        }
        dataSource.apply(notesSnapshot, to: .notes, animatingDifferences: false)
        updateEmptyRootsUnavailableConfiguration()
        updateTreeGuidesOverlay()
    }

    private func updateEmptyRootsUnavailableConfiguration() {
        if let layoutName = emptyRootsLayoutName, displayedTree.isEmpty, mode != .pathMultiPicker {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "folder.badge.questionmark")
            config.text = "No active roots in \(layoutName)"
            config.secondaryText = "The folders in this layout were moved or deleted."
            if let onAddRootsForEmptyLayout {
                var addBtn = UIButton.Configuration.borderedProminent()
                addBtn.title = "Add Roots…"
                config.button = addBtn
                config.buttonProperties.primaryAction = UIAction { _ in
                    onAddRootsForEmptyLayout()
                }
            }
            if let onSwitchToDefaultLayout {
                var defaultBtn = UIButton.Configuration.borderless()
                defaultBtn.title = "Switch to Default"
                config.secondaryButton = defaultBtn
                config.secondaryButtonProperties.primaryAction = UIAction { _ in
                    onSwitchToDefaultLayout()
                }
            }
            self.contentUnavailableConfiguration = config
        } else if self.contentUnavailableConfiguration != nil {
            self.contentUnavailableConfiguration = nil
        }
    }

    private func rowID(for selection: WorkspaceSidebarSelection?) -> RowID? {
        switch selection {
        case .note(let path):
            if let pinnedPath = lastSelectedPinnedPath,
               pinnedPath.caseInsensitiveCompare(path) == .orderedSame,
               pinnedByPath[pinnedPath] != nil {
                return .pinned(pinnedPath)
            }
            if let id = nodeIDByLowerPath[path.lowercased()] {
                return .note(id)
            }
            if let pinnedMatch = pinnedByPath.keys.first(where: { $0.caseInsensitiveCompare(path) == .orderedSame }) {
                return .pinned(pinnedMatch)
            }
            return nil
        case .empty, .search, .newDraft, .web, .pluginPane, .whatsNew, .pendingUpdates, .none:
            return nil
        }
    }

    private func syncCollectionViewSelection() {
        isApplyingProgrammaticState = true
        defer { isApplyingProgrammaticState = false }

        let targetIndexPaths: [IndexPath]
        if multiSelectedNoteIDs.count > 1 {
            targetIndexPaths = multiSelectedNoteIDs.compactMap { dataSource.indexPath(for: .note($0)) }
        } else if let targetRow = rowID(for: currentSelection),
                  let targetIndexPath = dataSource.indexPath(for: targetRow) {
            targetIndexPaths = [targetIndexPath]
        } else {
            targetIndexPaths = []
        }

        let targetSet = Set(targetIndexPaths)
        let selectedIndexPaths = collectionView.indexPathsForSelectedItems ?? []
        for existing in selectedIndexPaths where !targetSet.contains(existing) {
            collectionView.deselectItem(at: existing, animated: false)
        }
        for target in targetIndexPaths where !selectedIndexPaths.contains(target) {
            collectionView.selectItem(at: target, animated: false, scrollPosition: [])
        }
        updateTreeGuidesOverlay()
    }

    private func orderedSelectedNodes() -> [WorkspaceSidebarNode] {
        let selectedIndexPaths = (collectionView.indexPathsForSelectedItems ?? []).sorted()
        var nodes: [WorkspaceSidebarNode] = []
        var seen = Set<String>()
        for indexPath in selectedIndexPaths {
            guard let itemID = dataSource.itemIdentifier(for: indexPath),
                  case .note(let id) = itemID,
                  let node = nodeByID[id],
                  seen.insert(node.notePath.lowercased()).inserted else {
                continue
            }
            nodes.append(node)
        }
        return nodes
    }

    private func orderedSelectedNotePaths() -> [String] {
        orderedSelectedNodes().map(\.notePath)
    }

    private func applyMultiSelection(noteIDs: Set<String>) {
        isApplyingProgrammaticState = true
        defer { isApplyingProgrammaticState = false }
        multiSelectedNoteIDs = noteIDs
        let targetIndexPaths = Set(noteIDs.compactMap { dataSource.indexPath(for: .note($0)) })
        for existing in collectionView.indexPathsForSelectedItems ?? [] where !targetIndexPaths.contains(existing) {
            collectionView.deselectItem(at: existing, animated: false)
        }
        for target in targetIndexPaths {
            collectionView.selectItem(at: target, animated: false, scrollPosition: [])
        }
        if noteIDs.count > 1 {
            becomeFirstResponder()
        }
        updateTreeGuidesOverlay()
    }

    #if targetEnvironment(macCatalyst)
    private func hoverTarget(
        for itemID: RowID,
        bridgeID: ObjectIdentifier,
        catalog: LogicalPathCatalog
    ) -> NavigationHoverTarget? {
        switch itemID {
        case .pinned(let path):
            return .sidebarSelection(
                id: "sidebar-\(bridgeID)-pinned-\(path)",
                selection: .note(path: path),
                catalog: catalog,
                surface: .pinned,
                visibility: .modifiersOnly
            )
        case .note(let id):
            guard let node = nodeByID[id] else { return nil }
            return .sidebarSelection(
                id: "sidebar-\(bridgeID)-note-\(id)",
                selection: .note(path: node.notePath),
                catalog: catalog,
                surface: .sidebar,
                visibility: .modifiersOnly,
                excludedModifiers: [[.shift], [.command]]
            )
        case .pinnedDropPlaceholder, .collapsedLeaves:
            return nil
        }
    }

    private func resolvedSidebarDisposition(for itemID: RowID) -> OpenDisposition {
        let tracked = NavigationModifiers(uiKeyModifierFlags: modifierTracker.latestModifierFlags)
        guard let catalog = pathCatalog,
              let target = hoverTarget(for: itemID, bridgeID: ObjectIdentifier(self), catalog: catalog) else {
            return .currentPane
        }
        return WorkspaceNavigationPolicy.resolveCurrentMacClick(
            support: target.support,
            surface: target.surface,
            trackedModifiers: tracked,
            excludedModifiers: target.excludedModifiers,
            hoverPreview: hoverPreview
        )
    }
    #endif

    private func selectSingleRow(at indexPath: IndexPath, itemID: RowID) {
        #if targetEnvironment(macCatalyst)
        hoverBridge?.clearHover()
        hoverPreview?.clear()
        #endif
        multiSelectedNoteIDs.removeAll()
        isApplyingProgrammaticState = true
        for existing in collectionView.indexPathsForSelectedItems ?? [] where existing != indexPath {
            collectionView.deselectItem(at: existing, animated: false)
        }
        collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        isApplyingProgrammaticState = false
        updateTreeGuidesOverlay()

        switch itemID {
        case .pinned(let path):
            lastSelectedPinnedPath = path
            selectionAnchorNoteID = nil
            if let entry = pinnedByPath[path] {
                #if targetEnvironment(macCatalyst)
                let sel: WorkspaceSidebarSelection = .note(path: entry.path)
                let disposition = resolvedSidebarDisposition(for: itemID)
                if disposition != .currentPane, let onOpenWithDisposition {
                    onOpenWithDisposition(sel, disposition)
                    return
                }
                #endif
                onOpenPinned?(entry)
            }
        case .pinnedDropPlaceholder:
            break
        case .collapsedLeaves(let parentKey, _):
            collectionView.deselectItem(at: indexPath, animated: false)
            expandedCollapsedLeafParents.insert(parentKey)
            isApplyingProgrammaticState = true
            applyNotesSectionSnapshot()
            isApplyingProgrammaticState = false
            syncCollectionViewSelection()
        case .note(let id):
            let wasAlreadySelected = (rowID(for: currentSelection) == .note(id))
            lastSelectedPinnedPath = nil
            selectionAnchorNoteID = id
            if let node = nodeByID[id] {
                if !isFlatForestMode, !wasAlreadySelected, !(node.children?.isEmpty ?? true), !expandedNodeIDs.contains(id) {
                    expandedNodeIDs.insert(id)
                    onExpandedChange?(expandedNodeIDs)
                    unseenKindByNodeID = WorkspaceSidebarTree.unseenKindByNodeID(
                        in: currentTree,
                        unseenPaths: unseenPathsLower,
                        expandedNodeIDs: expandedNodeIDs
                    )
                    isApplyingProgrammaticState = true
                    applyNotesSectionSnapshot()
                    isApplyingProgrammaticState = false
                    syncCollectionViewSelection()
                    if let updatedPath = dataSource.indexPath(for: .note(id)),
                       let cell = collectionView.cellForItem(at: updatedPath) {
                        cell.setNeedsUpdateConfiguration()
                    }
                }
                #if targetEnvironment(macCatalyst)
                let noteSel: WorkspaceSidebarSelection = .note(path: node.notePath)
                let disposition = resolvedSidebarDisposition(for: itemID)
                if disposition != .currentPane, let onOpenWithDisposition {
                    onOpenWithDisposition(noteSel, disposition)
                    return
                }
                #endif
                onSelect?(.note(path: node.notePath))
            }
        }
    }

    private func setHighlightedDropRow(_ next: RowID?) {
        guard highlightedDropRowID != next else { return }
        let previous = highlightedDropRowID
        highlightedDropRowID = next
        for row in [previous, next].compactMap({ $0 }) {
            if let indexPath = dataSource.indexPath(for: row),
               let cell = collectionView.cellForItem(at: indexPath) {
                cell.setNeedsUpdateConfiguration()
            }
        }
        updateTreeGuidesOverlay()
    }

    private func refreshSectionHeader(_ section: Section) {
        guard let sectionIndex = dataSource.snapshot().indexOfSection(section),
              let header = collectionView.supplementaryView(
                  forElementKind: UICollectionView.elementKindSectionHeader,
                  at: IndexPath(item: 0, section: sectionIndex)
              ) as? UICollectionViewListCell else {
            return
        }
        header.setNeedsUpdateConfiguration()
    }

    private func refreshPinnedCells() {
        guard let sectionIndex = dataSource.snapshot().indexOfSection(.pinned) else { return }
        let count = collectionView.numberOfItems(inSection: sectionIndex)
        for item in 0..<count {
            if let cell = collectionView.cellForItem(at: IndexPath(item: item, section: sectionIndex)) {
                cell.setNeedsUpdateConfiguration()
            }
        }
    }

    private func setPinnedSectionDropTargeted(_ targeted: Bool) {
        guard isPinnedSectionDropTargeted != targeted else { return }
        isPinnedSectionDropTargeted = targeted
        refreshSectionHeader(.pinned)
        refreshPinnedCells()
    }

    private func setNotesSectionUnpinTargeted(_ targeted: Bool) {
        guard isNotesSectionUnpinTargeted != targeted else { return }
        isNotesSectionUnpinTargeted = targeted
        refreshSectionHeader(.notes)
    }

    private func setNotesSectionMoveTargeted(_ targeted: Bool) {
        guard isNotesSectionMoveTargeted != targeted else { return }
        isNotesSectionMoveTargeted = targeted
        refreshSectionHeader(.notes)
    }

    private func clearDropHighlights() {
        setHighlightedDropRow(nil)
        setPinnedSectionDropTargeted(false)
        setNotesSectionUnpinTargeted(false)
        setNotesSectionMoveTargeted(false)
    }

    // MARK: - UICollectionViewDelegate

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        guard let itemID = dataSource.itemIdentifier(for: indexPath) else { return true }
        return itemID != .pinnedDropPlaceholder
    }

    func collectionView(_ collectionView: UICollectionView, shouldDeselectItemAt indexPath: IndexPath) -> Bool {
        guard !isApplyingProgrammaticState else { return true }
        guard let itemID = dataSource.itemIdentifier(for: indexPath) else { return true }
        let modifiers = modifierTracker.latestModifierFlags
        let isCommand = modifiers.contains(.command)
        let isShift = modifiers.contains(.shift)

        if case .note(let id) = itemID {
            if isCommand {
                var updated = currentMultiSelectedNoteIDs()
                if updated.count > 1 {
                    updated.remove(id)
                    multiSelectedNoteIDs = updated.count > 1 ? updated : []
                    return true
                }
                return false
            }
            if isShift {
                handleShiftSelection(to: indexPath, targetNoteID: id)
                return false
            }
            if multiSelectedNoteIDs.count > 1 {
                selectSingleRow(at: indexPath, itemID: itemID)
                return false
            }
        }
        return false
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard !isApplyingProgrammaticState else { return }
        guard let itemID = dataSource.itemIdentifier(for: indexPath) else { return }
        if mode == .pathMultiPicker {
            collectionView.deselectItem(at: indexPath, animated: false)
            if case .note(let id) = itemID, let node = nodeByID[id] {
                UISelectionFeedbackGenerator().selectionChanged()
                onToggleFilterPath?(node.logicalPath)
            }
            return
        }
        let rawModifiers = modifierTracker.latestModifierFlags
        let navModifiers = NavigationModifiers(uiKeyModifierFlags: rawModifiers)

        if case .note(let id) = itemID {
            if navModifiers == [.shift] {
                handleShiftSelection(to: indexPath, targetNoteID: id)
                return
            }
            if navModifiers == [.command] {
                var updated = currentMultiSelectedNoteIDs()
                updated.insert(id)
                selectionAnchorNoteID = id
                if updated.count > 1 {
                    applyMultiSelection(noteIDs: updated)
                    return
                }
            }
        }

        selectSingleRow(at: indexPath, itemID: itemID)
    }

    private func currentMultiSelectedNoteIDs() -> Set<String> {
        if !multiSelectedNoteIDs.isEmpty {
            return multiSelectedNoteIDs
        }
        if case .note(let path) = currentSelection,
           let id = nodeIDByLowerPath[path.lowercased()] {
            return [id]
        }
        return []
    }

    private func handleShiftSelection(to indexPath: IndexPath, targetNoteID: String) {
        let anchorID = selectionAnchorNoteID ?? {
            if case .note(let path) = currentSelection {
                return nodeIDByLowerPath[path.lowercased()]
            }
            return nil
        }()

        guard let anchorID,
              let anchorIndexPath = dataSource.indexPath(for: .note(anchorID)),
              anchorIndexPath.section == indexPath.section else {
            selectSingleRow(at: indexPath, itemID: .note(targetNoteID))
            return
        }

        let lower = min(anchorIndexPath.item, indexPath.item)
        let upper = max(anchorIndexPath.item, indexPath.item)
        var rangedIDs: Set<String> = []
        for row in lower...upper {
            let candidate = IndexPath(item: row, section: indexPath.section)
            if let candidateItem = dataSource.itemIdentifier(for: candidate),
               case .note(let candidateID) = candidateItem {
                rangedIDs.insert(candidateID)
            }
        }
        if rangedIDs.count <= 1 {
            selectSingleRow(at: indexPath, itemID: .note(targetNoteID))
        } else {
            applyMultiSelection(noteIDs: rangedIDs)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard mode != .pathMultiPicker else { return nil }
        guard let itemID = dataSource.itemIdentifier(for: indexPath) else { return nil }
        switch itemID {
        case .pinnedDropPlaceholder, .collapsedLeaves:
            return nil
        case .pinned(let path):
            guard let entry = pinnedByPath[path] else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                let open = UIAction(title: "Open", image: UIImage(systemName: entry.isContact ? "person.crop.circle" : "doc.text")) { _ in
                    self?.lastSelectedPinnedPath = path
                    self?.onOpenPinned?(entry)
                }
                var actions: [UIMenuElement] = [open]
                if let splitActions = self?.splitMenuActions(for: .note(path: path)), !splitActions.isEmpty {
                    actions.append(UIMenu(options: .displayInline, children: splitActions))
                }
                if self?.unseenPathsLower.contains(path.lowercased()) == true {
                    actions.append(
                        UIAction(title: "Mark as Seen", image: UIImage(systemName: "checkmark.circle")) { _ in
                            self?.onMarkSeen?([path])
                        }
                    )
                }
                let unpin = UIAction(title: "Unpin", image: UIImage(systemName: "pin.slash")) { _ in
                    self?.onSetPinned?(path, false)
                }
                actions.append(unpin)
                return UIMenu(children: actions)
            }
        case .note(let id):
            guard let node = nodeByID[id] else { return nil }
            if multiSelectedNoteIDs.count > 1 && multiSelectedNoteIDs.contains(id) {
                let paths = orderedSelectedNotePaths()
                let count = paths.count
                return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                    let deleteAll = UIAction(
                        title: "Delete \(count) Notes",
                        image: UIImage(systemName: "trash"),
                        attributes: .destructive
                    ) { _ in
                        self?.onDeleteNotes?(paths)
                    }
                    return UIMenu(children: [deleteAll])
                }
            }

            let isPinned = isPathPinned(node.notePath)
            let hasChildren = !(node.children?.isEmpty ?? true)
            let isExpanded = expandedNodeIDs.contains(node.id)
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                var actions: [UIMenuElement] = [
                    UIAction(title: "Open", image: UIImage(systemName: node.systemImage)) { _ in
                        self?.lastSelectedPinnedPath = nil
                        self?.onSelect?(.note(path: node.notePath))
                    },
                ]
                if let splitActions = self?.splitMenuActions(for: .note(path: node.notePath)), !splitActions.isEmpty {
                    actions.append(UIMenu(options: .displayInline, children: splitActions))
                }
                if hasChildren {
                    actions.append(
                        UIAction(
                            title: isExpanded ? "Collapse" : "Expand",
                            image: UIImage(systemName: isExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                        ) { _ in
                            self?.toggleExpansion(nodeID: node.id)
                        }
                    )
                }
                if let self {
                    let isDirectUnseen = self.unseenPathsLower.contains(node.notePath.lowercased())
                    let subtreeUnseen = WorkspaceSidebarTree.unseenSubtreePaths(for: node, in: self.unseenPathsLower)
                    if isDirectUnseen {
                        actions.append(
                            UIAction(title: "Mark as Seen", image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in
                                self?.onMarkSeen?([node.notePath])
                            }
                        )
                    }
                    if subtreeUnseen.count > (isDirectUnseen ? 1 : 0) {
                        actions.append(
                            UIAction(title: "Mark All as Seen", image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in
                                self?.onMarkSeen?(subtreeUnseen)
                            }
                        )
                    }
                }
                actions.append(
                    UIAction(
                        title: isPinned ? "Unpin" : "Pin",
                        image: UIImage(systemName: isPinned ? "pin.slash" : "pin")
                    ) { _ in
                        self?.onSetPinned?(node.notePath, !isPinned)
                    }
                )
                if let rowQuickActions = self?.quickActionsForPath?(node.notePath),
                   !rowQuickActions.isEmpty,
                   self?.onRunQuickAction != nil {
                    let quickMenuItems = rowQuickActions.map { resolved in
                        UIAction(
                            title: resolved.action.name,
                            image: UIImage(systemName: resolved.action.icon)
                        ) { _ in
                            self?.onRunQuickAction?(resolved)
                        }
                    }
                    actions.append(UIMenu(options: .displayInline, children: quickMenuItems))
                }
                if (node.isDirectory || !(node.children?.isEmpty ?? true)),
                   let scope = WorkspaceLayoutScope.rootScopePath(from: node.logicalPath) {
                    var layoutActions: [UIMenuElement] = []
                    if let layouts = self?.customLayoutsForMenu, !layouts.isEmpty, let onAdd = self?.onAddFolderToLayout {
                        let addChildren = layouts.map { layout in
                            let resolved = SidebarSwitcherLayoutPresentation.resolvedIcon(
                                for: layout,
                                sidebarTree: self?.currentTree ?? [],
                                folderIconImage: self?.folderIconImage,
                                noteIconImage: self?.noteIconImage
                            )
                            let actionTitle: String
                            let actionImage: UIImage?
                            switch resolved {
                            case .emoji(let emoji):
                                actionTitle = "\(emoji) \(layout.name)"
                                actionImage = nil
                            case .image(let img):
                                actionTitle = layout.name
                                actionImage = img
                            case nil:
                                actionTitle = layout.name
                                actionImage = UIImage(systemName: "folder.badge.plus")
                            }
                            return UIAction(title: actionTitle, image: actionImage) { _ in
                                onAdd(scope, layout.id)
                            }
                        }
                        layoutActions.append(
                            UIMenu(title: "Add Root to Layout", image: UIImage(systemName: "square.grid.2x2"), children: addChildren)
                        )
                    }
                    if let onOpenNew = self?.onOpenFolderInNewLayout {
                        layoutActions.append(
                            UIAction(title: "Open in New Layout…", image: UIImage(systemName: "plus.square.on.square")) { _ in
                                onOpenNew(scope)
                            }
                        )
                    }
                    if !layoutActions.isEmpty {
                        actions.append(UIMenu(options: .displayInline, children: layoutActions))
                    }
                }
                if self?.onOpenAppearance != nil {
                    actions.append(
                        UIAction(title: "Settings", image: UIImage(systemName: "gearshape")) { _ in
                            self?.onOpenAppearance?(node.notePath, node.title)
                        }
                    )
                }
                if self?.mode == .fullSidebar,
                   let topLevelDir = self?.notesRootDestinationDirectory,
                   WorkspaceSidebarTree.canMove(node: node, toDirectory: topLevelDir) {
                    actions.append(
                        UIAction(
                            title: "Move to Top Level",
                            image: UIImage(systemName: "arrow.up.to.line")
                        ) { _ in
                            self?.onMoveNode?(node, topLevelDir, nil)
                        }
                    )
                }
                var menuChildren: [UIMenuElement] = [
                    UIMenu(options: .displayInline, children: actions),
                ]
                if !node.isPluginVirtualChild {
                    let deleteAction = UIAction(
                        title: "Delete",
                        image: UIImage(systemName: "trash"),
                        attributes: .destructive
                    ) { _ in
                        self?.onDeleteNotes?([node.notePath])
                    }
                    menuChildren.append(deleteAction)
                }
                return UIMenu(children: menuChildren)
            }
        }
    }

    // MARK: - UICollectionViewDragDelegate

    func collectionView(
        _ collectionView: UICollectionView,
        itemsForBeginning session: UIDragSession,
        at indexPath: IndexPath
    ) -> [UIDragItem] {
        guard let itemID = dataSource.itemIdentifier(for: indexPath) else {
            return []
        }
        switch itemID {
        case .note(let id):
            if multiSelectedNoteIDs.count > 1 && multiSelectedNoteIDs.contains(id) {
                let nodes = orderedSelectedNodes()
                if !nodes.isEmpty {
                    return nodes.map { node in
                        let provider = NSItemProvider(object: node.notePath as NSString)
                        let dragItem = UIDragItem(itemProvider: provider)
                        dragItem.localObject = SidebarDragItem.note(node)
                        return dragItem
                    }
                }
            }
            guard let node = nodeByID[id] else { return [] }
            let provider = NSItemProvider(object: node.notePath as NSString)
            let dragItem = UIDragItem(itemProvider: provider)
            dragItem.localObject = SidebarDragItem.note(node)
            return [dragItem]

        case .pinned(let path):
            guard pinnedByPath[path] != nil else { return [] }
            let provider = NSItemProvider(object: path as NSString)
            let dragItem = UIDragItem(itemProvider: provider)
            dragItem.localObject = SidebarDragItem.pinned(path)
            return [dragItem]

        case .pinnedDropPlaceholder, .collapsedLeaves:
            return []
        }
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionWillBegin session: UIDragSession) {
        guard case .notes(let nodes)? = Self.extractDragPayload(from: session.items) else { return }
        let hasUnpinned = nodes.contains { !isPathPinned($0.notePath) }
        guard hasUnpinned else { return }
        isLocalNoteDragActive = true
        if currentPinnedItems.isEmpty {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isLocalNoteDragActive, self.currentPinnedItems.isEmpty else { return }
                self.setShowingPinnedDropZone(true, animated: true)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionDidEnd session: UIDragSession) {
        isLocalNoteDragActive = false
        clearDropHighlights()
        if isShowingPinnedDropZone {
            setShowingPinnedDropZone(false, animated: true)
        }
    }

    // MARK: - UICollectionViewDropDelegate

    private static func extractDragPayload(from dragItems: [UIDragItem]) -> WorkspaceSidebarDropPayload? {
        var notes: [WorkspaceSidebarNode] = []
        var pinned: [String] = []
        for item in dragItems {
            guard let payload = item.localObject as? SidebarDragItem else { continue }
            switch payload {
            case .note(let node):
                notes.append(node)
            case .pinned(let path):
                pinned.append(path)
            }
        }
        if !notes.isEmpty {
            return .notes(notes)
        }
        if !pinned.isEmpty {
            return .pinned(pinned)
        }
        return nil
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        session.localDragSession != nil
            && Self.extractDragPayload(from: session.items) != nil
    }

    private func sectionHeaderFrame(for section: Section) -> CGRect? {
        guard let sectionIndex = dataSource.snapshot().indexOfSection(section) else { return nil }
        return collectionView.layoutAttributesForSupplementaryElement(
            ofKind: UICollectionView.elementKindSectionHeader,
            at: IndexPath(item: 0, section: sectionIndex)
        )?.frame
    }

    private func pinnedSectionVerticalBounds() -> ClosedRange<CGFloat>? {
        guard let sectionIndex = dataSource.snapshot().indexOfSection(.pinned) else { return nil }
        let headerFrame = sectionHeaderFrame(for: .pinned)
        let itemCount = collectionView.numberOfItems(inSection: sectionIndex)
        let firstItemFrame = itemCount > 0
            ? collectionView.layoutAttributesForItem(at: IndexPath(item: 0, section: sectionIndex))?.frame
            : nil
        let lastItemFrame = itemCount > 0
            ? collectionView.layoutAttributesForItem(at: IndexPath(item: itemCount - 1, section: sectionIndex))?.frame
            : nil

        guard let minY = [headerFrame?.minY, firstItemFrame?.minY].compactMap({ $0 }).min(),
              let rawMaxY = [headerFrame?.maxY, lastItemFrame?.maxY].compactMap({ $0 }).max() else {
            return nil
        }
        var maxY = rawMaxY + 8
        if let notesHeader = sectionHeaderFrame(for: .notes) {
            maxY = min(maxY, notesHeader.minY)
        }
        guard maxY >= minY else { return nil }
        return minY...maxY
    }

    private func notesSectionStartY() -> CGFloat? {
        if let headerFrame = sectionHeaderFrame(for: .notes) {
            return headerFrame.minY
        }
        guard let sectionIndex = dataSource.snapshot().indexOfSection(.notes),
              collectionView.numberOfItems(inSection: sectionIndex) > 0 else {
            return nil
        }
        return collectionView.layoutAttributesForItem(at: IndexPath(item: 0, section: sectionIndex))?.frame.minY
    }

    private func resolveDropTarget(
        at indexPath: IndexPath?,
        location: CGPoint
    ) -> WorkspaceSidebarDropTargetKind {
        if let pinnedHeader = sectionHeaderFrame(for: .pinned),
           pinnedHeader.insetBy(dx: -8, dy: -2).contains(location) {
            return .pinnedSection
        }
        if let indexPath {
            if section(forIndex: indexPath.section) == .pinned {
                return .pinnedSection
            }
            if let itemID = dataSource.itemIdentifier(for: indexPath) {
                switch itemID {
                case .pinned, .pinnedDropPlaceholder:
                    return .pinnedSection
                case .note(let targetID):
                    guard let targetNode = nodeByID[targetID] else { return .outsideDropArea }
                    return .note(targetNode)
                case .collapsedLeaves:
                    return .outsideDropArea
                }
            }
        }
        if let pinnedBounds = pinnedSectionVerticalBounds(), pinnedBounds.contains(location.y) {
            return .pinnedSection
        }
        if let notesStartY = notesSectionStartY(), location.y >= notesStartY {
            return .notesEmptyArea
        }
        return .outsideDropArea
    }

    func collectionView(
        _ collectionView: UICollectionView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        guard session.localDragSession != nil,
              let payload = Self.extractDragPayload(from: session.items) else {
            clearDropHighlights()
            return UICollectionViewDropProposal(operation: .cancel)
        }

        let location = session.location(in: collectionView)
        let target = resolveDropTarget(at: destinationIndexPath, location: location)
        guard let decision = WorkspaceSidebarDropLogic.decide(
            payload: payload,
            target: target,
            pinnedPathsLower: pinnedPathsLower,
            notesRootDirectory: notesRootDestinationDirectory,
            notesRootNodeID: notesRootDestinationNodeID
        ) else {
            clearDropHighlights()
            return UICollectionViewDropProposal(operation: .cancel)
        }

        switch decision {
        case .pin:
            setHighlightedDropRow(nil)
            setNotesSectionUnpinTargeted(false)
            setNotesSectionMoveTargeted(false)
            setPinnedSectionDropTargeted(true)
            return UICollectionViewDropProposal(operation: .copy, intent: .unspecified)

        case .unpin:
            setHighlightedDropRow(nil)
            setPinnedSectionDropTargeted(false)
            setNotesSectionMoveTargeted(false)
            setNotesSectionUnpinTargeted(true)
            return UICollectionViewDropProposal(operation: .move, intent: .unspecified)

        case .move(_, _, let targetNodeID):
            setPinnedSectionDropTargeted(false)
            setNotesSectionUnpinTargeted(false)
            if let targetNodeID, dataSource.indexPath(for: .note(targetNodeID)) != nil {
                setNotesSectionMoveTargeted(false)
                setHighlightedDropRow(.note(targetNodeID))
            } else if target == .notesEmptyArea {
                setHighlightedDropRow(nil)
                setNotesSectionMoveTargeted(true)
            } else {
                setNotesSectionMoveTargeted(false)
                setHighlightedDropRow(nil)
            }
            return UICollectionViewDropProposal(operation: .move, intent: .insertIntoDestinationIndexPath)
        }
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidExit session: UIDropSession) {
        clearDropHighlights()
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidEnd session: UIDropSession) {
        clearDropHighlights()
    }

    func collectionView(
        _ collectionView: UICollectionView,
        performDropWith coordinator: UICollectionViewDropCoordinator
    ) {
        defer { clearDropHighlights() }
        guard let payload = Self.extractDragPayload(from: coordinator.items.map(\.dragItem)) else {
            return
        }
        let location = coordinator.session.location(in: collectionView)
        let target = resolveDropTarget(at: coordinator.destinationIndexPath, location: location)
        guard let decision = WorkspaceSidebarDropLogic.decide(
            payload: payload,
            target: target,
            pinnedPathsLower: pinnedPathsLower,
            notesRootDirectory: notesRootDestinationDirectory,
            notesRootNodeID: notesRootDestinationNodeID
        ) else {
            return
        }

        switch decision {
        case .pin(let paths):
            for path in paths {
                onSetPinned?(path, true)
            }
        case .unpin(let paths):
            for path in paths {
                onSetPinned?(path, false)
            }
        case .move(let sourceNode, let directory, let targetNodeID):
            onMoveNode?(sourceNode, directory, targetNodeID)
        }
    }
}
