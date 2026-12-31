import SpitiExtensionPoints
import SpitiDesignSystem
import SwiftUI
import UIKit
import SpitiCore

// MARK: - Pane Frame Reporting for Spatial Focus Navigation

struct WorkspacePaneFramesPreferenceKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

// MARK: - Native UIKit Split Divider Handle (UIPanGestureRecognizer + UIPointerInteraction)

final class SplitDividerUIView: UIView, UIPointerInteractionDelegate {
    var axis: SplitAxis {
        didSet {
            if oldValue != axis {
                setNeedsLayout()
            }
        }
    }
    var onDragDelta: (CGFloat) -> Void
    var onDragEnded: () -> Void
    var onResetRatio: (() -> Void)?
    private var panRecognizer: UIPanGestureRecognizer?
    private var hoverRecognizer: UIHoverGestureRecognizer?
    private var doubleTapRecognizer: UITapGestureRecognizer?
    private let highlightBar = UIView()
    private(set) var isHovered = false
    private(set) var isDragging = false

    init(
        axis: SplitAxis,
        onDragDelta: @escaping (CGFloat) -> Void,
        onDragEnded: @escaping () -> Void,
        onResetRatio: (() -> Void)? = nil
    ) {
        self.axis = axis
        self.onDragDelta = onDragDelta
        self.onDragEnded = onDragEnded
        self.onResetRatio = onResetRatio
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = true
        isAccessibilityElement = true
        accessibilityTraits = [.adjustable]
        updateAccessibilityLabel()

        highlightBar.backgroundColor = .secondaryLabel
        highlightBar.alpha = 0
        highlightBar.isUserInteractionEnabled = false
        addSubview(highlightBar)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        self.panRecognizer = pan

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hover)
        self.hoverRecognizer = hover

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        self.doubleTapRecognizer = doubleTap

        let pointer = UIPointerInteraction(delegate: self)
        addInteraction(pointer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let barThickness: CGFloat = isDragging ? 3 : 2
        if axis == .vertical {
            highlightBar.frame = CGRect(
                x: (bounds.width - barThickness) / 2,
                y: 0,
                width: barThickness,
                height: bounds.height
            )
        } else {
            highlightBar.frame = CGRect(
                x: 0,
                y: (bounds.height - barThickness) / 2,
                width: bounds.width,
                height: barThickness
            )
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil, isHovered || isDragging {
            isHovered = false
            isDragging = false
            updateHighlightAndCursor()
        }
    }

    func updateAccessibilityLabel() {
        accessibilityLabel = axis == .vertical ? "Resize vertical split" : "Resize horizontal split"
    }

    private var resizeCursorKind: MacCursorKind {
        axis == .vertical ? .resizeLeftRight : .resizeUpDown
    }

    private func updateHighlightAndCursor() {
        let targetAlpha: CGFloat
        if isDragging {
            targetAlpha = 0.55
        } else if isHovered {
            targetAlpha = 0.28
        } else {
            targetAlpha = 0
        }
        highlightBar.alpha = targetAlpha
        setNeedsLayout()

        if isDragging || isHovered {
            MacLinkHoverCursor.set(resizeCursorKind)
        } else {
            MacLinkHoverCursor.set(.arrow)
        }
    }

    @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            isHovered = true
            updateHighlightAndCursor()
        case .ended, .cancelled, .failed:
            isHovered = false
            updateHighlightAndCursor()
        default:
            break
        }
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        onResetRatio?()
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        let translation = recognizer.translation(in: window)
        let delta = axis == .vertical ? translation.x : translation.y
        switch recognizer.state {
        case .began, .changed:
            isDragging = true
            updateHighlightAndCursor()
            onDragDelta(delta)
        case .ended, .cancelled, .failed:
            isDragging = false
            updateHighlightAndCursor()
            onDragEnded()
        default:
            break
        }
    }

    override func accessibilityIncrement() {
        onDragDelta(40)
        onDragEnded()
    }

    override func accessibilityDecrement() {
        onDragDelta(-40)
        onDragEnded()
    }

    func pointerInteraction(
        _ interaction: UIPointerInteraction,
        styleFor region: UIPointerRegion
    ) -> UIPointerStyle? {
        let length: CGFloat = 20
        let shape: UIPointerShape = axis == .vertical
            ? .verticalBeam(length: length)
            : .horizontalBeam(length: length)
        let axes: UIAxis = axis == .vertical ? .horizontal : .vertical
        return UIPointerStyle(shape: shape, constrainedAxes: axes)
    }
}

struct SplitDividerHandleView: UIViewRepresentable {
    let axis: SplitAxis
    let onDragDelta: (CGFloat) -> Void
    let onDragEnded: () -> Void
    var onResetRatio: (() -> Void)? = nil

    func makeUIView(context: Context) -> SplitDividerUIView {
        SplitDividerUIView(
            axis: axis,
            onDragDelta: onDragDelta,
            onDragEnded: onDragEnded,
            onResetRatio: onResetRatio
        )
    }

    func updateUIView(_ uiView: SplitDividerUIView, context: Context) {
        uiView.axis = axis
        uiView.onDragDelta = onDragDelta
        uiView.onDragEnded = onDragEnded
        uiView.onResetRatio = onResetRatio
        uiView.updateAccessibilityLabel()
    }
}

// MARK: - Passive Pane Focus Observer (Never Cancels Child UICollectionView Touches)

private final class PaneFocusTouchRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private weak var targetView: UIView?
    var onTouchDown: () -> Void

    init(targetView: UIView, onTouchDown: @escaping () -> Void) {
        self.targetView = targetView
        self.onTouchDown = onTouchDown
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first,
           let targetView,
           let superview = targetView.superview,
           !targetView.isHidden,
           targetView.window != nil,
           let touchedView = touch.view,
           touchedView.isDescendant(of: superview) {
            let point = touch.location(in: targetView)
            if targetView.bounds.contains(point) {
                onTouchDown()
            }
        }
        state = .failed
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

private final class PaneFocusObserverUIView: UIView {
    var onTouchDown: () -> Void {
        didSet { recognizer?.onTouchDown = onTouchDown }
    }
    var isObserverEnabled: Bool {
        didSet { recognizer?.isEnabled = isObserverEnabled }
    }
    private weak var attachedWindow: UIWindow?
    private var recognizer: PaneFocusTouchRecognizer?

    init(isEnabled: Bool = true, onTouchDown: @escaping () -> Void) {
        self.isObserverEnabled = isEnabled
        self.onTouchDown = onTouchDown
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if let attachedWindow, let recognizer {
            attachedWindow.removeGestureRecognizer(recognizer)
        }
        attachedWindow = nil
        recognizer = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window else { return }
        let gr = PaneFocusTouchRecognizer(targetView: self, onTouchDown: onTouchDown)
        gr.isEnabled = isObserverEnabled
        window.addGestureRecognizer(gr)
        attachedWindow = window
        recognizer = gr
    }

    deinit {
        if let attachedWindow, let recognizer {
            attachedWindow.removeGestureRecognizer(recognizer)
        }
    }
}

private struct PaneFocusObserverView: UIViewRepresentable {
    let isEnabled: Bool
    let onTouchDown: () -> Void

    func makeUIView(context: Context) -> PaneFocusObserverUIView {
        PaneFocusObserverUIView(isEnabled: isEnabled, onTouchDown: onTouchDown)
    }

    func updateUIView(_ uiView: PaneFocusObserverUIView, context: Context) {
        uiView.isObserverEnabled = isEnabled
        uiView.onTouchDown = onTouchDown
    }
}

// MARK: - Recursive Split Tree View

struct WorkspaceSplitTreeView<LeafContent: View>: View {
    let node: SplitNode
    let activePaneID: UUID
    let showsFocusIndicator: Bool
    var isTabActive: Bool = true
    let onFocusPane: (UUID) -> Void
    let onUpdateRatio: (UUID, Double) -> Void
    var onSwapPanes: ((UUID, UUID) -> Void)? = nil
    let leafContent: (WorkspacePaneState, Bool) -> LeafContent

    @State private var dragStartRatios: [UUID: Double] = [:]
    @State private var dropTargetPaneID: UUID? = nil

    var body: some View {
        SplitNodeView(
            node: node,
            activePaneID: activePaneID,
            showsFocusIndicator: showsFocusIndicator,
            isTabActive: isTabActive,
            onFocusPane: onFocusPane,
            onUpdateRatio: onUpdateRatio,
            onSwapPanes: onSwapPanes,
            dragStartRatios: $dragStartRatios,
            dropTargetPaneID: $dropTargetPaneID,
            leafContent: leafContent
        )
    }
}

private struct SplitNodeView<LeafContent: View>: View {
    let node: SplitNode
    let activePaneID: UUID
    let showsFocusIndicator: Bool
    let isTabActive: Bool
    let onFocusPane: (UUID) -> Void
    let onUpdateRatio: (UUID, Double) -> Void
    let onSwapPanes: ((UUID, UUID) -> Void)?
    @Binding var dragStartRatios: [UUID: Double]
    @Binding var dropTargetPaneID: UUID?
    let leafContent: (WorkspacePaneState, Bool) -> LeafContent

    var body: some View {
        switch node {
        case .leaf(let pane):
            let isActive = pane.id == activePaneID
            let isDropTarget = dropTargetPaneID == pane.id
            leafContent(pane, isActive)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: WorkspacePaneFramesPreferenceKey.self,
                            value: [pane.id: geo.frame(in: .named("workspace-split-tree"))]
                        )
                    }
                )
                .overlay {
                    if isDropTarget {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Color(.label).opacity(0.5), lineWidth: 2)
                            .allowsHitTesting(false)
                    } else if showsFocusIndicator {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(
                                isActive ? Color(.label).opacity(0.22) : Color(.separator).opacity(0.35),
                                lineWidth: isActive ? 1.5 : 1
                            )
                            .allowsHitTesting(false)
                    }
                }
                .dropDestination(for: String.self) { items, _ in
                    guard let raw = items.first,
                          let sourceID = UUID(uuidString: raw),
                          sourceID != pane.id,
                          let onSwapPanes else {
                        return false
                    }
                    onSwapPanes(sourceID, pane.id)
                    return true
                } isTargeted: { targeted in
                    if targeted {
                        dropTargetPaneID = pane.id
                    } else if dropTargetPaneID == pane.id {
                        dropTargetPaneID = nil
                    }
                }
                .background(
                    PaneFocusObserverView(isEnabled: isTabActive) {
                        onFocusPane(pane.id)
                    }
                )
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("workspace-pane-\(pane.id.uuidString)")

        case .split(let splitID, let axis, let ratio, let first, let second):
            GeometryReader { geo in
                let totalLength = axis == .vertical ? geo.size.width : geo.size.height
                let minChild = axis == .vertical ? SplitNode.minPaneWidth : SplitNode.minPaneHeight
                let lengths = SplitNode.resolvedChildLengths(
                    totalLength: totalLength,
                    ratio: ratio,
                    minChildLength: minChild
                )
                let usable = max(1, totalLength - SplitNode.dividerThickness)
                let handleHitThickness: CGFloat = 11

                let dragHandle = SplitDividerHandleView(
                    axis: axis,
                    onDragDelta: { delta in
                        let renderedRatio = Double(lengths.first / usable)
                        let baseRatio = dragStartRatios[splitID] ?? renderedRatio
                        if dragStartRatios[splitID] == nil {
                            dragStartRatios[splitID] = renderedRatio
                        }
                        let minAllowedRatio: Double
                        let maxAllowedRatio: Double
                        if usable > minChild * 2 {
                            minAllowedRatio = max(SplitNode.minRatio, Double(minChild / usable))
                            maxAllowedRatio = min(SplitNode.maxRatio, 1.0 - Double(minChild / usable))
                        } else {
                            minAllowedRatio = 0.5
                            maxAllowedRatio = 0.5
                        }
                        let rawNext = baseRatio + Double(delta / usable)
                        let clampedNext = min(max(rawNext, minAllowedRatio), maxAllowedRatio)
                        onUpdateRatio(splitID, clampedNext)
                    },
                    onDragEnded: {
                        dragStartRatios.removeValue(forKey: splitID)
                    },
                    onResetRatio: {
                        dragStartRatios.removeValue(forKey: splitID)
                        onUpdateRatio(splitID, 0.5)
                    }
                )

                ZStack(alignment: .topLeading) {
                    if axis == .vertical {
                        HStack(spacing: 0) {
                            SplitNodeView(
                                node: first,
                                activePaneID: activePaneID,
                                showsFocusIndicator: showsFocusIndicator,
                                isTabActive: isTabActive,
                                onFocusPane: onFocusPane,
                                onUpdateRatio: onUpdateRatio,
                                onSwapPanes: onSwapPanes,
                                dragStartRatios: $dragStartRatios,
                                dropTargetPaneID: $dropTargetPaneID,
                                leafContent: leafContent
                            )
                            .frame(width: lengths.first, height: geo.size.height)
                            Divider()
                                .frame(width: SplitNode.dividerThickness, height: geo.size.height)
                            SplitNodeView(
                                node: second,
                                activePaneID: activePaneID,
                                showsFocusIndicator: showsFocusIndicator,
                                isTabActive: isTabActive,
                                onFocusPane: onFocusPane,
                                onUpdateRatio: onUpdateRatio,
                                onSwapPanes: onSwapPanes,
                                dragStartRatios: $dragStartRatios,
                                dropTargetPaneID: $dropTargetPaneID,
                                leafContent: leafContent
                            )
                            .frame(width: lengths.second, height: geo.size.height)
                        }
                        dragHandle
                            .frame(width: handleHitThickness, height: geo.size.height)
                            .offset(x: max(0, lengths.first - (handleHitThickness - SplitNode.dividerThickness) / 2))
                            .zIndex(10)
                    } else {
                        VStack(spacing: 0) {
                            SplitNodeView(
                                node: first,
                                activePaneID: activePaneID,
                                showsFocusIndicator: showsFocusIndicator,
                                isTabActive: isTabActive,
                                onFocusPane: onFocusPane,
                                onUpdateRatio: onUpdateRatio,
                                onSwapPanes: onSwapPanes,
                                dragStartRatios: $dragStartRatios,
                                dropTargetPaneID: $dropTargetPaneID,
                                leafContent: leafContent
                            )
                            .frame(width: geo.size.width, height: lengths.first)
                            Divider()
                                .frame(width: geo.size.width, height: SplitNode.dividerThickness)
                            SplitNodeView(
                                node: second,
                                activePaneID: activePaneID,
                                showsFocusIndicator: showsFocusIndicator,
                                isTabActive: isTabActive,
                                onFocusPane: onFocusPane,
                                onUpdateRatio: onUpdateRatio,
                                onSwapPanes: onSwapPanes,
                                dragStartRatios: $dragStartRatios,
                                dropTargetPaneID: $dropTargetPaneID,
                                leafContent: leafContent
                            )
                            .frame(width: geo.size.width, height: lengths.second)
                        }
                        dragHandle
                            .frame(width: geo.size.width, height: handleHitThickness)
                            .offset(y: max(0, lengths.first - (handleHitThickness - SplitNode.dividerThickness) / 2))
                            .zIndex(10)
                    }
                }
            }
        }
    }
}

// MARK: - Native UIKit Workspace Tab Strip (UICollectionView + UIButton + UIContextMenuConfiguration)

struct WorkspaceTabStripItem: Equatable, Hashable {
    let id: UUID
    let title: String
    let systemImage: String
    let emojiIcon: String?
    let iconImage: UIImage?
    let iconCacheKey: String?
    let isActive: Bool
    let showsTrailingSeparator: Bool

    init(
        id: UUID,
        title: String,
        systemImage: String = "doc.text",
        emojiIcon: String? = nil,
        iconImage: UIImage? = nil,
        iconCacheKey: String? = nil,
        isActive: Bool,
        showsTrailingSeparator: Bool = false
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.emojiIcon = emojiIcon
        self.iconImage = iconImage
        self.iconCacheKey = iconCacheKey
        self.isActive = isActive
        self.showsTrailingSeparator = showsTrailingSeparator
    }

    static func == (lhs: WorkspaceTabStripItem, rhs: WorkspaceTabStripItem) -> Bool {
        lhs.id == rhs.id
            && lhs.title == rhs.title
            && lhs.systemImage == rhs.systemImage
            && lhs.emojiIcon == rhs.emojiIcon
            && lhs.iconCacheKey == rhs.iconCacheKey
            && (lhs.iconImage != nil) == (rhs.iconImage != nil)
            && lhs.isActive == rhs.isActive
            && lhs.showsTrailingSeparator == rhs.showsTrailingSeparator
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(title)
        hasher.combine(systemImage)
        hasher.combine(emojiIcon)
        hasher.combine(iconCacheKey)
        hasher.combine(isActive)
        hasher.combine(showsTrailingSeparator)
    }
}

final class WorkspaceTabCollectionViewCell: UICollectionViewCell {
    static let reuseIdentifier = "WorkspaceTabCollectionViewCell"

    private let iconView = UIImageView()
    private let emojiLabel = UILabel()
    private let titleLabel = UILabel()
    private let closeButton: UIButton
    private let trailingSeparator = UIView()
    private var onClose: (() -> Void)?
    private var isTabActive = false
    private var isHovered = false

    override init(frame: CGRect) {
        var buttonConfig = UIButton.Configuration.plain()
        buttonConfig.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4)
        self.closeButton = UIButton(configuration: buttonConfig)
        super.init(frame: frame)

        tintColor = .secondaryLabel

        iconView.contentMode = .scaleAspectFit
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),
        ])

        emojiLabel.font = UIFont.systemFont(ofSize: 12)
        emojiLabel.textAlignment = .center
        emojiLabel.setContentHuggingPriority(.required, for: .horizontal)
        emojiLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        emojiLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            emojiLabel.widthAnchor.constraint(equalToConstant: 16),
            emojiLabel.heightAnchor.constraint(equalToConstant: 16),
        ])

        titleLabel.font = UIFont.preferredFont(forTextStyle: .footnote)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        closeButton.tintColor = .secondaryLabel
        closeButton.accessibilityLabel = "Close Tab"
        closeButton.accessibilityIdentifier = "workspace-tab-close"
        closeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        closeButton.setContentHuggingPriority(.required, for: .horizontal)
        closeButton.addTarget(self, action: #selector(handleCloseTap), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [iconView, emojiLabel, titleLabel, closeButton])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        trailingSeparator.backgroundColor = .separator
        trailingSeparator.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(trailingSeparator)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),
            trailingSeparator.widthAnchor.constraint(equalToConstant: 1),
            trailingSeparator.heightAnchor.constraint(equalToConstant: 14),
            trailingSeparator.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            trailingSeparator.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        ])

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        contentView.addGestureRecognizer(hover)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(item: WorkspaceTabStripItem, onClose: @escaping () -> Void) {
        self.onClose = onClose
        self.isTabActive = item.isActive

        if let iconImage = item.iconImage {
            iconView.isHidden = false
            emojiLabel.isHidden = true
            iconView.contentMode = .scaleAspectFit
            iconView.layer.cornerRadius = 3
            iconView.clipsToBounds = true
            iconView.image = iconImage
        } else if let emoji = item.emojiIcon, !emoji.isEmpty {
            iconView.isHidden = true
            emojiLabel.isHidden = false
            emojiLabel.text = emoji
        } else {
            iconView.isHidden = false
            emojiLabel.isHidden = true
            iconView.contentMode = .scaleAspectFit
            iconView.layer.cornerRadius = 0
            iconView.clipsToBounds = false
            let iconColor: UIColor = item.isActive ? .label : .secondaryLabel
            let iconConfig = UIImage.SymbolConfiguration(pointSize: 12, weight: .regular)
            iconView.image = UIImage(systemName: item.systemImage, withConfiguration: iconConfig)?
                .withTintColor(iconColor, renderingMode: .alwaysOriginal)
        }

        titleLabel.text = item.title
        titleLabel.textColor = item.isActive ? .label : .secondaryLabel
        titleLabel.font = item.isActive
            ? UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .medium)
            : UIFont.preferredFont(forTextStyle: .footnote)

        trailingSeparator.isHidden = !item.showsTrailingSeparator

        updateVisualState()

        accessibilityLabel = item.title
        accessibilityTraits = item.isActive ? [.button, .selected] : [.button]
        accessibilityIdentifier = "workspace-tab-\(item.id.uuidString)"
    }

    private func updateVisualState() {
        let closeColor: UIColor = isTabActive ? .label : .secondaryLabel
        let xmarkConfig = UIImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
        var config = closeButton.configuration ?? UIButton.Configuration.plain()
        config.image = UIImage(systemName: "xmark", withConfiguration: xmarkConfig)?
            .withTintColor(closeColor, renderingMode: .alwaysOriginal)
        config.baseForegroundColor = closeColor
        closeButton.configuration = config
        closeButton.alpha = (isTabActive || isHovered) ? 1.0 : 0.0

        var bg = UIBackgroundConfiguration.listPlainCell()
        bg.cornerRadius = 8
        if isTabActive {
            bg.backgroundColor = .tertiarySystemFill
        } else if isHovered {
            bg.backgroundColor = .quaternarySystemFill
        } else {
            bg.backgroundColor = .clear
        }
        backgroundConfiguration = bg
    }

    @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            if !isHovered {
                isHovered = true
                updateVisualState()
            }
        case .ended, .cancelled:
            if isHovered {
                isHovered = false
                updateVisualState()
            }
        default:
            break
        }
    }

    @objc private func handleCloseTap() {
        onClose?()
    }
}

struct WorkspaceTabStripCollectionView: UIViewRepresentable {
    let items: [WorkspaceTabStripItem]
    let onSelectTab: (UUID) -> Void
    let onCloseTab: (UUID) -> Void
    let onCloseOtherTabs: (UUID) -> Void
    var onOpenTabInNewWindow: ((UUID) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(
            items: items,
            onSelectTab: onSelectTab,
            onCloseTab: onCloseTab,
            onCloseOtherTabs: onCloseOtherTabs,
            onOpenTabInNewWindow: onOpenTabInNewWindow
        )
    }

    func makeUIView(context: Context) -> UICollectionView {
        let itemSize = NSCollectionLayoutSize(
            widthDimension: .absolute(176),
            heightDimension: .absolute(28)
        )
        let layoutItem = NSCollectionLayoutItem(layoutSize: itemSize)
        let groupSize = NSCollectionLayoutSize(
            widthDimension: .absolute(176),
            heightDimension: .absolute(28)
        )
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: [layoutItem])
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 2
        section.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2)

        let config = UICollectionViewCompositionalLayoutConfiguration()
        config.scrollDirection = .horizontal
        let layout = UICollectionViewCompositionalLayout(section: section, configuration: config)

        let collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.tintColor = .secondaryLabel
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.showsVerticalScrollIndicator = false
        collectionView.alwaysBounceVertical = false
        collectionView.register(
            WorkspaceTabCollectionViewCell.self,
            forCellWithReuseIdentifier: WorkspaceTabCollectionViewCell.reuseIdentifier
        )
        collectionView.dataSource = context.coordinator
        collectionView.delegate = context.coordinator
        collectionView.accessibilityIdentifier = "workspace-tab-strip"
        return collectionView
    }

    func updateUIView(_ uiView: UICollectionView, context: Context) {
        let previousActiveID = context.coordinator.items.first(where: \.isActive)?.id
        let previousCount = context.coordinator.items.count
        let changed = context.coordinator.items != items
        context.coordinator.items = items
        context.coordinator.onSelectTab = onSelectTab
        context.coordinator.onCloseTab = onCloseTab
        context.coordinator.onCloseOtherTabs = onCloseOtherTabs
        context.coordinator.onOpenTabInNewWindow = onOpenTabInNewWindow
        if changed {
            uiView.reloadData()
        }
        let nextActiveIndex = items.firstIndex(where: \.isActive)
        let nextActiveID = nextActiveIndex.map { items[$0].id }
        if let activeIdx = nextActiveIndex,
           (nextActiveID != previousActiveID || items.count != previousCount) {
            DispatchQueue.main.async {
                guard activeIdx < uiView.numberOfItems(inSection: 0) else { return }
                uiView.layoutIfNeeded()
                let indexPath = IndexPath(item: activeIdx, section: 0)
                if let attrs = uiView.layoutAttributesForItem(at: indexPath),
                   uiView.bounds.contains(attrs.frame) {
                    return
                }
                uiView.scrollToItem(at: indexPath, at: .centeredHorizontally, animated: true)
            }
        }
    }

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate {
        var items: [WorkspaceTabStripItem]
        var onSelectTab: (UUID) -> Void
        var onCloseTab: (UUID) -> Void
        var onCloseOtherTabs: (UUID) -> Void
        var onOpenTabInNewWindow: ((UUID) -> Void)?

        init(
            items: [WorkspaceTabStripItem],
            onSelectTab: @escaping (UUID) -> Void,
            onCloseTab: @escaping (UUID) -> Void,
            onCloseOtherTabs: @escaping (UUID) -> Void,
            onOpenTabInNewWindow: ((UUID) -> Void)? = nil
        ) {
            self.items = items
            self.onSelectTab = onSelectTab
            self.onCloseTab = onCloseTab
            self.onCloseOtherTabs = onCloseOtherTabs
            self.onOpenTabInNewWindow = onOpenTabInNewWindow
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            items.count
        }

        func collectionView(
            _ collectionView: UICollectionView,
            cellForItemAt indexPath: IndexPath
        ) -> UICollectionViewCell {
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: WorkspaceTabCollectionViewCell.reuseIdentifier,
                for: indexPath
            ) as? WorkspaceTabCollectionViewCell else {
                return UICollectionViewCell()
            }
            let item = items[indexPath.item]
            cell.configure(item: item) { [weak self] in
                self?.onCloseTab(item.id)
            }
            return cell
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            guard indexPath.item < items.count else { return }
            onSelectTab(items[indexPath.item].id)
        }

        func collectionView(
            _ collectionView: UICollectionView,
            contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
            point: CGPoint
        ) -> UIContextMenuConfiguration? {
            guard let first = indexPaths.first, first.item < items.count else { return nil }
            let item = items[first.item]
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                var children: [UIMenuElement] = []
                if let onOpenInNewWindow = self?.onOpenTabInNewWindow {
                    children.append(UIAction(title: "Open in New Window", image: UIImage(systemName: "macwindow.badge.plus")) { _ in
                        onOpenInNewWindow(item.id)
                    })
                }
                let close = UIAction(title: "Close Tab", image: UIImage(systemName: "xmark")) { _ in
                    self?.onCloseTab(item.id)
                }
                let closeOthers = UIAction(title: "Close Other Tabs", image: UIImage(systemName: "xmark.square")) { _ in
                    self?.onCloseOtherTabs(item.id)
                }
                children.append(contentsOf: [close, closeOthers])
                return UIMenu(children: children)
            }
        }
    }
}

struct WorkspaceTabStripView: View {
    let items: [WorkspaceTabStripItem]
    let onSelectTab: (UUID) -> Void
    let onCloseTab: (UUID) -> Void
    let onCloseOtherTabs: (UUID) -> Void
    var onOpenTabInNewWindow: ((UUID) -> Void)? = nil

    var body: some View {
        WorkspaceTabStripCollectionView(
            items: items,
            onSelectTab: onSelectTab,
            onCloseTab: onCloseTab,
            onCloseOtherTabs: onCloseOtherTabs,
            onOpenTabInNewWindow: onOpenTabInNewWindow
        )
        .frame(height: 32)
    }
}
