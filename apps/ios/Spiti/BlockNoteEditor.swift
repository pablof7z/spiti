import SwiftUI
import UIKit

enum BlockNoteEditorMode: Equatable {
    case standard
    case outline
}

struct BlockNoteEditor: UIViewControllerRepresentable {
    let path: String
    let body: String
    var mode: BlockNoteEditorMode = .standard
    let autoFocus: Bool
    let focusTitleTrigger: Int
    let assetRevisionTick: Int
    let pendingInsertToken: Int
    let pendingInsertText: String?
    let liveMarkers: [LiveCollaboratorMarker]
    let liveHighlights: [AuthoredRange]
    let localCollaboratorColor: UIColor
    let directoryCards: [WorkspaceEntrySummary]
    let linkIcons: [String: String]
    var workspaceRevisionTick: Int = 0
    let imageProvider: (String) -> UIImage?
    var widgetEntriesProvider: ((EmbeddedWidgetBlock, Bool) -> [WorkspaceEntrySummary])? = nil
    let onEdit: (String) -> Void
    let onCreateOrOpenSubNote: (MarkdownBlock) -> Void
    let onOpenLinkedTarget: (String, Bool) -> Void
    let onOpenTag: (String) -> Void
    var onOpenTodoLink: ((TodoViewLaunch) -> Void)? = nil
    var onOpenWidgetEntry: ((String) -> Void)? = nil
    let onTapImage: (String, String) -> Void
    let onInsertPhoto: () -> Void
    let onOpenDirectoryCard: (String) -> Void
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
    private let keyboard = MarkdownKeyboard()
    private let placeholderLabel = UILabel()
    private var placeholderLeadingConstraint: NSLayoutConstraint?
    private let impactHaptic = UIImpactFeedbackGenerator(style: .medium)
    private let selectionHaptic = UISelectionFeedbackGenerator()

    private var footerHostingController: UIHostingController<DirectoryCardsFooterView>?
    private var widgetHostingControllers: [Int: UIHostingController<EmbeddedWidgetCardView>] = [:]
    private var measuredWidgetHeights: [Int: CGFloat] = [:]
    private var lastWidgetMeasureWidth: CGFloat = 0
    private var lastContentSizeCategory: UIContentSizeCategory?
    private var directoryCards: [WorkspaceEntrySummary] = []
    private var linkIcons: [String: String] = [:]
    private var workspaceRevisionTick = 0

    private var dragGesture: UILongPressGestureRecognizer!
    private var activeDrag: ActiveDrag?
    private var dragPreviewView: UIView?

    private var path: String = WorkspacePath.rootReadme
    private var latestBody: String = ""
    private var mode: BlockNoteEditorMode = .standard
    private var blocks: [MarkdownBlock] = []
    private var autoFocus = false
    private var didAutoFocus = false
    private var lastFocusTitleTrigger = 0
    private var lastInsertToken = 0
    private var assetRevisionTick = 0
    private var liveMarkers: [LiveCollaboratorMarker] = []
    private var liveHighlights: [AuthoredRange] = []
    private var isProgrammaticUpdate = false
    private var isUpdatingFromLocalEdit = false

    private var imageProvider: ((String) -> UIImage?)?
    private var widgetEntriesProvider: ((EmbeddedWidgetBlock, Bool) -> [WorkspaceEntrySummary])?
    private var onEdit: ((String) -> Void)?
    private var onCreateOrOpenSubNote: ((MarkdownBlock) -> Void)?
    private var onOpenLinkedTarget: ((String, Bool) -> Void)?
    private var onOpenTag: ((String) -> Void)?
    private var onOpenTodoLink: ((TodoViewLaunch) -> Void)?
    private var onOpenWidgetEntry: ((String) -> Void)?
    private var onTapImage: ((String, String) -> Void)?
    private var onInsertPhoto: (() -> Void)?
    private var onOpenDirectoryCard: ((String) -> Void)?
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
        textView.isEditable = true
        textView.isSelectable = true
        textView.layoutManager.delegate = presentation
        textView.delegate = self
        textView.inputAccessoryView = keyboard
        textView.accessibilityLabel = "Note text"
        textView.accessibilityIdentifier = "Note text"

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
        view.addSubview(placeholderLabel)
        view.addSubview(markerOverlay)
        view.addSubview(gutter)

        let leadingPlaceholder = placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: 20)
        placeholderLeadingConstraint = leadingPlaceholder

        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.topAnchor.constraint(equalTo: view.topAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            markerOverlay.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            markerOverlay.trailingAnchor.constraint(equalTo: textView.trailingAnchor),
            markerOverlay.topAnchor.constraint(equalTo: textView.topAnchor),
            markerOverlay.bottomAnchor.constraint(equalTo: textView.bottomAnchor),

            gutter.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            gutter.trailingAnchor.constraint(equalTo: textView.trailingAnchor),
            gutter.topAnchor.constraint(equalTo: textView.topAnchor),
            gutter.bottomAnchor.constraint(equalTo: textView.bottomAnchor),

            leadingPlaceholder,
            placeholderLabel.topAnchor.constraint(equalTo: textView.safeAreaLayoutGuide.topAnchor, constant: 14),
        ])

        dragGesture = UILongPressGestureRecognizer(target: self, action: #selector(handleGutterDrag(_:)))
        dragGesture.minimumPressDuration = 0.28
        dragGesture.delegate = self
        dragGesture.cancelsTouchesInView = true
        textView.addGestureRecognizer(dragGesture)

        wireKeyboardActions()
        let handleTraitChange: () -> Void = { [weak self] in
            guard let self, self.viewIfLoaded?.window != nil else { return }
            self.refreshPresentationAndGutter()
            self.layoutDirectoryCardsFooter()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.viewIfLoaded?.window != nil else { return }
                self.refreshPresentationAndGutter()
                self.layoutDirectoryCardsFooter()
            }
        }
        textView.registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) { (_: UITextView, _) in
            handleTraitChange()
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) { (_: Self, _) in
            handleTraitChange()
        }

        syncTextIfNeeded(force: true)
        updateDirectoryCardsFooter()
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
        let categoryChanged = lastContentSizeCategory != textView.traitCollection.preferredContentSizeCategory
        if insetChanged || widgetWidthChanged || categoryChanged {
            if insetChanged {
                var inset = textView.textContainerInset
                inset.left = horizontalInset
                inset.right = horizontalInset
                textView.textContainerInset = inset
                placeholderLeadingConstraint?.constant = horizontalInset
            }
            refreshPresentationAndGutter()
        } else {
            gutter.update(
                document: presentation.document,
                blocks: blocks,
                linkIcons: presentation.linkIcons,
                todoLinkIcons: presentation.todoLinkIcons,
                imageSpans: presentation.imageSpans,
                imageProvider: imageProvider,
                focusedListLine: isOutlineMode ? nil : currentFocusedListLine(),
                in: textView,
                isOutlineMode: isOutlineMode
            )
            layoutEmbeddedWidgetViews()
            markerOverlay.setNeedsDisplay()
        }
        layoutDirectoryCardsFooter()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if lastContentSizeCategory != textView.traitCollection.preferredContentSizeCategory {
            refreshPresentationAndGutter()
            layoutDirectoryCardsFooter()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if autoFocus && !didAutoFocus {
            didAutoFocus = true
            let endOffset = (textView.text as NSString?)?.length ?? 0
            textView.selectedRange = NSRange(location: endOffset, length: 0)
            textView.becomeFirstResponder()
        }
    }

    func configure(from parent: BlockNoteEditor) {
        let pathChanged = self.path != parent.path
        let modeChanged = self.mode != parent.mode
        let bodyChanged = self.latestBody != parent.body
        let assetChanged = self.assetRevisionTick != parent.assetRevisionTick
        let cardsChanged = self.directoryCards != parent.directoryCards
        let linksChanged = self.linkIcons != parent.linkIcons
        let workspaceChanged = self.workspaceRevisionTick != parent.workspaceRevisionTick

        self.path = parent.path
        self.mode = parent.mode
        self.latestBody = parent.body
        self.autoFocus = parent.autoFocus
        self.assetRevisionTick = parent.assetRevisionTick
        self.workspaceRevisionTick = parent.workspaceRevisionTick
        self.liveMarkers = parent.liveMarkers
        self.liveHighlights = parent.liveHighlights
        self.directoryCards = parent.directoryCards
        self.linkIcons = parent.linkIcons
        self.imageProvider = parent.imageProvider
        self.widgetEntriesProvider = parent.widgetEntriesProvider
        self.onEdit = parent.onEdit
        self.onCreateOrOpenSubNote = parent.onCreateOrOpenSubNote
        self.onOpenLinkedTarget = parent.onOpenLinkedTarget
        self.onOpenTag = parent.onOpenTag
        self.onOpenTodoLink = parent.onOpenTodoLink
        self.onOpenWidgetEntry = parent.onOpenWidgetEntry
        self.onTapImage = parent.onTapImage
        self.onInsertPhoto = parent.onInsertPhoto
        self.onOpenDirectoryCard = parent.onOpenDirectoryCard
        self.onFocusChange = parent.onFocusChange
        self.onSelectionChange = parent.onSelectionChange

        if pathChanged {
            self.didAutoFocus = false
        }

        if isViewLoaded {
            textView.tintColor = parent.localCollaboratorColor
            textView.isOutlineMode = isOutlineMode
            keyboard.setOutlineMode(isOutlineMode)
            textView.accessibilityLabel = isOutlineMode ? "Outline editor" : "Note text"
            textView.accessibilityIdentifier = isOutlineMode ? "outline-editor" : "Note text"

            // When a deferred `+` draft saves to its sluggified path, the body is already identical:
            // avoid resetting textView/selection so typing continues uninterrupted without losing keystrokes.
            let isSeamlessDraftPromotion = pathChanged && !modeChanged && !bodyChanged && (textView.text ?? "") == parent.body
            if modeChanged {
                view.endEditing(true)
            }
            if (pathChanged || modeChanged || bodyChanged) && !isSeamlessDraftPromotion {
                if !isUpdatingFromLocalEdit || modeChanged {
                    syncTextIfNeeded(force: pathChanged || modeChanged)
                }
            } else if assetChanged || linksChanged || workspaceChanged || isSeamlessDraftPromotion {
                refreshPresentationAndGutter()
            }

            if isOutlineMode {
                markerOverlay.update(markers: [], highlights: [])
            } else {
                markerOverlay.update(markers: liveMarkers, highlights: liveHighlights)
            }

            if cardsChanged || pathChanged || modeChanged {
                updateDirectoryCardsFooter()
            } else {
                layoutDirectoryCardsFooter()
            }

            if lastInsertToken != parent.pendingInsertToken {
                lastInsertToken = parent.pendingInsertToken
                if let snippet = parent.pendingInsertText, !snippet.isEmpty {
                    insertSnippetAtCursor(snippet)
                }
            }

            if lastFocusTitleTrigger != parent.focusTitleTrigger {
                lastFocusTitleTrigger = parent.focusTitleTrigger
                let titleRange = presentation.document.titleSelectionRange()
                textView.becomeFirstResponder()
                textView.selectedRange = titleRange
            }
        }
    }

    // MARK: - Embedded Markdown Widgets (Inline Hosted SwiftUI Cards)

    private func currentFocusedSelection() -> NSRange? {
        guard textView.isFirstResponder else { return nil }
        let sel = textView.selectedRange
        return sel.location == NSNotFound ? nil : sel
    }

    private func beginEditingWidget(_ block: EmbeddedWidgetBlock) {
        let nsLen = (textView.text as NSString?)?.length ?? 0
        guard block.fullRange.location <= nsLen else { return }
        let targetLoc = min(nsLen, block.fullRange.location + min(3, max(0, block.fullRange.length)))
        isProgrammaticUpdate = true
        textView.selectedRange = NSRange(location: targetLoc, length: 0)
        isProgrammaticUpdate = false
        textView.becomeFirstResponder()
        refreshPresentationAndGutter()
        layoutDirectoryCardsFooter()
    }

    private func updateEmbeddedWidgetControllers() -> [Int: CGFloat] {
        guard isViewLoaded else { return [:] }
        if isOutlineMode {
            removeAllEmbeddedWidgets()
            return [:]
        }
        let text = textView.text ?? ""
        let allWidgets = EmbeddedWidgetParser.parse(text)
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
            let entries = widgetEntriesProvider?(block, hasPinned) ?? []
            let cardView = EmbeddedWidgetCardView(
                block: block,
                entries: entries,
                onSelectEntry: { [weak self] targetPath in
                    self?.view.endEditing(true)
                    self?.onOpenWidgetEntry?(targetPath)
                },
                onEditSource: { [weak self] in
                    self?.beginEditingWidget(block)
                }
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

    // MARK: - Directory File Cards Footer (Single Scroll Surface under README.md)

    private func updateDirectoryCardsFooter() {
        guard isViewLoaded else { return }
        if isOutlineMode || directoryCards.isEmpty {
            if let hosting = footerHostingController {
                hosting.willMove(toParent: nil)
                hosting.view.removeFromSuperview()
                hosting.removeFromParent()
                footerHostingController = nil
            }
            layoutDirectoryCardsFooter()
            return
        }

        let footerView = DirectoryCardsFooterView(cards: directoryCards) { [weak self] targetPath in
            self?.view.endEditing(true)
            self?.onOpenDirectoryCard?(targetPath)
        }

        if let hosting = footerHostingController {
            hosting.rootView = footerView
        } else {
            let hosting = UIHostingController(rootView: footerView)
            hosting.view.backgroundColor = .clear
            hosting.view.isOpaque = false
            hosting.safeAreaRegions = []
            addChild(hosting)
            textView.addSubview(hosting.view)
            hosting.didMove(toParent: self)
            footerHostingController = hosting
        }
        layoutDirectoryCardsFooter()
    }

    private func layoutDirectoryCardsFooter() {
        guard isViewLoaded else { return }
        let width = textView.bounds.width
        guard width > 0 else { return }

        textView.layoutManager.ensureLayout(for: textView.textContainer)
        let used = textView.layoutManager.usedRect(for: textView.textContainer)
        let usedBottomY = used.maxY + textView.textContainerInset.top
        var textBottomY = max(usedBottomY, 88)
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

        let extraTail = max(0, textBottomY - usedBottomY)

        guard let hosting = footerHostingController, !directoryCards.isEmpty else {
            let desiredBottomInset = max(200, extraTail + 140)
            if abs(textView.textContainerInset.bottom - desiredBottomInset) > 1 {
                textView.textContainerInset.bottom = desiredBottomInset
            }
            return
        }

        let horizontalInset = responsiveHorizontalInset(for: width)
        let extraInset = max(0, horizontalInset - 20)
        let footerWidth = max(200, width - extraInset * 2)
        let footerTopY = textBottomY + 28

        let fitting = hosting.sizeThatFits(in: CGSize(width: footerWidth, height: .greatestFiniteMagnitude))
        let footerHeight = max(60, ceil(fitting.height))
        let targetFrame = CGRect(x: extraInset, y: footerTopY, width: footerWidth, height: footerHeight)
        if hosting.view.frame != targetFrame {
            hosting.view.frame = targetFrame
        }
        let desiredBottomInset = extraTail + footerHeight + 120
        if abs(textView.textContainerInset.bottom - desiredBottomInset) > 1 {
            textView.textContainerInset.bottom = desiredBottomInset
        }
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
        layoutDirectoryCardsFooter()
    }

    private func refreshPresentationAndGutter() {
        lastContentSizeCategory = textView.traitCollection.preferredContentSizeCategory
        let titleFont = UIFont.preferredFont(forTextStyle: .title1, compatibleWith: textView.traitCollection)
        let desc = titleFont.fontDescriptor.withSymbolicTraits(.traitBold) ?? titleFont.fontDescriptor
        placeholderLabel.font = UIFont(descriptor: desc, size: titleFont.pointSize)
        placeholderLabel.isHidden = !(textView.text ?? "").isEmpty

        measuredWidgetHeights = updateEmbeddedWidgetControllers()
        let focusedSel = isOutlineMode ? nil : currentFocusedSelection()
        let focusedLine = isOutlineMode ? nil : currentFocusedListLine()
        presentation.update(
            textView,
            sourcePath: path,
            focusedListLine: focusedLine,
            iconsByPath: linkIcons,
            assetTick: assetRevisionTick,
            imageProvider: imageProvider,
            isOutlineMode: isOutlineMode,
            focusedSelection: focusedSel,
            widgetHeights: measuredWidgetHeights
        )
        let verifiedFocusedLine = isOutlineMode ? nil : currentFocusedListLine()
        if verifiedFocusedLine != focusedLine {
            presentation.update(
                textView,
                sourcePath: path,
                focusedListLine: verifiedFocusedLine,
                iconsByPath: linkIcons,
                assetTick: assetRevisionTick,
                imageProvider: imageProvider,
                isOutlineMode: isOutlineMode,
                focusedSelection: focusedSel,
                widgetHeights: measuredWidgetHeights
            )
        }
        gutter.update(
            document: presentation.document,
            blocks: blocks,
            linkIcons: presentation.linkIcons,
            todoLinkIcons: presentation.todoLinkIcons,
            imageSpans: presentation.imageSpans,
            imageProvider: imageProvider,
            focusedListLine: verifiedFocusedLine,
            in: textView,
            isOutlineMode: isOutlineMode
        )
        layoutEmbeddedWidgetViews()
        markerOverlay.setNeedsDisplay()
        keyboard.updateActiveFormats(presentation.document.activeFormats(at: textView.selectedRange))
    }

    private func wireKeyboardActions() {
        textView.boldCommand = { [weak self] in self?.applyBold() }
        textView.bulletCommand = { [weak self] in self?.toggleListKind(.bullet) }
        textView.checklistCommand = { [weak self] in self?.toggleListKind(.checklist(false)) }
        textView.indentCommand = { [weak self] in self?.applyIndent(outdent: false) }
        textView.outdentCommand = { [weak self] in self?.applyIndent(outdent: true) }

        keyboard.onBold = { [weak self] in self?.applyBold() }
        keyboard.onBullet = { [weak self] in self?.toggleListKind(.bullet) }
        keyboard.onChecklist = { [weak self] in self?.toggleListKind(.checklist(false)) }
        keyboard.onOutdent = { [weak self] in self?.applyIndent(outdent: true) }
        keyboard.onIndent = { [weak self] in self?.applyIndent(outdent: false) }
        keyboard.onInsertPhoto = { [weak self] in self?.onInsertPhoto?() }
        keyboard.onDismissKeyboard = { [weak self] in self?.view.endEditing(true) }
    }

    private func insertSnippetAtCursor(_ snippet: String) {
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
        view.endEditing(true)
        if let target = block.linkTarget {
            onOpenLinkedTarget?(target, block.isExternalLink)
        } else {
            onCreateOrOpenSubNote?(block)
        }
    }

    private func reportSelection() {
        let sel = textView.selectedRange
        guard textView.isFirstResponder, textView.markedTextRange == nil, sel.location != NSNotFound else {
            onSelectionChange?(nil)
            return
        }
        onSelectionChange?(sel.location..<(sel.location + sel.length))
    }

    // MARK: - UITextViewDelegate

    func textViewDidBeginEditing(_ textView: UITextView) {
        onFocusChange?(true)
        reportSelection()
        refreshPresentationAndGutter()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        onFocusChange?(false)
        onSelectionChange?(nil)
        refreshPresentationAndGutter()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard !isProgrammaticUpdate, textView.markedTextRange == nil else { return }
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

        if isOutlineMode && text == "\t" {
            applyIndent(outdent: false)
            return false
        }

        if text == "\n" {
            // If the caret sits at the visual end of a Markdown link (`[label](target)`),
            // advance past the hidden `](target)` suffix so Return never splits link syntax onto the next line.
            var effectiveRange = range
            if range.length == 0,
               let link = presentation.linkSpans.first(where: {
                   range.location >= NSMaxRange($0.labelRange) && range.location < NSMaxRange($0.fullRange)
               }) {
                effectiveRange = NSRange(location: NSMaxRange(link.fullRange), length: 0)
            }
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
        if text.isEmpty && range.length == 1 && textView.selectedRange.length == 0,
           let edit = presentation.document.backspaceEdit(at: textView.selectedRange) {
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
        reportSelection()
        refreshPresentationAndGutter()
        layoutDirectoryCardsFooter()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        gutter.update(
            document: presentation.document,
            blocks: blocks,
            linkIcons: presentation.linkIcons,
            todoLinkIcons: presentation.todoLinkIcons,
            imageSpans: presentation.imageSpans,
            imageProvider: imageProvider,
            focusedListLine: isOutlineMode ? nil : currentFocusedListLine(),
            in: textView,
            isOutlineMode: isOutlineMode
        )
        layoutEmbeddedWidgetViews()
        markerOverlay.setNeedsDisplay()
    }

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
            self?.view.endEditing(true)
            switch parsed {
            case .noteOrExternal(_, let target, let isExternal):
                self?.onOpenLinkedTarget?(target, isExternal)
            case .tag(let tag):
                self?.onOpenTag?(tag)
            case .todo(let launch):
                self?.onOpenTodoLink?(launch)
            }
        }
    }

    // MARK: - Gutter Drag-and-Drop List Reordering

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === dragGesture else { return true }
        let point = gestureRecognizer.location(in: gutter)
        return gutter.hitTestListGutter(at: point) != nil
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

private struct DirectoryCardsFooterView: View {
    let cards: [WorkspaceEntrySummary]
    let onSelect: (String) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
                .padding(.bottom, 4)

            VStack(spacing: 10) {
                ForEach(cards) { card in
                    Button {
                        onSelect(card.path)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            if typeSize.isAccessibilitySize {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(card.icon.map { "\($0) \(card.title)" } ?? card.title)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if card.updatedAt > .distantPast {
                                        Text(WorkspaceEntryRow.relativeTimestamp(for: card.updatedAt))
                                            .font(.caption)
                                            .foregroundStyle(HighContrastTint.secondaryText)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            } else {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(card.icon.map { "\($0) \(card.title)" } ?? card.title)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 8)
                                    if card.updatedAt > .distantPast {
                                        Text(WorkspaceEntryRow.relativeTimestamp(for: card.updatedAt))
                                            .font(.caption)
                                            .foregroundStyle(HighContrastTint.secondaryText)
                                            .fixedSize(horizontal: true, vertical: true)
                                    }
                                }
                            }
                            if let preview = card.preview {
                                Text(preview)
                                    .font(.subheadline)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                    .lineLimit(typeSize >= .xLarge ? nil : 3)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if card.dueDate != nil || !card.tags.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    if let due = card.dueLabel() {
                                        HStack(spacing: 4) {
                                            Image(systemName: due.isOverdue ? "exclamationmark.circle.fill" : "calendar")
                                            Text(due.text)
                                        }
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(due.isOverdue ? HighContrastTint.overdueText : (due.isToday ? HighContrastTint.todayText : HighContrastTint.linkText))
                                        .fixedSize(horizontal: false, vertical: true)
                                    }
                                    if !card.tags.isEmpty {
                                        Text(card.tags.prefix(3).map { "#\($0)" }.joined(separator: " "))
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(Color(MarkdownPresentation.hashtagColor))
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(.secondarySystemBackground))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color(.separator).opacity(0.45), lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("directory-card-\(card.path)")
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }
}
