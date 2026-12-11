import SwiftUI
import UIKit

enum BlockNoteEditorMode: Equatable {
    case standard
    case outline
}

enum EditorInteractionMode: Equatable {
    case locked
    case reading
    case editing

    var allowsTextEditing: Bool { self == .editing }
    var allowsChecklistToggle: Bool { self != .locked }
    var allowsReordering: Bool { self == .editing }
    var allowsWidgetEditing: Bool { self == .editing }
    var allowsMetadataEditing: Bool { self != .locked }
}

struct BlockNoteEditor: UIViewControllerRepresentable {
    let path: String
    let body: String
    var mode: BlockNoteEditorMode = .standard
    var interactionMode: EditorInteractionMode = .editing
    let autoFocus: Bool
    let focusTitleTrigger: Int
    var focusEditorTrigger: Int = 0
    let assetRevisionTick: Int
    let pendingInsertToken: Int
    let pendingInsertText: String?
    var pendingSelectionToken: Int = 0
    var pendingSelectionRange: NSRange? = nil
    let liveMarkers: [LiveCollaboratorMarker]
    let liveHighlights: [AuthoredRange]
    let localCollaboratorColor: UIColor
    let linkIcons: [String: String]
    var linkedListNote: ((String) -> WorkspaceEntrySummary?)? = nil
    var workspaceRevisionTick: Int = 0
    var pageIcon: String? = nil
    var showsProperties: Bool = false
    var canShowProperties: Bool = false
    var propertiesSource: String = ""
    var workspacePropertyKeys: [String] = []
    var roster: HouseholdRoster? = nil
    var isContact: Bool = false
    var onTapIcon: (() -> Void)? = nil
    var onShowProperties: (() -> Void)? = nil
    var onHideProperties: (() -> Void)? = nil
    var onPropertyChange: ((NotePropertiesView.Change) throws -> Void)? = nil
    let imageProvider: (String) -> UIImage?
    var widgetContentProvider: ((EmbeddedWidgetBlock, Bool) -> EmbeddedWidgetContent)? = nil
    let onEdit: (String) -> Void
    let onCreateOrOpenSubNote: (MarkdownBlock) -> Void
    let onOpenLinkedTarget: (String, Bool) -> Void
    let onOpenTag: (String) -> Void
    var onOpenWidgetEntry: ((String) -> Void)? = nil
    var onToggleWidgetTodo: ((EmbeddedWidgetTodoRow) -> Void)? = nil
    var onConfigureWidget: ((EmbeddedWidgetBlock) -> Void)? = nil
    let onTapImage: (String, String) -> Void
    let onInsertPhoto: () -> Void
    var onDismissKeyboard: (() -> Void)? = nil
    let onFocusChange: (Bool) -> Void
    let onSelectionChange: (Range<Int>?) -> Void

    func makeUIViewController(context: Context) -> BlockNoteEditorController {
        let controller = BlockNoteEditorController()
        controller.configure(from: self)
        return controller
    }

    func updateUIViewController(_ controller: BlockNoteEditorController, context: Context) {
        controller.configure(from: self)
    }
}

private final class PassthroughOverlayContainerView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01, self.point(inside: point, with: event) else { return nil }
        for subview in subviews.reversed() where !subview.isHidden && subview.alpha > 0.01 {
            let converted = convert(point, to: subview)
            if let hit = subview.hitTest(converted, with: event) {
                return hit
            }
        }
        return nil
    }
}

private final class InlineTitleIconButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        #if targetEnvironment(macCatalyst)
        return bounds.insetBy(dx: -3, dy: -3).contains(point)
        #else
        let dx = min(0, (bounds.width - 44) / 2)
        let dy = min(0, (bounds.height - 44) / 2)
        return bounds.insetBy(dx: dx, dy: dy).contains(point)
        #endif
    }
}

@MainActor
final class BlockNoteEditorController: UIViewController,
                                       UITextViewDelegate,
                                       UIGestureRecognizerDelegate {
    private struct ActiveDrag {
        let sourceBlockIndex: Int
        let subtreeRange: Range<Int>
        let label: String
        var targetBlockIndex: Int?
    }

    private let textView = MarkdownTextView(usingTextLayoutManager: false)
    private let presentation = MarkdownPresentation()
    private lazy var markerOverlay = CollaboratorMarkerOverlay(textView: textView)
    private let gutter = MarkdownGutter()
    private let propertiesOverlayContainer = PassthroughOverlayContainerView()
    private let keyboard = MarkdownKeyboard()
    #if targetEnvironment(macCatalyst)
    private let desktopFormattingBar = MarkdownFormattingBar(
        showsDismissButton: false,
        showsBottomSeparator: true,
        buttonSize: CGSize(width: 34, height: 32)
    )
    private var desktopFormattingBarHeightConstraint: NSLayoutConstraint?
    #endif
    private let addChecklistItemButton = UIButton(type: .system)
    private let placeholderLabel = UILabel()
    private var placeholderLeadingConstraint: NSLayoutConstraint?
    private let impactHaptic = UIImpactFeedbackGenerator(style: .medium)
    private let selectionHaptic = UISelectionFeedbackGenerator()

    private var propertiesHostingController: UIHostingController<InlinePropertiesPanel>?
    private var propertiesSummaryHostingController: UIHostingController<InlinePropertiesSummaryBar>?
    private var propertyDropdownHostingController: UIHostingController<PropertySuggestionsDropdownView>?
    private var activePropertyDropdown: PropertyDropdownPresentation?
    private var measuredPropertiesHeight: CGFloat = 0
    private var measuredSummaryHeight: CGFloat = 0
    private var lastPropertiesMeasureWidth: CGFloat = 0
    private var userDidScroll = false
    private let titleIconButton = InlineTitleIconButton(type: .custom)
    private let titleIconPlaceholderBorder = CAShapeLayer()
    private var widgetHostingControllers: [Int: UIHostingController<EmbeddedWidgetCardView>] = [:]
    private var measuredWidgetHeights: [Int: CGFloat] = [:]
    private var lastWidgetMeasureWidth: CGFloat = 0
    private var lastContentSizeCategory: UIContentSizeCategory?
    private var linkIcons: [String: String] = [:]
    private var linkedListNote: ((String) -> WorkspaceEntrySummary?)?
    private var linkedPreviewLabels: [UILabel] = []
    private var workspaceRevisionTick = 0
    private var pageIcon: String?
    private var showsProperties = false
    private var canShowProperties = false
    private var propertiesSource = ""
    private var workspacePropertyKeys: [String] = []
    private var roster: HouseholdRoster?
    private var isContact = false
    private var onTapIcon: (() -> Void)?
    private var onShowProperties: (() -> Void)?
    private var onHideProperties: (() -> Void)?
    private var onPropertyChange: ((NotePropertiesView.Change) throws -> Void)?

    private var dragGesture: UILongPressGestureRecognizer!
    #if targetEnvironment(macCatalyst)
    private var macLinkTapGesture: UITapGestureRecognizer?
    #endif
    private var lastLinkActivationTime: TimeInterval = 0
    private var activeDrag: ActiveDrag?
    private var dragPreviewView: UIView?

    private var path: String = WorkspacePath.rootReadme
    private var latestBody: String = ""
    private var mode: BlockNoteEditorMode = .standard
    private var interactionMode: EditorInteractionMode = .editing
    private var blocks: [MarkdownBlock] = []
    private var autoFocus = false
    private var didAutoFocus = false
    private var lastFocusTitleTrigger = 0
    private var lastFocusEditorTrigger = 0
    private var lastInsertToken = 0
    private var lastPendingSelectionToken = 0
    private var pendingDeferredFocus = false
    private var pendingDeferredSelection: NSRange?
    private var lastEditableSelection: NSRange?
    private var assetRevisionTick = 0
    private var liveMarkers: [LiveCollaboratorMarker] = []
    private var liveHighlights: [AuthoredRange] = []
    private var isProgrammaticUpdate = false
    private var isUpdatingFromLocalEdit = false
    private var isConfiguringFromParent = false
    private var pendingURLTitleTasks: [UUID: Task<Void, Never>] = [:]

    deinit {
        for task in pendingURLTitleTasks.values {
            task.cancel()
        }
    }

    private var imageProvider: ((String) -> UIImage?)?
    private var widgetContentProvider: ((EmbeddedWidgetBlock, Bool) -> EmbeddedWidgetContent)?
    private var onEdit: ((String) -> Void)?
    private var onCreateOrOpenSubNote: ((MarkdownBlock) -> Void)?
    private var onOpenLinkedTarget: ((String, Bool) -> Void)?
    private var onOpenTag: ((String) -> Void)?
    private var onOpenWidgetEntry: ((String) -> Void)?
    private var onToggleWidgetTodo: ((EmbeddedWidgetTodoRow) -> Void)?
    private var onConfigureWidget: ((EmbeddedWidgetBlock) -> Void)?
    private var onTapImage: ((String, String) -> Void)?
    private var onInsertPhoto: (() -> Void)?
    private var onDismissKeyboard: (() -> Void)?
    private var onFocusChange: ((Bool) -> Void)?
    private var onSelectionChange: ((Range<Int>?) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.backgroundColor = .systemBackground
        textView.textContainerInset = UIEdgeInsets(top: 14, left: 20, bottom: 200, right: 20)
        textView.textContainer.lineFragmentPadding = 0
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.adjustsFontForContentSizeCategory = true
        textView.smartDashesType = .no
        textView.isEditable = interactionMode.allowsTextEditing
        textView.isSelectable = true
        textView.layoutManager.delegate = presentation
        textView.delegate = self
        #if targetEnvironment(macCatalyst)
        textView.inputAccessoryView = nil
        #else
        textView.inputAccessoryView = interactionMode.allowsTextEditing ? keyboard : nil
        #endif
        textView.accessibilityLabel = "Note text"
        textView.accessibilityIdentifier = "Note text"

        addChecklistItemButton.tintColor = .secondaryLabel
        addChecklistItemButton.setImage(UIImage(systemName: "plus"), for: .normal)
        addChecklistItemButton.accessibilityLabel = "Add checklist item"
        addChecklistItemButton.accessibilityIdentifier = "add-checklist-item"
        addChecklistItemButton.addAction(UIAction { [weak self] _ in
            self?.addChecklistItem()
        }, for: .touchUpInside)

        markerOverlay.translatesAutoresizingMaskIntoConstraints = false

        gutter.translatesAutoresizingMaskIntoConstraints = false
        gutter.onToggleChecklist = { [weak self] markerLocation in
            self?.toggleChecklist(atMarkerLocation: markerLocation)
        }
        gutter.onTapFocusedCaret = { [weak self] lineLocation in
            self?.handleCaretTap(atLineLocation: lineLocation)
        }
        gutter.onTapImage = { [weak self] assetPath, alt in
            self?.view.endEditing(true)
            self?.onTapImage?(assetPath, alt)
        }

        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.text = "Title"
        placeholderLabel.textColor = MarkdownPresentation.secondaryTextColor
        placeholderLabel.font = UIFont.preferredFont(forTextStyle: .title1)
        placeholderLabel.adjustsFontForContentSizeCategory = true
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.isAccessibilityElement = false

        view.addSubview(textView)
        setContentScrollView(textView, for: .all)
        view.addSubview(placeholderLabel)
        view.addSubview(markerOverlay)
        view.addSubview(gutter)
        propertiesOverlayContainer.translatesAutoresizingMaskIntoConstraints = false
        propertiesOverlayContainer.backgroundColor = .clear
        propertiesOverlayContainer.isOpaque = false
        propertiesOverlayContainer.clipsToBounds = true
        view.addSubview(propertiesOverlayContainer)

        titleIconButton.isHidden = true
        titleIconButton.backgroundColor = .clear
        titleIconButton.contentHorizontalAlignment = .center
        titleIconButton.contentVerticalAlignment = .center
        titleIconButton.titleLabel?.adjustsFontForContentSizeCategory = true
        titleIconButton.addTarget(self, action: #selector(handleTapTitleIcon), for: .touchUpInside)
        titleIconButton.accessibilityIdentifier = "note-icon-property"
        titleIconPlaceholderBorder.fillColor = UIColor.clear.cgColor
        titleIconPlaceholderBorder.lineWidth = 1.25
        titleIconPlaceholderBorder.lineDashPattern = [4, 3]
        titleIconButton.layer.addSublayer(titleIconPlaceholderBorder)
        textView.addSubview(titleIconButton)

        let leadingPlaceholder = placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: 20)
        placeholderLeadingConstraint = leadingPlaceholder

        #if targetEnvironment(macCatalyst)
        desktopFormattingBar.translatesAutoresizingMaskIntoConstraints = false
        desktopFormattingBar.backgroundColor = .systemBackground
        desktopFormattingBar.clipsToBounds = true
        view.addSubview(desktopFormattingBar)
        let barHeightConstraint = desktopFormattingBar.heightAnchor.constraint(
            equalToConstant: interactionMode.allowsTextEditing ? 40 : 0
        )
        desktopFormattingBarHeightConstraint = barHeightConstraint
        desktopFormattingBar.isHidden = !interactionMode.allowsTextEditing
        desktopFormattingBar.setOutlineMode(isOutlineMode)
        NSLayoutConstraint.activate([
            desktopFormattingBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            desktopFormattingBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            desktopFormattingBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            barHeightConstraint,

            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.topAnchor.constraint(equalTo: desktopFormattingBar.bottomAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        #else
        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.topAnchor.constraint(equalTo: view.topAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        #endif

        NSLayoutConstraint.activate([
            markerOverlay.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            markerOverlay.trailingAnchor.constraint(equalTo: textView.trailingAnchor),
            markerOverlay.topAnchor.constraint(equalTo: textView.topAnchor),
            markerOverlay.bottomAnchor.constraint(equalTo: textView.bottomAnchor),

            gutter.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            gutter.trailingAnchor.constraint(equalTo: textView.trailingAnchor),
            gutter.topAnchor.constraint(equalTo: textView.topAnchor),
            gutter.bottomAnchor.constraint(equalTo: textView.bottomAnchor),

            propertiesOverlayContainer.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            propertiesOverlayContainer.trailingAnchor.constraint(equalTo: textView.trailingAnchor),
            propertiesOverlayContainer.topAnchor.constraint(equalTo: textView.topAnchor),
            propertiesOverlayContainer.bottomAnchor.constraint(equalTo: textView.bottomAnchor),

            leadingPlaceholder,
            placeholderLabel.topAnchor.constraint(equalTo: textView.safeAreaLayoutGuide.topAnchor, constant: 14),
        ])

        dragGesture = UILongPressGestureRecognizer(target: self, action: #selector(handleGutterDrag(_:)))
        dragGesture.minimumPressDuration = 0.28
        dragGesture.delegate = self
        dragGesture.cancelsTouchesInView = true
        textView.addGestureRecognizer(dragGesture)

        #if targetEnvironment(macCatalyst)
        textView.shouldBlockTextViewTapAt = { [weak self] point in
            self?.hitTestLinkURL(at: point) != nil
        }
        let linkTap = UITapGestureRecognizer(target: self, action: #selector(handleMacLinkClick(_:)))
        linkTap.name = "spiti-mac-link-tap"
        linkTap.numberOfTapsRequired = 1
        linkTap.cancelsTouchesInView = true
        linkTap.delegate = self
        textView.addGestureRecognizer(linkTap)
        macLinkTapGesture = linkTap
        #endif

        wireKeyboardActions()
        let handleTraitChange: () -> Void = { [weak self] in
            guard let self, self.viewIfLoaded?.window != nil else { return }
            self.refreshPresentationAndGutter()
            self.layoutAuxiliaryControls()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.viewIfLoaded?.window != nil else { return }
                self.refreshPresentationAndGutter()
                self.layoutAuxiliaryControls()
            }
        }
        textView.registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) { (_: UITextView, _) in
            handleTraitChange()
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) { (_: Self, _) in
            handleTraitChange()
        }

        updatePropertiesHeader()
        syncTextIfNeeded(force: true)
    }

    @objc private func handleTapTitleIcon() {
        guard interactionMode.allowsMetadataEditing else { return }
        view.endEditing(true)
        onTapIcon?()
    }

    private var shouldShowTitleIcon: Bool {
        !isOutlineMode && (pageIcon != nil || (interactionMode.allowsMetadataEditing && showsProperties && canShowProperties))
    }

    private var shouldShowPropertiesPanel: Bool {
        !isOutlineMode && showsProperties && canShowProperties
    }

    private var shouldShowPropertiesSummary: Bool {
        !isOutlineMode
            && !showsProperties
            && canShowProperties
            && !NotePropertiesView.summaryItems(for: NoteDocument(propertiesSource), roster: roster).isEmpty
    }

    private func computedTitleIconVisualSize() -> CGSize {
        let titleFont = UIFont.preferredFont(forTextStyle: .title1, compatibleWith: textView.traitCollection)
        if let icon = pageIcon {
            let measured = (icon as NSString).size(withAttributes: [.font: titleFont])
            return CGSize(width: max(22, ceil(measured.width)), height: ceil(titleFont.lineHeight))
        }
        #if targetEnvironment(macCatalyst)
        let box: CGFloat = max(28, min(36, round(titleFont.lineHeight * 0.92)))
        #else
        let box: CGFloat = max(34, min(42, round(titleFont.lineHeight * 0.95)))
        #endif
        return CGSize(width: box, height: box)
    }

    private func computedTitleLeadingIndent() -> CGFloat {
        shouldShowTitleIcon ? computedTitleIconVisualSize().width + 8 : 0
    }

    private func computedTitleBottomSpacing() -> CGFloat {
        if shouldShowPropertiesPanel {
            let height = measuredPropertiesHeight > 0 ? measuredPropertiesHeight : 36
            return height + 12
        }
        if shouldShowPropertiesSummary {
            let height = measuredSummaryHeight > 0 ? measuredSummaryHeight : 20
            return height + 10
        }
        return 10
    }

    private func refreshInteractiveOverlayViews() {
        var overlays: [UIView] = [titleIconButton, addChecklistItemButton]
        if let propsView = propertiesHostingController?.view {
            overlays.append(propsView)
        }
        if let summaryView = propertiesSummaryHostingController?.view {
            overlays.append(summaryView)
        }
        if let dropdownView = propertyDropdownHostingController?.view {
            overlays.append(dropdownView)
        }
        textView.interactiveOverlayViews = overlays
    }

    private func updateTitleIconButton() {
        guard isViewLoaded else { return }
        guard shouldShowTitleIcon else {
            titleIconButton.isHidden = true
            titleIconPlaceholderBorder.isHidden = true
            refreshInteractiveOverlayViews()
            return
        }
        titleIconButton.isHidden = false
        titleIconButton.isUserInteractionEnabled = interactionMode.allowsMetadataEditing
        titleIconButton.backgroundColor = .clear
        let titleFont = UIFont.preferredFont(forTextStyle: .title1, compatibleWith: textView.traitCollection)
        if let icon = pageIcon {
            titleIconButton.setTitle(icon, for: .normal)
            titleIconButton.setTitleColor(.label, for: .normal)
            titleIconButton.titleLabel?.font = titleFont
            titleIconButton.setImage(nil, for: .normal)
            titleIconButton.accessibilityLabel = interactionMode.allowsMetadataEditing ? "Change icon, \(icon)" : "Icon, \(icon)"
            titleIconPlaceholderBorder.isHidden = true
        } else {
            titleIconButton.setTitle(nil, for: .normal)
            let symbolConfig = UIImage.SymbolConfiguration(textStyle: .title3)
            let image = UIImage(systemName: "face.smiling", withConfiguration: symbolConfig)?.withRenderingMode(.alwaysTemplate)
            titleIconButton.setImage(image, for: .normal)
            titleIconButton.tintColor = .secondaryLabel
            titleIconButton.accessibilityLabel = "Add icon"
            titleIconPlaceholderBorder.isHidden = false
            titleIconPlaceholderBorder.strokeColor = UIColor.tertiaryLabel.resolvedColor(with: textView.traitCollection).cgColor
        }
        refreshInteractiveOverlayViews()
    }

    private func layoutTitleIconAndProperties() {
        guard isViewLoaded else { return }
        let width = textView.bounds.width
        guard width > 0 else { return }
        let horizontalInset = responsiveHorizontalInset(for: width)
        let titleFont = UIFont.preferredFont(forTextStyle: .title1, compatibleWith: textView.traitCollection)
        let iconSize = computedTitleIconVisualSize()

        let isEmpty = (textView.text ?? "").isEmpty
        let hasLeadingTitle = isEmpty || presentation.document.leadingTitleRange != nil

        if !hasLeadingTitle {
            // Untitled non-empty note: place any icon / properties header above the body text
            // by reserving top inset space instead of overlapping the first paragraph.
            let cardWidth = max(200, width - horizontalInset * 2)
            var cursorY: CGFloat = 14
            if shouldShowTitleIcon {
                let targetFrame = CGRect(x: horizontalInset, y: cursorY, width: iconSize.width, height: iconSize.height)
                if titleIconButton.frame != targetFrame {
                    titleIconButton.frame = targetFrame
                }
                if pageIcon == nil {
                    let boxRect = titleIconButton.bounds.insetBy(dx: 1, dy: 1)
                    titleIconPlaceholderBorder.frame = titleIconButton.bounds
                    titleIconPlaceholderBorder.path = UIBezierPath(roundedRect: boxRect, cornerRadius: 8).cgPath
                    titleIconPlaceholderBorder.strokeColor = UIColor.tertiaryLabel.resolvedColor(with: textView.traitCollection).cgColor
                }
                cursorY += iconSize.height + 8
            }
            if let hosting = propertiesHostingController, shouldShowPropertiesPanel {
                lastPropertiesMeasureWidth = width
                if measuredPropertiesHeight <= 0 {
                    let fitting = hosting.sizeThatFits(in: CGSize(width: cardWidth, height: .greatestFiniteMagnitude))
                    measuredPropertiesHeight = max(28, ceil(fitting.height))
                }
                let frameInTextView = CGRect(x: horizontalInset, y: cursorY, width: cardWidth, height: measuredPropertiesHeight)
                let targetFrame = textView.convert(frameInTextView, to: propertiesOverlayContainer)
                if hosting.view.frame != targetFrame {
                    hosting.view.frame = targetFrame
                }
                propertiesOverlayContainer.bringSubviewToFront(hosting.view)
                layoutPropertyDropdownOverlay()
                cursorY += measuredPropertiesHeight + 12
            } else if let summaryHosting = propertiesSummaryHostingController, shouldShowPropertiesSummary {
                lastPropertiesMeasureWidth = width
                if measuredSummaryHeight <= 0 {
                    let fitting = summaryHosting.sizeThatFits(in: CGSize(width: cardWidth, height: .greatestFiniteMagnitude))
                    measuredSummaryHeight = max(18, ceil(fitting.height))
                }
                let frameInTextView = CGRect(x: horizontalInset, y: cursorY, width: cardWidth, height: measuredSummaryHeight)
                let targetFrame = textView.convert(frameInTextView, to: propertiesOverlayContainer)
                if summaryHosting.view.frame != targetFrame {
                    summaryHosting.view.frame = targetFrame
                }
                propertiesOverlayContainer.bringSubviewToFront(summaryHosting.view)
                cursorY += measuredSummaryHeight + 10
            }
            let desiredTopInset = cursorY
            if abs(textView.textContainerInset.top - desiredTopInset) > 0.5 {
                var inset = textView.textContainerInset
                inset.top = desiredTopInset
                textView.textContainerInset = inset
            }
            placeholderLeadingConstraint?.constant = horizontalInset + computedTitleLeadingIndent()
            return
        }

        if abs(textView.textContainerInset.top - 14) > 0.5 {
            var inset = textView.textContainerInset
            inset.top = 14
            textView.textContainerInset = inset
        }

        textView.layoutManager.ensureLayout(for: textView.textContainer)
        let nsText = (textView.text ?? "") as NSString

        let firstTitleMidY: CGFloat
        let titleBottomY: CGFloat
        if let titleRange = presentation.document.leadingTitleRange,
           titleRange.length > 0,
           nsText.length > 0,
           textView.layoutManager.numberOfGlyphs > 0 {
            let anchorLocation = presentation.document.leadingTitleAnchorLocation ?? titleRange.location
            let firstLineRect: CGRect
            if anchorLocation >= nsText.length {
                let extra = textView.layoutManager.extraLineFragmentRect
                if extra.height > 0 {
                    firstLineRect = extra
                } else {
                    let estimatedHeight = ceil(titleFont.lineHeight)
                    firstLineRect = CGRect(x: 0, y: 0, width: 0, height: estimatedHeight)
                }
            } else {
                let firstGlyph = min(
                    textView.layoutManager.glyphIndexForCharacter(at: anchorLocation),
                    textView.layoutManager.numberOfGlyphs - 1
                )
                firstLineRect = textView.layoutManager.lineFragmentUsedRect(forGlyphAt: firstGlyph, effectiveRange: nil)
            }
            firstTitleMidY = firstLineRect.midY + textView.textContainerInset.top

            var lastChar = NSMaxRange(titleRange) - 1
            while lastChar > titleRange.location {
                let ch = nsText.character(at: lastChar)
                if ch == 0x0A || ch == 0x0D { lastChar -= 1 } else { break }
            }
            let lastGlyph = min(
                textView.layoutManager.glyphIndexForCharacter(at: max(0, lastChar)),
                textView.layoutManager.numberOfGlyphs - 1
            )
            let lastLineRect = textView.layoutManager.lineFragmentUsedRect(forGlyphAt: lastGlyph, effectiveRange: nil)
            titleBottomY = lastLineRect.maxY + textView.textContainerInset.top
        } else {
            let estimatedHeight = ceil(titleFont.lineHeight)
            firstTitleMidY = textView.textContainerInset.top + estimatedHeight / 2
            titleBottomY = textView.textContainerInset.top + estimatedHeight
        }

        if shouldShowTitleIcon {
            let iconOriginY = max(2, round(firstTitleMidY - iconSize.height / 2))
            let targetFrame = CGRect(x: horizontalInset, y: iconOriginY, width: iconSize.width, height: iconSize.height)
            if titleIconButton.frame != targetFrame {
                titleIconButton.frame = targetFrame
            }
            if pageIcon == nil {
                let boxRect = titleIconButton.bounds.insetBy(dx: 1, dy: 1)
                titleIconPlaceholderBorder.frame = titleIconButton.bounds
                titleIconPlaceholderBorder.path = UIBezierPath(roundedRect: boxRect, cornerRadius: 8).cgPath
                titleIconPlaceholderBorder.strokeColor = UIColor.tertiaryLabel.resolvedColor(with: textView.traitCollection).cgColor
            }
        }

        placeholderLeadingConstraint?.constant = horizontalInset + computedTitleLeadingIndent()

        let cardWidth = max(200, width - horizontalInset * 2)
        if let hosting = propertiesHostingController, shouldShowPropertiesPanel {
            lastPropertiesMeasureWidth = width
            if measuredPropertiesHeight <= 0 {
                let fitting = hosting.sizeThatFits(in: CGSize(width: cardWidth, height: .greatestFiniteMagnitude))
                measuredPropertiesHeight = max(28, ceil(fitting.height))
            }
            let frameInTextView = CGRect(
                x: horizontalInset,
                y: ceil(titleBottomY) + 6,
                width: cardWidth,
                height: measuredPropertiesHeight
            )
            let targetFrame = textView.convert(frameInTextView, to: propertiesOverlayContainer)
            if hosting.view.frame != targetFrame {
                hosting.view.frame = targetFrame
            }
            propertiesOverlayContainer.bringSubviewToFront(hosting.view)
            layoutPropertyDropdownOverlay()
        } else if let summaryHosting = propertiesSummaryHostingController, shouldShowPropertiesSummary {
            lastPropertiesMeasureWidth = width
            if measuredSummaryHeight <= 0 {
                let fitting = summaryHosting.sizeThatFits(in: CGSize(width: cardWidth, height: .greatestFiniteMagnitude))
                measuredSummaryHeight = max(18, ceil(fitting.height))
            }
            let frameInTextView = CGRect(
                x: horizontalInset,
                y: ceil(titleBottomY) + 4,
                width: cardWidth,
                height: measuredSummaryHeight
            )
            let targetFrame = textView.convert(frameInTextView, to: propertiesOverlayContainer)
            if summaryHosting.view.frame != targetFrame {
                summaryHosting.view.frame = targetFrame
            }
            propertiesOverlayContainer.bringSubviewToFront(summaryHosting.view)
        }
    }

    private func updatePropertyDropdownOverlay(_ dropdown: PropertyDropdownPresentation?) {
        activePropertyDropdown = dropdown
        guard isViewLoaded, shouldShowPropertiesPanel, let dropdown, !dropdown.suggestions.isEmpty else {
            if let existing = propertyDropdownHostingController {
                existing.willMove(toParent: nil)
                existing.view.removeFromSuperview()
                existing.removeFromParent()
                propertyDropdownHostingController = nil
                refreshInteractiveOverlayViews()
            }
            return
        }

        let dropdownView = PropertySuggestionsDropdownView(
            suggestions: dropdown.suggestions,
            highlightedIndex: dropdown.highlightedIndex,
            onSelect: dropdown.onSelect
        )
        if let existing = propertyDropdownHostingController {
            existing.rootView = dropdownView
        } else {
            let created = UIHostingController(rootView: dropdownView)
            created.view.backgroundColor = .clear
            created.view.isOpaque = false
            created.safeAreaRegions = []
            addChild(created)
            propertiesOverlayContainer.addSubview(created.view)
            created.didMove(toParent: self)
            propertyDropdownHostingController = created
        }
        if let dropdownUIView = propertyDropdownHostingController?.view {
            propertiesOverlayContainer.bringSubviewToFront(dropdownUIView)
        }
        refreshInteractiveOverlayViews()
        layoutPropertyDropdownOverlay()
    }

    private func layoutPropertyDropdownOverlay() {
        guard let dropdown = activePropertyDropdown,
              let dropdownHosting = propertyDropdownHostingController,
              let propsView = propertiesHostingController?.view else { return }
        let anchor = dropdown.anchorRectInPanel
        guard !anchor.isEmpty else { return }
        let dropdownWidth = min(max(anchor.width, 195), 240)
        let fitting = dropdownHosting.sizeThatFits(in: CGSize(width: dropdownWidth, height: .greatestFiniteMagnitude))
        let dropdownHeight = max(36, ceil(fitting.height))
        let originX = min(
            max(8, propsView.frame.minX + anchor.minX),
            max(8, propertiesOverlayContainer.bounds.width - dropdownWidth - 8)
        )
        let originY = propsView.frame.minY + anchor.maxY + 4
        let targetFrame = CGRect(x: originX, y: originY, width: dropdownWidth, height: dropdownHeight)
        if dropdownHosting.view.frame != targetFrame {
            dropdownHosting.view.frame = targetFrame
        }
        propertiesOverlayContainer.bringSubviewToFront(dropdownHosting.view)
    }

    private func updatePropertiesHeader() {
        guard isViewLoaded else { return }
        updateTitleIconButton()

        let containerWidth = max(textView.bounds.width, 320)
        let horizontalInset = responsiveHorizontalInset(for: containerWidth)
        let cardWidth = max(200, containerWidth - horizontalInset * 2)

        if shouldShowPropertiesPanel {
            if let summary = propertiesSummaryHostingController {
                summary.willMove(toParent: nil)
                summary.view.removeFromSuperview()
                summary.removeFromParent()
                propertiesSummaryHostingController = nil
                measuredSummaryHeight = 0
            }

            let panel = InlinePropertiesPanel(
                source: propertiesSource,
                roster: roster,
                isContact: isContact,
                isReadOnly: !interactionMode.allowsMetadataEditing,
                workspacePropertyKeys: workspacePropertyKeys,
                onChange: { [weak self] change in
                    try self?.onPropertyChange?(change)
                },
                onHide: { [weak self] in
                    self?.view.endEditing(true)
                    self?.onHideProperties?()
                },
                onHeightChange: { [weak self] newHeight in
                    guard let self else { return }
                    let rounded = max(28, ceil(newHeight))
                    if abs(self.measuredPropertiesHeight - rounded) > 1 {
                        self.measuredPropertiesHeight = rounded
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.isViewLoaded else { return }
                            self.refreshPresentationAndGutter()
                            self.layoutAuxiliaryControls()
                            self.pinToTopIfUntouched()
                        }
                    }
                },
                onDropdownChange: { [weak self] presentation in
                    self?.updatePropertyDropdownOverlay(presentation)
                }
            )

            let hosting: UIHostingController<InlinePropertiesPanel>
            if let existing = propertiesHostingController {
                existing.rootView = panel
                hosting = existing
            } else {
                let created = UIHostingController(rootView: panel)
                created.view.backgroundColor = .clear
                created.view.isOpaque = false
                created.safeAreaRegions = []
                addChild(created)
                propertiesOverlayContainer.addSubview(created.view)
                created.didMove(toParent: self)
                propertiesHostingController = created
                hosting = created
            }

            let fitting = hosting.sizeThatFits(in: CGSize(width: cardWidth, height: .greatestFiniteMagnitude))
            if fitting.height > 10 {
                measuredPropertiesHeight = max(28, ceil(fitting.height))
            }
            refreshInteractiveOverlayViews()
            return
        }

        if let hosting = propertiesHostingController {
            hosting.willMove(toParent: nil)
            hosting.view.removeFromSuperview()
            hosting.removeFromParent()
            propertiesHostingController = nil
        }
        measuredPropertiesHeight = 0
        updatePropertyDropdownOverlay(nil)

        guard shouldShowPropertiesSummary else {
            if let summary = propertiesSummaryHostingController {
                summary.willMove(toParent: nil)
                summary.view.removeFromSuperview()
                summary.removeFromParent()
                propertiesSummaryHostingController = nil
            }
            measuredSummaryHeight = 0
            refreshInteractiveOverlayViews()
            return
        }

        let summaryBar = InlinePropertiesSummaryBar(
            source: propertiesSource,
            roster: roster,
            isReadOnly: !interactionMode.allowsMetadataEditing,
            onTap: { [weak self] in
                self?.onShowProperties?()
            },
            onHeightChange: { [weak self] newHeight in
                guard let self else { return }
                let rounded = max(18, ceil(newHeight))
                if abs(self.measuredSummaryHeight - rounded) > 1 {
                    self.measuredSummaryHeight = rounded
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.isViewLoaded else { return }
                        self.refreshPresentationAndGutter()
                        self.layoutAuxiliaryControls()
                        self.pinToTopIfUntouched()
                    }
                }
            }
        )

        let summaryHosting: UIHostingController<InlinePropertiesSummaryBar>
        if let existing = propertiesSummaryHostingController {
            existing.rootView = summaryBar
            summaryHosting = existing
        } else {
            let created = UIHostingController(rootView: summaryBar)
            created.view.backgroundColor = .clear
            created.view.isOpaque = false
            created.safeAreaRegions = []
            addChild(created)
            propertiesOverlayContainer.addSubview(created.view)
            created.didMove(toParent: self)
            propertiesSummaryHostingController = created
            summaryHosting = created
        }

        let fitting = summaryHosting.sizeThatFits(in: CGSize(width: cardWidth, height: .greatestFiniteMagnitude))
        if fitting.height > 6 {
            measuredSummaryHeight = max(18, ceil(fitting.height))
        }
        refreshInteractiveOverlayViews()
    }

    private func responsiveHorizontalInset(for width: CGFloat) -> CGFloat {
        let maxReadableWidth: CGFloat = 760
        guard width > maxReadableWidth + 40 else { return 20 }
        return floor((width - maxReadableWidth) / 2)
    }

    private var isOutlineMode: Bool {
        mode == .outline
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let horizontalInset = responsiveHorizontalInset(for: textView.bounds.width)
        let insetChanged = abs(textView.textContainerInset.left - horizontalInset) > 0.5
            || abs(textView.textContainerInset.right - horizontalInset) > 0.5
        let widgetWidthChanged = !widgetHostingControllers.isEmpty && abs(textView.bounds.width - lastWidgetMeasureWidth) > 2
        let propertiesWidthChanged = (propertiesHostingController != nil || propertiesSummaryHostingController != nil)
            && abs(textView.bounds.width - lastPropertiesMeasureWidth) > 2
        let previewWidthChanged = presentation.needsLinkedPreviewLayout(in: textView)
        let categoryChanged = lastContentSizeCategory != textView.traitCollection.preferredContentSizeCategory
        if insetChanged || widgetWidthChanged || propertiesWidthChanged || previewWidthChanged || categoryChanged || presentation.needsImageLayout(in: textView) {
            if insetChanged {
                var inset = textView.textContainerInset
                inset.left = horizontalInset
                inset.right = horizontalInset
                textView.textContainerInset = inset
                placeholderLeadingConstraint?.constant = horizontalInset + computedTitleLeadingIndent()
            }
            if propertiesWidthChanged || categoryChanged {
                updatePropertiesHeader()
            }
            refreshPresentationAndGutter()
        } else {
            gutter.update(
                document: presentation.document,
                blocks: blocks,
                linkIcons: presentation.linkIcons,
                imageSpans: presentation.imageSpans,
                imageProvider: imageProvider,
                focusedListLine: (isOutlineMode || !interactionMode.allowsTextEditing) ? nil : currentFocusedListLine(),
                in: textView,
                isOutlineMode: isOutlineMode,
                isReadOnly: !interactionMode.allowsChecklistToggle
            )
            layoutTitleIconAndProperties()
            layoutLinkedPreviews()
            layoutEmbeddedWidgetViews()
            markerOverlay.setNeedsDisplay()
        }
        layoutAuxiliaryControls()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if lastContentSizeCategory != textView.traitCollection.preferredContentSizeCategory {
            refreshPresentationAndGutter()
            layoutAuxiliaryControls()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let deferredSelection = pendingDeferredSelection {
            pendingDeferredSelection = nil
            pendingDeferredFocus = false
            didAutoFocus = true
            if interactionMode.allowsTextEditing {
                applySelectionAndFocus(deferredSelection)
            }
        } else if pendingDeferredFocus {
            pendingDeferredFocus = false
            didAutoFocus = true
            if interactionMode.allowsTextEditing {
                focusEditorPreservingSelection()
            }
        } else if autoFocus && !didAutoFocus && interactionMode.allowsTextEditing {
            didAutoFocus = true
            let endOffset = (textView.text as NSString?)?.length ?? 0
            textView.selectedRange = NSRange(location: endOffset, length: 0)
            textView.becomeFirstResponder()
        }
    }

    func configure(from parent: BlockNoteEditor) {
        isConfiguringFromParent = true
        defer { isConfiguringFromParent = false }
        let pathChanged = self.path != parent.path
        let modeChanged = self.mode != parent.mode
        let interactionModeChanged = self.interactionMode != parent.interactionMode
        let bodyChanged = self.latestBody != parent.body
        let assetChanged = self.assetRevisionTick != parent.assetRevisionTick
        let linksChanged = self.linkIcons != parent.linkIcons
        let workspacePresentationChanged = self.workspaceRevisionTick != parent.workspaceRevisionTick
            && (!widgetHostingControllers.isEmpty || blocks.contains {
                $0.isListItem && !$0.isExternalLink && $0.linkTarget != nil
            })
        let headerChanged = self.pageIcon != parent.pageIcon
            || self.showsProperties != parent.showsProperties
            || self.canShowProperties != parent.canShowProperties
            || self.propertiesSource != parent.propertiesSource
            || self.workspacePropertyKeys != parent.workspacePropertyKeys
            || self.isContact != parent.isContact
            || (self.roster == nil) != (parent.roster == nil)

        self.path = parent.path
        self.mode = parent.mode
        self.interactionMode = parent.interactionMode
        self.latestBody = parent.body
        self.autoFocus = parent.autoFocus
        self.assetRevisionTick = parent.assetRevisionTick
        self.workspaceRevisionTick = parent.workspaceRevisionTick
        self.pageIcon = parent.pageIcon
        self.showsProperties = parent.showsProperties
        self.canShowProperties = parent.canShowProperties
        self.propertiesSource = parent.propertiesSource
        self.workspacePropertyKeys = parent.workspacePropertyKeys
        self.roster = parent.roster
        self.isContact = parent.isContact
        self.onTapIcon = parent.onTapIcon
        self.onShowProperties = parent.onShowProperties
        self.onHideProperties = parent.onHideProperties
        self.onPropertyChange = parent.onPropertyChange
        self.liveMarkers = parent.liveMarkers
        self.liveHighlights = parent.liveHighlights
        self.linkIcons = parent.linkIcons
        self.linkedListNote = parent.linkedListNote
        self.imageProvider = parent.imageProvider
        self.widgetContentProvider = parent.widgetContentProvider
        self.onEdit = parent.onEdit
        self.onCreateOrOpenSubNote = parent.onCreateOrOpenSubNote
        self.onOpenLinkedTarget = parent.onOpenLinkedTarget
        self.onOpenTag = parent.onOpenTag
        self.onOpenWidgetEntry = parent.onOpenWidgetEntry
        self.onToggleWidgetTodo = parent.onToggleWidgetTodo
        self.onConfigureWidget = parent.onConfigureWidget
        self.onTapImage = parent.onTapImage
        self.onInsertPhoto = parent.onInsertPhoto
        self.onDismissKeyboard = parent.onDismissKeyboard
        self.onFocusChange = parent.onFocusChange
        self.onSelectionChange = parent.onSelectionChange

        if pathChanged {
            self.didAutoFocus = false
            self.userDidScroll = false
            self.pendingDeferredFocus = false
            self.pendingDeferredSelection = nil
            self.lastEditableSelection = nil
            cancelPendingURLTitleTasks()
        }

        if isViewLoaded {
            textView.tintColor = parent.localCollaboratorColor
            textView.isOutlineMode = isOutlineMode
            textView.isEditable = interactionMode.allowsTextEditing
            #if targetEnvironment(macCatalyst)
            textView.inputAccessoryView = nil
            let showsDesktopBar = interactionMode.allowsTextEditing
            desktopFormattingBar.isHidden = !showsDesktopBar
            desktopFormattingBarHeightConstraint?.constant = showsDesktopBar ? 40 : 0
            desktopFormattingBar.setOutlineMode(isOutlineMode)
            #else
            textView.inputAccessoryView = interactionMode.allowsTextEditing ? keyboard : nil
            #endif
            keyboard.setOutlineMode(isOutlineMode)
            textView.accessibilityLabel = isOutlineMode ? "Outline editor" : "Note text"
            textView.accessibilityIdentifier = isOutlineMode ? "outline-editor" : "Note text"

            // When a deferred `+` draft saves to its sluggified path, the body is already identical:
            // avoid resetting textView/selection so typing continues uninterrupted without losing keystrokes.
            let isSeamlessDraftPromotion = pathChanged && !modeChanged && !bodyChanged && (textView.text ?? "") == parent.body
            if modeChanged || (interactionModeChanged && !interactionMode.allowsTextEditing) {
                view.endEditing(true)
            }
            if headerChanged || pathChanged || modeChanged || interactionModeChanged {
                updatePropertiesHeader()
            }
            if (pathChanged || modeChanged || bodyChanged) && !isSeamlessDraftPromotion {
                if !isUpdatingFromLocalEdit || modeChanged {
                    syncTextIfNeeded(force: pathChanged || modeChanged)
                }
            } else if assetChanged || linksChanged || workspacePresentationChanged || headerChanged || interactionModeChanged || isSeamlessDraftPromotion {
                refreshPresentationAndGutter()
            }

            if isOutlineMode {
                markerOverlay.update(markers: [], highlights: [])
            } else {
                markerOverlay.update(markers: liveMarkers, highlights: liveHighlights)
            }

            layoutAuxiliaryControls()

            if lastInsertToken != parent.pendingInsertToken {
                lastInsertToken = parent.pendingInsertToken
                if interactionMode.allowsTextEditing, let snippet = parent.pendingInsertText, !snippet.isEmpty {
                    insertSnippetAtCursor(snippet)
                }
            }

            if lastFocusTitleTrigger != parent.focusTitleTrigger {
                lastFocusTitleTrigger = parent.focusTitleTrigger
                if interactionMode.allowsTextEditing {
                    let titleRange = presentation.document.titleSelectionRange()
                    textView.becomeFirstResponder()
                    textView.selectedRange = titleRange
                }
            }

            if lastFocusEditorTrigger != parent.focusEditorTrigger {
                lastFocusEditorTrigger = parent.focusEditorTrigger
                if interactionMode.allowsTextEditing {
                    if view.window != nil {
                        focusEditorPreservingSelection()
                    } else {
                        pendingDeferredFocus = true
                    }
                }
            }

            if lastPendingSelectionToken != parent.pendingSelectionToken {
                lastPendingSelectionToken = parent.pendingSelectionToken
                if interactionMode.allowsTextEditing, let target = parent.pendingSelectionRange {
                    let maxLen = (textView.text as NSString?)?.length ?? 0
                    let clampedLoc = max(0, min(target.location, maxLen))
                    let clampedLen = max(0, min(target.length, maxLen - clampedLoc))
                    let clampedRange = NSRange(location: clampedLoc, length: clampedLen)
                    isProgrammaticUpdate = true
                    textView.selectedRange = clampedRange
                    isProgrammaticUpdate = false
                    if view.window != nil {
                        applySelectionAndFocus(clampedRange)
                    } else {
                        pendingDeferredSelection = clampedRange
                    }
                }
            }
        }
    }

    private func focusEditorPreservingSelection() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.interactionMode.allowsTextEditing else { return }
            if !self.textView.isFirstResponder {
                let maxLen = (self.textView.text as NSString?)?.length ?? 0
                if let saved = self.lastEditableSelection, saved.location != NSNotFound {
                    let loc = max(0, min(saved.location, maxLen))
                    let len = max(0, min(saved.length, maxLen - loc))
                    self.isProgrammaticUpdate = true
                    self.textView.selectedRange = NSRange(location: loc, length: len)
                    self.isProgrammaticUpdate = false
                } else if self.textView.selectedRange.location == NSNotFound {
                    self.textView.selectedRange = NSRange(location: 0, length: 0)
                }
                self.textView.becomeFirstResponder()
            }
            self.refreshPresentationAndGutter()
        }
    }

    private func applySelectionAndFocus(_ range: NSRange) {
        lastEditableSelection = range
        isProgrammaticUpdate = true
        textView.selectedRange = range
        isProgrammaticUpdate = false
        if textView.isFirstResponder {
            textView.scrollRangeToVisible(range)
            refreshPresentationAndGutter()
            layoutAuxiliaryControls()
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.interactionMode.allowsTextEditing else { return }
            self.textView.becomeFirstResponder()
            self.isProgrammaticUpdate = true
            self.textView.selectedRange = range
            self.isProgrammaticUpdate = false
            self.textView.scrollRangeToVisible(range)
            self.refreshPresentationAndGutter()
            self.layoutAuxiliaryControls()
        }
    }

    // MARK: - Embedded Markdown Widgets (Inline Hosted SwiftUI Cards)

    private func currentFocusedSelection() -> NSRange? {
        guard textView.isFirstResponder else { return nil }
        let sel = textView.selectedRange
        return sel.location == NSNotFound ? nil : sel
    }

    private func beginEditingWidget(_ block: EmbeddedWidgetBlock) {
        guard interactionMode.allowsWidgetEditing else { return }
        let nsLen = (textView.text as NSString?)?.length ?? 0
        guard block.fullRange.location <= nsLen else { return }
        let targetLoc = min(nsLen, block.fullRange.location + min(3, max(0, block.fullRange.length)))
        isProgrammaticUpdate = true
        textView.selectedRange = NSRange(location: targetLoc, length: 0)
        isProgrammaticUpdate = false
        textView.becomeFirstResponder()
        refreshPresentationAndGutter()
        layoutAuxiliaryControls()
    }

    private func updateEmbeddedWidgetControllers(_ allWidgets: [EmbeddedWidgetBlock]) -> [Int: CGFloat] {
        guard isViewLoaded else { return [:] }
        guard !allWidgets.isEmpty else {
            removeAllEmbeddedWidgets()
            return [:]
        }

        let focusedSel = currentFocusedSelection()
        let editingLocation: Int? = focusedSel.flatMap { sel in
            allWidgets.first(where: {
                sel.location >= $0.fullRange.location && sel.location <= NSMaxRange($0.fullRange)
            })?.fullRange.location
        }
        let hasPinned = allWidgets.contains { $0.kind == .pinned }
        let containerWidth = max(textView.bounds.width, 320)
        lastWidgetMeasureWidth = textView.bounds.width
        let horizontalInset = responsiveHorizontalInset(for: containerWidth)
        let cardWidth = max(200, containerWidth - horizontalInset * 2)

        var activeKeys = Set<Int>()
        var heights: [Int: CGFloat] = [:]

        for block in allWidgets where block.fullRange.location != editingLocation {
            let key = block.fullRange.location
            activeKeys.insert(key)
            let content = widgetContentProvider?(block, hasPinned) ?? .entries([])
            let cardView = EmbeddedWidgetCardView(
                block: block,
                content: content,
                onSelectEntry: { [weak self] targetPath in
                    self?.view.endEditing(true)
                    self?.onOpenWidgetEntry?(targetPath)
                },
                onToggleTodo: { [weak self] row in
                    self?.onToggleWidgetTodo?(row)
                },
                onConfigure: (interactionMode.allowsWidgetEditing && block.kind == .recent) ? { [weak self] in
                    self?.view.endEditing(true)
                    self?.onConfigureWidget?(block)
                } : nil,
                onEditSource: interactionMode.allowsWidgetEditing ? { [weak self] in
                    self?.beginEditingWidget(block)
                } : nil
            )
            let hosting: UIHostingController<EmbeddedWidgetCardView>
            if let existing = widgetHostingControllers[key] {
                existing.rootView = cardView
                hosting = existing
            } else {
                let created = UIHostingController(rootView: cardView)
                created.view.backgroundColor = .clear
                created.view.isOpaque = false
                created.safeAreaRegions = []
                addChild(created)
                textView.addSubview(created.view)
                created.didMove(toParent: self)
                widgetHostingControllers[key] = created
                hosting = created
            }
            hosting.traitOverrides.preferredContentSizeCategory = textView.traitCollection.preferredContentSizeCategory
            hosting.view.setNeedsLayout()
            let fitting = hosting.sizeThatFits(in: CGSize(width: cardWidth, height: .greatestFiniteMagnitude))
            heights[key] = max(68, ceil(fitting.height))
        }

        for staleKey in Set(widgetHostingControllers.keys).subtracting(activeKeys) {
            if let hosting = widgetHostingControllers.removeValue(forKey: staleKey) {
                hosting.willMove(toParent: nil)
                hosting.view.removeFromSuperview()
                hosting.removeFromParent()
            }
        }

        return heights
    }

    private func removeAllEmbeddedWidgets() {
        for (_, hosting) in widgetHostingControllers {
            hosting.willMove(toParent: nil)
            hosting.view.removeFromSuperview()
            hosting.removeFromParent()
        }
        widgetHostingControllers.removeAll()
        measuredWidgetHeights.removeAll()
    }

    private func layoutEmbeddedWidgetViews() {
        guard isViewLoaded, !widgetHostingControllers.isEmpty else { return }
        let width = textView.bounds.width
        guard width > 0 else { return }
        let inset = textView.textContainerInset
        let cardWidth = max(200, width - inset.left - inset.right)
        let nsLength = (textView.text as NSString?)?.length ?? 0

        let safeVisibleRect = CGRect(
            x: textView.contentOffset.x,
            y: textView.contentOffset.y + textView.adjustedContentInset.top,
            width: textView.bounds.width,
            height: max(0, textView.bounds.height - textView.adjustedContentInset.top - textView.adjustedContentInset.bottom)
        ).insetBy(dx: 0, dy: 4)

        textView.layoutManager.ensureLayout(for: textView.textContainer)
        for span in presentation.widgetSpans {
            let loc = span.block.fullRange.location
            guard loc < nsLength, let hosting = widgetHostingControllers[loc] else { continue }
            let glyphIndex = textView.layoutManager.glyphIndexForCharacter(at: loc)
            guard glyphIndex < textView.layoutManager.numberOfGlyphs else { continue }
            let lineRect = textView.layoutManager.lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: nil)
            let targetFrame = CGRect(
                x: inset.left,
                y: lineRect.minY + inset.top + 4,
                width: cardWidth,
                height: span.displayHeight
            )
            if hosting.view.frame != targetFrame {
                hosting.view.frame = targetFrame
            }
            let visibleIntersection = targetFrame.intersection(safeVisibleRect)
            let isOnScreen = !visibleIntersection.isNull && visibleIntersection.height >= 24
            if hosting.view.accessibilityElementsHidden == isOnScreen {
                hosting.view.accessibilityElementsHidden = !isOnScreen
            }
        }
    }

    // MARK: - Auxiliary Controls & Bottom Inset

    private func layoutAuxiliaryControls() {
        guard isViewLoaded else { return }
        let width = textView.bounds.width
        guard width > 0 else { return }

        textView.layoutManager.ensureLayout(for: textView.textContainer)
        let used = textView.layoutManager.usedRect(for: textView.textContainer)
        let usedBottomY = used.maxY + textView.textContainerInset.top
        let previewsBottom = linkedPreviewLabels.map { $0.frame.maxY }.max() ?? 0
        var textBottomY = max(usedBottomY, previewsBottom, 88)
        if let propsView = propertiesHostingController?.view, shouldShowPropertiesPanel {
            let propsInTextView = propertiesOverlayContainer.convert(propsView.frame, to: textView)
            textBottomY = max(textBottomY, propsInTextView.maxY + 12)
        } else if let summaryView = propertiesSummaryHostingController?.view, shouldShowPropertiesSummary {
            let summaryInTextView = propertiesOverlayContainer.convert(summaryView.frame, to: textView)
            textBottomY = max(textBottomY, summaryInTextView.maxY + 10)
        }
        let nsLength = (textView.text as NSString?)?.length ?? 0
        for span in presentation.imageSpans where span.fullRange.location < nsLength {
            let glyphIndex = textView.layoutManager.glyphIndexForCharacter(at: span.fullRange.location)
            guard glyphIndex < textView.layoutManager.numberOfGlyphs else { continue }
            let lineRect = textView.layoutManager.lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: nil)
            textBottomY = max(textBottomY, lineRect.minY + textView.textContainerInset.top + span.displayHeight)
        }
        for span in presentation.widgetSpans where span.block.fullRange.location < nsLength {
            let glyphIndex = textView.layoutManager.glyphIndexForCharacter(at: span.block.fullRange.location)
            guard glyphIndex < textView.layoutManager.numberOfGlyphs else { continue }
            let lineRect = textView.layoutManager.lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: nil)
            textBottomY = max(textBottomY, lineRect.minY + textView.textContainerInset.top + 8 + span.displayHeight)
        }

        if let checklist = lastChecklistItem {
            let glyph = textView.layoutManager.glyphIndexForCharacter(at: NSMaxRange(checklist.rawRange) - 1)
            let line = textView.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: textView.traitCollection)
            let side: CGFloat = max(44, ceil(font.lineHeight))
            let inset = textView.textContainerInset
            let markerCenterX = inset.left + font.pointSize * 0.575
            addChecklistItemButton.setPreferredSymbolConfiguration(
                UIImage.SymbolConfiguration(font: font), forImageIn: .normal
            )
            addChecklistItemButton.frame = CGRect(x: max(0, markerCenterX - side / 2),
                                                   y: max(previewsBottom, line.maxY + inset.top) + 4, width: side, height: side)
            if addChecklistItemButton.superview == nil {
                textView.addSubview(addChecklistItemButton)
            }
            textBottomY = max(textBottomY, addChecklistItemButton.frame.maxY)
        } else {
            addChecklistItemButton.removeFromSuperview()
        }

        let extraTail = max(0, textBottomY - usedBottomY)
        let desiredBottomInset = max(200, extraTail + 140)
        if abs(textView.textContainerInset.bottom - desiredBottomInset) > 1 {
            textView.textContainerInset.bottom = desiredBottomInset
        }
    }

    private var lastChecklistItem: MarkdownBlock? {
        guard interactionMode.allowsTextEditing && !isOutlineMode else { return nil }
        let titleLocation = presentation.document.leadingTitleRange?.location
        var lastItem: MarkdownBlock?
        for block in blocks where block.rawRange.location != titleLocation {
            if block.isChecklist {
                lastItem = block
            } else if !block.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return nil
            }
        }
        return lastItem
    }

    private func addChecklistItem() {
        guard let lastItem = lastChecklistItem, textView.markedTextRange == nil else { return }
        let end = NSMaxRange(lastItem.rawRange)
        let selection: NSRange
        if !lastItem.isChecked, lastItem.indentLevel == 0, lastItem.contentRange.length == 0,
           lastItem.rawText.last?.isWhitespace == true {
            selection = NSRange(location: end, length: 0)
            textView.selectedRange = selection
        } else {
            let source = (textView.text ?? "") as NSString
            let ending = source.substring(with: NSRange(location: end, length: NSMaxRange(lastItem.lineRange) - end))
            let replacement = (ending.isEmpty ? "\n" : ending) + NoteMarkdown.ListKind.checklist(false).prefix
            selection = NSRange(location: end + replacement.utf16.count, length: 0)
            applyMarkdownEdit(MarkdownEdit(range: NSRange(location: end, length: 0),
                                           replacement: replacement, selection: selection))
        }
        textView.becomeFirstResponder()
        textView.scrollRangeToVisible(selection)
    }

    // MARK: - Sync & Presentation

    private func currentFocusedListLine() -> Int? {
        guard textView.isFirstResponder, textView.selectedRange.length == 0 else { return nil }
        let loc = textView.selectedRange.location
        let text = textView.text ?? ""
        let ns = text as NSString
        guard loc <= ns.length else { return nil }
        let lineRange = ns.lineRange(for: NSRange(location: min(loc, ns.length), length: 0))
        guard let item = presentation.document.listItems.first(where: { $0.line.location == lineRange.location }) else {
            return nil
        }
        switch item.kind {
        case .bullet, .checklist:
            let label = blocks.first(where: { $0.rawRange.location == lineRange.location })?.displayText ?? item.label
            return label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : lineRange.location
        case .ordered:
            return nil
        }
    }

    private func syncTextIfNeeded(force: Bool, desiredSelection: NSRange? = nil) {
        let currentText = textView.text ?? ""
        if force || currentText != latestBody {
            let previousSelection = desiredSelection ?? textView.selectedRange
            let projectedSelection: NSRange
            if desiredSelection != nil {
                projectedSelection = previousSelection
            } else if previousSelection.location != NSNotFound {
                let oldRange = previousSelection.location..<(previousSelection.location + previousSelection.length)
                if let mapped = LiveCursor.project(oldRange, from: currentText, to: latestBody) {
                    projectedSelection = NSRange(location: mapped.lowerBound, length: mapped.count)
                } else {
                    projectedSelection = NSRange(location: LiveCursor.boundary(atOrBefore: previousSelection.location, in: latestBody), length: 0)
                }
            } else {
                projectedSelection = NSRange(location: 0, length: 0)
            }

            isProgrammaticUpdate = true
            textView.text = latestBody
            let maxLen = (latestBody as NSString).length
            let clampedLoc = max(0, min(projectedSelection.location, maxLen))
            let clampedLen = max(0, min(projectedSelection.length, maxLen - clampedLoc))
            textView.selectedRange = NSRange(location: clampedLoc, length: clampedLen)
            isProgrammaticUpdate = false
        } else if let desiredSelection {
            let maxLen = (currentText as NSString).length
            let clampedLoc = max(0, min(desiredSelection.location, maxLen))
            let clampedLen = max(0, min(desiredSelection.length, maxLen - clampedLoc))
            textView.selectedRange = NSRange(location: clampedLoc, length: clampedLen)
        }

        blocks = MarkdownBlocks.parse(textView.text ?? "")
        refreshPresentationAndGutter()
        layoutAuxiliaryControls()
    }

    private func refreshPresentationAndGutter() {
        lastContentSizeCategory = textView.traitCollection.preferredContentSizeCategory
        let titleFont = UIFont.preferredFont(forTextStyle: .title1, compatibleWith: textView.traitCollection)
        let desc = titleFont.fontDescriptor.withSymbolicTraits(.traitBold) ?? titleFont.fontDescriptor
        placeholderLabel.font = UIFont(descriptor: desc, size: titleFont.pointSize)
        placeholderLabel.isHidden = !interactionMode.allowsTextEditing || !(textView.text ?? "").isEmpty

        let widgets = isOutlineMode ? [] : EmbeddedWidgetParser.parse(textView.text ?? "")
        measuredWidgetHeights = updateEmbeddedWidgetControllers(widgets)
        let focusedSel = (isOutlineMode || !interactionMode.allowsTextEditing) ? nil : currentFocusedSelection()
        let focusedLine = (isOutlineMode || !interactionMode.allowsTextEditing) ? nil : currentFocusedListLine()
        let titleIndent = computedTitleLeadingIndent()
        let titleSpacing = computedTitleBottomSpacing()
        var previews: [Int: MarkdownPresentation.LinkedPreview] = [:]
        if !isOutlineMode, let linkedListNote {
            for block in blocks where block.isListItem && !block.isExternalLink {
                guard let target = block.linkTarget, let note = linkedListNote(target) else { continue }
                let fallback = block.isChecklist && note.description == nil
                    ? WorkspaceIndex.checklistPreview(for: note, itemTitle: WorkspaceTodoExtractor.cleanDisplayText(from: block.displayText))
                    : nil
                if note.shortDescription != nil || note.description != nil || fallback != nil {
                    previews[block.rawRange.location] = .init(
                        short: note.shortDescription, description: note.description, checklistFallback: fallback
                    )
                }
            }
        }
        presentation.update(
            textView,
            sourcePath: path,
            focusedListLine: focusedLine,
            iconsByPath: linkIcons,
            linkedPreviews: previews,
            assetTick: assetRevisionTick,
            imageProvider: imageProvider,
            isOutlineMode: isOutlineMode,
            focusedSelection: focusedSel,
            widgetHeights: measuredWidgetHeights,
            titleLeadingIndent: titleIndent,
            titleBottomSpacing: titleSpacing,
            blocks: blocks,
            widgets: widgets
        )
        let verifiedFocusedLine = (isOutlineMode || !interactionMode.allowsTextEditing) ? nil : currentFocusedListLine()
        if verifiedFocusedLine != focusedLine {
            presentation.update(
                textView,
                sourcePath: path,
                focusedListLine: verifiedFocusedLine,
                iconsByPath: linkIcons,
                linkedPreviews: previews,
                assetTick: assetRevisionTick,
                imageProvider: imageProvider,
                isOutlineMode: isOutlineMode,
                focusedSelection: focusedSel,
                widgetHeights: measuredWidgetHeights,
                titleLeadingIndent: titleIndent,
                titleBottomSpacing: titleSpacing,
                blocks: blocks,
                widgets: widgets
            )
        }
        gutter.update(
            document: presentation.document,
            blocks: blocks,
            linkIcons: presentation.linkIcons,
            imageSpans: presentation.imageSpans,
            imageProvider: imageProvider,
            focusedListLine: verifiedFocusedLine,
            in: textView,
            isOutlineMode: isOutlineMode,
            isReadOnly: !interactionMode.allowsChecklistToggle
        )
        layoutTitleIconAndProperties()
        layoutLinkedPreviews()
        layoutEmbeddedWidgetViews()
        markerOverlay.setNeedsDisplay()
        let activeFormats = presentation.document.activeFormats(at: textView.selectedRange)
        keyboard.updateActiveFormats(activeFormats)
        #if targetEnvironment(macCatalyst)
        desktopFormattingBar.updateActiveFormats(activeFormats)
        #endif
    }

    private func layoutLinkedPreviews() {
        let details = presentation.linkedPreviewLabels
        while linkedPreviewLabels.count > details.count {
            linkedPreviewLabels.removeLast().removeFromSuperview()
        }
        for (index, detail) in details.enumerated() {
            if index == linkedPreviewLabels.count {
                let label = UILabel()
                label.textColor = .secondaryLabel
                label.isUserInteractionEnabled = false
                label.isAccessibilityElement = true
                linkedPreviewLabels.append(label)
                textView.addSubview(label)
            }
            let label = linkedPreviewLabels[index]
            label.font = UIFont.preferredFont(forTextStyle: detail.kind.textStyle, compatibleWith: textView.traitCollection)
            label.numberOfLines = detail.kind == .checklistFallback ? 2 : 0
            label.lineBreakMode = detail.kind == .checklistFallback ? .byTruncatingTail : .byWordWrapping
            label.text = detail.text
            label.accessibilityIdentifier = detail.kind.rawValue
            label.frame = detail.frame.offsetBy(dx: 0, dy: textView.textContainerInset.top)
        }
    }

    private func wireFormattingBar(_ bar: MarkdownFormattingBar) {
        bar.onHeading = { [weak self] in self?.cycleHeading() }
        bar.onBold = { [weak self] in self?.applyBold() }
        bar.onBullet = { [weak self] in self?.toggleListKind(.bullet) }
        bar.onChecklist = { [weak self] in self?.toggleListKind(.checklist(false)) }
        bar.onOutdent = { [weak self] in self?.applyIndent(outdent: true) }
        bar.onIndent = { [weak self] in self?.applyIndent(outdent: false) }
        bar.onInsertPhoto = { [weak self] in self?.onInsertPhoto?() }
        bar.onDismissKeyboard = { [weak self] in
            self?.view.endEditing(true)
            self?.onDismissKeyboard?()
        }
    }

    private func wireKeyboardActions() {
        textView.headingCommand = { [weak self] in self?.cycleHeading() }
        textView.boldCommand = { [weak self] in self?.applyBold() }
        textView.bulletCommand = { [weak self] in self?.toggleListKind(.bullet) }
        textView.checklistCommand = { [weak self] in self?.toggleListKind(.checklist(false)) }
        textView.indentCommand = { [weak self] in self?.applyIndent(outdent: false) }
        textView.outdentCommand = { [weak self] in self?.applyIndent(outdent: true) }
        textView.onSmartPaste = { [weak self] pastedText in
            self?.handleSmartPaste(pastedText) ?? false
        }

        wireFormattingBar(keyboard.formattingBar)
        #if targetEnvironment(macCatalyst)
        wireFormattingBar(desktopFormattingBar)
        #endif
    }

    private func insertSnippetAtCursor(_ snippet: String) {
        guard interactionMode.allowsTextEditing else { return }
        let current = (textView.text ?? "") as NSString
        let sel = textView.selectedRange
        let insertLoc = sel.location == NSNotFound ? current.length : min(sel.location, current.length)
        let insertLen = sel.location == NSNotFound ? 0 : min(sel.length, current.length - insertLoc)
        let needsLeadingNewline = insertLoc > 0 && current.character(at: insertLoc - 1) != 0x0A
        let needsTrailingNewline = (insertLoc + insertLen) < current.length
            && current.character(at: insertLoc + insertLen) != 0x0A
        let wrapped = (needsLeadingNewline ? "\n" : "") + snippet + (needsTrailingNewline ? "\n" : "\n")
        let updated = current.replacingCharacters(in: NSRange(location: insertLoc, length: insertLen), with: wrapped)
        let newCursor = insertLoc + (wrapped as NSString).length

        latestBody = updated
        isUpdatingFromLocalEdit = true
        onEdit?(updated)
        isUpdatingFromLocalEdit = false
        syncTextIfNeeded(force: true, desiredSelection: NSRange(location: newCursor, length: 0))
    }

    private func applyMarkdownEdit(_ edit: MarkdownEdit) {
        guard interactionMode.allowsTextEditing else { return }
        let current = (textView.text ?? "") as NSString
        guard edit.range.location != NSNotFound,
              edit.range.location <= current.length,
              edit.range.length <= current.length - edit.range.location else { return }

        let updated = current.replacingCharacters(in: edit.range, with: edit.replacement)
        latestBody = updated
        isUpdatingFromLocalEdit = true
        onEdit?(updated)
        isUpdatingFromLocalEdit = false
        syncTextIfNeeded(force: true, desiredSelection: edit.selection)
    }

    private func cancelPendingURLTitleTasks() {
        for task in pendingURLTitleTasks.values {
            task.cancel()
        }
        pendingURLTitleTasks.removeAll()
    }

    private func handleSmartPaste(_ pastedText: String) -> Bool {
        guard interactionMode.allowsTextEditing, textView.markedTextRange == nil else { return false }
        let currentText = textView.text ?? ""
        let doc = presentation.isSynchronized(with: currentText)
            ? presentation.document
            : NoteMarkdown(currentText)

        switch SmartURLPaste.decidePaste(in: doc, selection: textView.selectedRange, pastedText: pastedText) {
        case .wrapSelection(let edit):
            applyMarkdownEdit(edit)
            return true

        case .insertBareURL(let edit, let urlRange, let url):
            applyMarkdownEdit(edit)
            if SmartURLPaste.isPublicFetchableURL(url) {
                let expectedPath = path
                let taskID = UUID()
                let originalURL = url.absoluteString
                let task = Task { [weak self] in
                    let title = await URLTitleFetcher.fetchTitle(for: url)
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        self.pendingURLTitleTasks.removeValue(forKey: taskID)
                        guard !Task.isCancelled,
                              self.interactionMode.allowsTextEditing,
                              self.path == expectedPath,
                              self.textView.markedTextRange == nil,
                              let title,
                              !title.isEmpty else {
                            return
                        }
                        let body = self.textView.text ?? self.latestBody
                        guard let upgrade = SmartURLPaste.upgradeBareURLEdit(
                            in: body,
                            originalURL: originalURL,
                            preferredRange: urlRange,
                            title: title,
                            currentSelection: self.textView.selectedRange
                        ) else {
                            return
                        }
                        self.applyMarkdownEdit(upgrade)
                    }
                }
                pendingURLTitleTasks[taskID] = task
            }
            return true

        case .passthrough:
            return false
        }
    }

    private func cycleHeading() {
        guard interactionMode.allowsTextEditing else { return }
        guard let edit = presentation.document.cycleHeadingEdit(at: textView.selectedRange) else { return }
        applyMarkdownEdit(edit)
    }

    private func applyBold() {
        guard let edit = presentation.document.boldEdit(at: textView.selectedRange) else { return }
        applyMarkdownEdit(edit)
    }

    private func toggleListKind(_ kind: NoteMarkdown.ListKind) {
        guard let edit = presentation.document.listEdit(kind, at: textView.selectedRange) else { return }
        applyMarkdownEdit(edit)
    }

    private func applyIndent(outdent: Bool) {
        guard let edit = presentation.document.indentEdit(
            outdent: outdent,
            at: textView.selectedRange,
            includeNonListLines: isOutlineMode
        ) else { return }
        selectionHaptic.selectionChanged()
        applyMarkdownEdit(edit)
    }

    private func lineScreenRect(atLineLocation lineLocation: Int) -> CGRect? {
        let ns = (textView.text ?? "") as NSString
        guard lineLocation >= 0, lineLocation < ns.length else { return nil }
        let layout = textView.layoutManager
        layout.ensureLayout(for: textView.textContainer)
        let glyphIndex = layout.glyphIndexForCharacter(at: lineLocation)
        guard glyphIndex < layout.numberOfGlyphs else { return nil }
        let frag = layout.lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        let inset = textView.textContainerInset
        let inTextView = CGRect(x: 0, y: frag.minY + inset.top - 4, width: textView.bounds.width, height: frag.height + 8)
        return textView.convert(inTextView, to: view)
    }

    private func toggleChecklist(atMarkerLocation markerLocation: Int) {
        guard interactionMode.allowsChecklistToggle else { return }
        let ns = latestBody as NSString
        guard markerLocation >= 0, markerLocation <= ns.length else { return }
        let lineRange = ns.lineRange(for: NSRange(location: min(markerLocation, max(0, ns.length - 1)), length: 0))

        guard let sorted = MarkdownBlocks.toggleAndSortChecklist(in: latestBody, atLineLocation: lineRange.location) else {
            if let edit = presentation.document.checklistEdit(marker: markerLocation, selection: textView.selectedRange) {
                applyMarkdownEdit(edit)
            }
            return
        }

        let shouldAnimate = sorted.didReorder && !UIAccessibility.isReduceMotionEnabled
        let oldRect = shouldAnimate ? lineScreenRect(atLineLocation: sorted.movedFromLine) : nil
        let snapshotView: UIView?
        if let oldRect, oldRect.intersects(view.bounds) {
            let clamped = oldRect.intersection(view.bounds)
            snapshotView = clamped.isEmpty ? nil : view.resizableSnapshotView(from: clamped, afterScreenUpdates: false, withCapInsets: .zero)
            snapshotView?.frame = clamped
        } else {
            snapshotView = nil
        }

        let previousSelection = textView.selectedRange
        latestBody = sorted.body
        isUpdatingFromLocalEdit = true
        onEdit?(sorted.body)
        isUpdatingFromLocalEdit = false
        syncTextIfNeeded(force: true, desiredSelection: previousSelection)

        if let snapshot = snapshotView,
           let newRect = lineScreenRect(atLineLocation: sorted.movedToLine) {
            snapshot.layer.cornerRadius = 8
            snapshot.layer.shadowColor = UIColor.black.cgColor
            snapshot.layer.shadowOpacity = 0.10
            snapshot.layer.shadowRadius = 6
            snapshot.layer.shadowOffset = CGSize(width: 0, height: 2)
            snapshot.isUserInteractionEnabled = false
            view.addSubview(snapshot)

            let targetOrigin = CGPoint(x: snapshot.frame.minX, y: newRect.minY)
            UIView.animate(
                withDuration: 0.30,
                delay: 0,
                usingSpringWithDamping: 0.86,
                initialSpringVelocity: 0.35,
                options: [.allowUserInteraction, .curveEaseInOut]
            ) {
                snapshot.frame.origin = targetOrigin
                snapshot.alpha = 0.25
            } completion: { _ in
                snapshot.removeFromSuperview()
            }
        }
    }

    private func handleCaretTap(atLineLocation lineLocation: Int) {
        let currentBlocks = MarkdownBlocks.parse(textView.text ?? "")
        guard let block = currentBlocks.first(where: { $0.rawRange.location == lineLocation && $0.isListItem }) else { return }
        if interactionMode.allowsTextEditing {
            lastEditableSelection = textView.selectedRange
        }
        view.endEditing(true)
        onDismissKeyboard?()
        if let target = block.linkTarget {
            onOpenLinkedTarget?(target, block.isExternalLink)
        } else {
            onCreateOrOpenSubNote?(block)
        }
    }

    private func reportSelection() {
        let sel = textView.selectedRange
        let selection: Range<Int>?
        if textView.isFirstResponder, textView.markedTextRange == nil, sel.location != NSNotFound {
            if interactionMode.allowsTextEditing {
                lastEditableSelection = sel
            }
            selection = sel.location..<(sel.location + sel.length)
        } else {
            selection = nil
        }
        if isConfiguringFromParent {
            DispatchQueue.main.async { [weak self] in
                self?.onSelectionChange?(selection)
            }
        } else {
            onSelectionChange?(selection)
        }
    }

    // MARK: - UITextViewDelegate

    func textViewDidBeginEditing(_ textView: UITextView) {
        if isConfiguringFromParent {
            DispatchQueue.main.async { [weak self] in
                self?.onFocusChange?(true)
            }
        } else {
            onFocusChange?(true)
        }
        reportSelection()
        refreshPresentationAndGutter()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        if isConfiguringFromParent {
            DispatchQueue.main.async { [weak self] in
                self?.onFocusChange?(false)
                self?.onSelectionChange?(nil)
            }
        } else {
            onFocusChange?(false)
            onSelectionChange?(nil)
        }
        refreshPresentationAndGutter()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard !isProgrammaticUpdate, textView.markedTextRange == nil else { return }
        let currentText = textView.text ?? ""
        // UITextView fires selection changes before textViewDidChange during edits.
        // Wait for textViewDidChange so selection is never normalized against a stale document.
        guard currentText == latestBody, presentation.isSynchronized(with: currentText) else { return }
        let normalized = presentation.normalizedSelection(textView.selectedRange)
        if normalized != textView.selectedRange {
            isProgrammaticUpdate = true
            textView.selectedRange = normalized
            isProgrammaticUpdate = false
        }
        reportSelection()
        refreshPresentationAndGutter()
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard !isProgrammaticUpdate, textView.markedTextRange == nil else { return true }
        guard interactionMode.allowsTextEditing else { return false }

        if isOutlineMode && text == "\t" {
            applyIndent(outdent: false)
            return false
        }

        if !isOutlineMode, (textView.text ?? "").isEmpty,
           let autoTitle = NoteMarkdown.autoTitleEditForEmptyDocument(replacing: range, with: text) {
            applyMarkdownEdit(autoTitle)
            return false
        }

        if text == "\n" {
            if range.length > 0,
               let edit = presentation.editForChange(in: range, replacementText: "\n", currentSelection: textView.selectedRange) {
                applyMarkdownEdit(edit)
                return false
            }
            // If the caret sits at the visual end of hidden closing syntax (links, bold, italic),
            // advance past it so Return never splits syntax onto the next line.
            let effectiveRange = range.length == 0
                ? presentation.document.returnRangeAdjustedForHiddenSuffix(range)
                : range
            if let edit = presentation.document.returnEdit(at: effectiveRange, preserveParagraphIndent: isOutlineMode) {
                applyMarkdownEdit(edit)
                return false
            }
            if effectiveRange != range {
                let edit = MarkdownEdit(
                    range: effectiveRange,
                    replacement: "\n",
                    selection: NSRange(location: effectiveRange.location + 1, length: 0)
                )
                applyMarkdownEdit(edit)
                return false
            }
        }
        if let edit = presentation.editForChange(in: range, replacementText: text, currentSelection: textView.selectedRange) {
            if edit.range.length == 0 && edit.replacement.isEmpty {
                if edit.selection != textView.selectedRange {
                    isProgrammaticUpdate = true
                    textView.selectedRange = edit.selection
                    isProgrammaticUpdate = false
                    reportSelection()
                    refreshPresentationAndGutter()
                }
                return false
            }
            applyMarkdownEdit(edit)
            return false
        }
        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !isProgrammaticUpdate else { return }
        let liveText = textView.text ?? ""
        if textView.markedTextRange != nil {
            placeholderLabel.isHidden = !liveText.isEmpty
            return
        }
        latestBody = liveText
        blocks = MarkdownBlocks.parse(liveText)
        isUpdatingFromLocalEdit = true
        onEdit?(liveText)
        isUpdatingFromLocalEdit = false
        refreshPresentationAndGutter()
        let normalized = presentation.normalizedSelection(textView.selectedRange)
        if normalized != textView.selectedRange {
            isProgrammaticUpdate = true
            textView.selectedRange = normalized
            isProgrammaticUpdate = false
            refreshPresentationAndGutter()
        }
        reportSelection()
        layoutAuxiliaryControls()
    }

    private func pinToTopIfUntouched() {
        guard !userDidScroll, !textView.isFirstResponder else { return }
        let topY = -textView.adjustedContentInset.top
        if abs(textView.contentOffset.y - topY) > 1 {
            textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: topY), animated: false)
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        userDidScroll = true
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        gutter.update(
            document: presentation.document,
            blocks: blocks,
            linkIcons: presentation.linkIcons,
            imageSpans: presentation.imageSpans,
            imageProvider: imageProvider,
            focusedListLine: (isOutlineMode || !interactionMode.allowsTextEditing) ? nil : currentFocusedListLine(),
            in: textView,
            isOutlineMode: isOutlineMode,
            isReadOnly: !interactionMode.allowsChecklistToggle
        )
        layoutTitleIconAndProperties()
        layoutEmbeddedWidgetViews()
        markerOverlay.setNeedsDisplay()
    }

    private func activateParsedLink(_ parsed: MarkdownPresentation.ParsedLink) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastLinkActivationTime > 0.25 else { return }
        lastLinkActivationTime = now
        if interactionMode.allowsTextEditing {
            lastEditableSelection = textView.selectedRange
        }
        view.endEditing(true)
        onDismissKeyboard?()
        switch parsed {
        case .noteOrExternal(_, let target, let isExternal):
            onOpenLinkedTarget?(target, isExternal)
        case .tag(let tag):
            onOpenTag?(tag)
        }
    }

    #if targetEnvironment(macCatalyst)
    private func hitTestLinkURL(at pointInTextView: CGPoint) -> URL? {
        guard !isOutlineMode, textView.textStorage.length > 0 else { return nil }
        for overlay in textView.interactiveOverlayViews where !overlay.isHidden && overlay.superview != nil {
            let point = textView.convert(pointInTextView, to: overlay)
            if overlay.bounds.contains(point) {
                return nil
            }
        }
        let pointInGutter = textView.convert(pointInTextView, to: gutter)
        if gutter.point(inside: pointInGutter, with: nil) {
            return nil
        }

        let inset = textView.textContainerInset
        let containerPoint = CGPoint(x: pointInTextView.x - inset.left, y: pointInTextView.y - inset.top)
        guard containerPoint.x >= 0, containerPoint.y >= 0 else { return nil }

        let layout = textView.layoutManager
        let container = textView.textContainer
        layout.ensureLayout(for: container)
        let glyphCount = layout.numberOfGlyphs
        guard glyphCount > 0 else { return nil }

        var fraction: CGFloat = 0
        let glyphIndex = layout.glyphIndex(for: containerPoint, in: container, fractionOfDistanceThroughGlyph: &fraction)
        guard glyphIndex < glyphCount else { return nil }

        let glyphRect = layout.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: container)
        guard glyphRect.insetBy(dx: -3, dy: -3).contains(containerPoint) else { return nil }

        let charIndex = layout.characterIndexForGlyph(at: glyphIndex)
        guard charIndex >= 0, charIndex < textView.textStorage.length else { return nil }

        if let url = textView.textStorage.attribute(.link, at: charIndex, effectiveRange: nil) as? URL {
            return url
        }
        if let link = presentation.linkSpans.first(where: { $0.fullRange.location == charIndex }),
           let url = MarkdownPresentation.makeLinkURL(sourcePath: path, target: link.target, isExternal: link.isExternal) {
            return url
        }
        return nil
    }

    @objc private func handleMacLinkClick(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        let point = gesture.location(in: textView)
        guard let url = hitTestLinkURL(at: point),
              let parsed = MarkdownPresentation.parseURL(url) else { return }
        activateParsedLink(parsed)
    }
    #endif

    func textView(
        _ textView: UITextView,
        primaryActionFor textItem: UITextItem,
        defaultAction: UIAction
    ) -> UIAction? {
        if isOutlineMode {
            return nil
        }
        guard case .link(let url) = textItem.content,
              let parsed = MarkdownPresentation.parseURL(url) else {
            return defaultAction
        }
        return UIAction { [weak self] _ in
            self?.activateParsedLink(parsed)
        }
    }

    // MARK: - Gutter Drag-and-Drop List Reordering

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        #if targetEnvironment(macCatalyst)
        if gestureRecognizer === macLinkTapGesture {
            return hitTestLinkURL(at: gestureRecognizer.location(in: textView)) != nil
        }
        #endif
        guard gestureRecognizer === dragGesture else { return true }
        guard interactionMode.allowsReordering else { return false }
        let point = gestureRecognizer.location(in: gutter)
        return gutter.hitTestListGutter(at: point) != nil
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        #if targetEnvironment(macCatalyst)
        if gestureRecognizer === macLinkTapGesture || otherGestureRecognizer === macLinkTapGesture {
            return true
        }
        #endif
        return false
    }

    @objc private func handleGutterDrag(_ gesture: UILongPressGestureRecognizer) {
        let pointInGutter = gesture.location(in: gutter)

        switch gesture.state {
        case .began:
            guard let hit = gutter.hitTestListGutter(at: pointInGutter) else { return }
            let subtree = MarkdownBlocks.subtreeRange(at: hit.blockIndex, in: blocks)
            let extraCount = max(0, subtree.count - 1)
            let pillText = extraCount > 0 ? "\(hit.displayText) (+\(extraCount))" : hit.displayText

            view.endEditing(true)
            impactHaptic.impactOccurred()
            activeDrag = ActiveDrag(
                sourceBlockIndex: hit.blockIndex,
                subtreeRange: subtree,
                label: pillText,
                targetBlockIndex: nil
            )
            showDragPreview(label: pillText, atY: pointInGutter.y)
            updateDragTarget(atY: pointInGutter.y)

        case .changed:
            guard activeDrag != nil else { return }
            updateDragPreview(atY: pointInGutter.y)
            updateDragTarget(atY: pointInGutter.y)

        case .ended:
            defer { cleanupDrag() }
            guard let drag = activeDrag,
                  let targetBlockIndex = drag.targetBlockIndex,
                  targetBlockIndex != drag.sourceBlockIndex else { return }
            guard let updated = MarkdownBlocks.moveSubtree(
                from: drag.sourceBlockIndex,
                to: targetBlockIndex,
                in: latestBody
            ) else { return }
            selectionHaptic.selectionChanged()
            latestBody = updated
            isUpdatingFromLocalEdit = true
            onEdit?(updated)
            isUpdatingFromLocalEdit = false
            syncTextIfNeeded(force: true)

        case .cancelled, .failed:
            cleanupDrag()

        default:
            break
        }
    }

    private func showDragPreview(label: String, atY y: CGFloat) {
        dragPreviewView?.removeFromSuperview()
        let pill = UILabel()
        pill.text = "  \(label)  "
        pill.font = UIFont.preferredFont(forTextStyle: .callout)
        pill.textColor = .label
        pill.backgroundColor = .secondarySystemBackground
        pill.layer.cornerRadius = 10
        pill.layer.masksToBounds = true
        pill.layer.borderWidth = 1
        pill.layer.borderColor = UIColor.spitiAccent.withAlphaComponent(0.55).cgColor
        pill.sizeToFit()
        let width = min(view.bounds.width - 48, max(120, pill.bounds.width + 16))
        pill.frame = CGRect(x: 24, y: y - 20, width: width, height: 38)
        pill.alpha = 0.96
        view.addSubview(pill)
        dragPreviewView = pill
    }

    private func updateDragPreview(atY y: CGFloat) {
        guard let pill = dragPreviewView else { return }
        pill.center.y = max(44, min(view.bounds.height - 44, y))
    }

    private func updateDragTarget(atY y: CGFloat) {
        guard var drag = activeDrag else { return }
        let hits = gutter.visibleListHits
        guard !hits.isEmpty else { return }
        if let closest = hits.min(by: { abs($0.lineRect.midY - y) < abs($1.lineRect.midY - y) }) {
            drag.targetBlockIndex = closest.blockIndex
            activeDrag = drag
            let indicatorY = closest.blockIndex > drag.sourceBlockIndex ? closest.lineRect.maxY : closest.lineRect.minY
            gutter.showDropIndicator(atY: indicatorY, leadingX: 20)
        }
    }

    private func cleanupDrag() {
        activeDrag = nil
        dragPreviewView?.removeFromSuperview()
        dragPreviewView = nil
        gutter.hideDropIndicator()
    }
}
