import SwiftUI
import UIKit

struct BlockNoteEditor: UIViewControllerRepresentable {
    let path: String
    let body: String
    let autoFocus: Bool
    let focusTitleTrigger: Int
    let onEdit: (String) -> Void
    let onCreateOrOpenSubNote: (MarkdownBlock) -> Void
    let onOpenLinkedTarget: (String, Bool) -> Void
    let onFocusChange: (Bool) -> Void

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
    private let gutter = MarkdownGutter()
    private let keyboard = MarkdownKeyboard()
    private let placeholderLabel = UILabel()
    private let impactHaptic = UIImpactFeedbackGenerator(style: .medium)
    private let selectionHaptic = UISelectionFeedbackGenerator()

    private var dragGesture: UILongPressGestureRecognizer!
    private var activeDrag: ActiveDrag?
    private var dragPreviewView: UIView?

    private var path: String = WorkspacePath.rootReadme
    private var latestBody: String = ""
    private var blocks: [MarkdownBlock] = []
    private var autoFocus = false
    private var didAutoFocus = false
    private var lastFocusTitleTrigger = 0
    private var isProgrammaticUpdate = false
    private var isUpdatingFromLocalEdit = false

    private var onEdit: ((String) -> Void)?
    private var onCreateOrOpenSubNote: ((MarkdownBlock) -> Void)?
    private var onOpenLinkedTarget: ((String, Bool) -> Void)?
    private var onFocusChange: ((Bool) -> Void)?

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

        gutter.translatesAutoresizingMaskIntoConstraints = false
        gutter.onToggleChecklist = { [weak self] markerLocation in
            self?.toggleChecklist(atMarkerLocation: markerLocation)
        }
        gutter.onTapFocusedCaret = { [weak self] lineLocation in
            self?.handleCaretTap(atLineLocation: lineLocation)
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
        view.addSubview(gutter)

        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.topAnchor.constraint(equalTo: view.topAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            gutter.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            gutter.trailingAnchor.constraint(equalTo: textView.trailingAnchor),
            gutter.topAnchor.constraint(equalTo: textView.topAnchor),
            gutter.bottomAnchor.constraint(equalTo: textView.bottomAnchor),

            placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: 20),
            placeholderLabel.topAnchor.constraint(equalTo: textView.safeAreaLayoutGuide.topAnchor, constant: 14),
        ])

        dragGesture = UILongPressGestureRecognizer(target: self, action: #selector(handleGutterDrag(_:)))
        dragGesture.minimumPressDuration = 0.28
        dragGesture.delegate = self
        dragGesture.cancelsTouchesInView = true
        textView.addGestureRecognizer(dragGesture)

        wireKeyboardActions()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.refreshPresentationAndGutter()
        }

        syncTextIfNeeded(force: true)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        gutter.update(document: presentation.document, blocks: blocks, focusedListLine: currentFocusedListLine(), in: textView)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if autoFocus && !didAutoFocus && latestBody.isEmpty {
            didAutoFocus = true
            textView.becomeFirstResponder()
        }
    }

    func configure(from parent: BlockNoteEditor) {
        let pathChanged = self.path != parent.path
        let bodyChanged = self.latestBody != parent.body

        self.path = parent.path
        self.latestBody = parent.body
        self.autoFocus = parent.autoFocus
        self.onEdit = parent.onEdit
        self.onCreateOrOpenSubNote = parent.onCreateOrOpenSubNote
        self.onOpenLinkedTarget = parent.onOpenLinkedTarget
        self.onFocusChange = parent.onFocusChange

        if pathChanged {
            self.didAutoFocus = false
        }

        if isViewLoaded && (pathChanged || bodyChanged) {
            if !isUpdatingFromLocalEdit {
                syncTextIfNeeded(force: pathChanged)
            }
        }

        if lastFocusTitleTrigger != parent.focusTitleTrigger {
            lastFocusTitleTrigger = parent.focusTitleTrigger
            if isViewLoaded {
                let titleRange = presentation.document.titleSelectionRange()
                textView.becomeFirstResponder()
                textView.selectedRange = titleRange
            }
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
            isProgrammaticUpdate = true
            textView.text = latestBody
            let maxLen = (latestBody as NSString).length
            let clampedLoc = max(0, min(previousSelection.location, maxLen))
            let clampedLen = max(0, min(previousSelection.length, maxLen - clampedLoc))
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
    }

    private func refreshPresentationAndGutter() {
        let titleFont = UIFont.preferredFont(forTextStyle: .title1, compatibleWith: traitCollection)
        let desc = titleFont.fontDescriptor.withSymbolicTraits(.traitBold) ?? titleFont.fontDescriptor
        placeholderLabel.font = UIFont(descriptor: desc, size: titleFont.pointSize)
        placeholderLabel.isHidden = !(textView.text ?? "").isEmpty

        let focusedLine = currentFocusedListLine()
        presentation.update(textView, sourcePath: path, focusedListLine: focusedLine)
        // Re-evaluate once presentation.document is up-to-date.
        let verifiedFocusedLine = currentFocusedListLine()
        if verifiedFocusedLine != focusedLine {
            presentation.update(textView, sourcePath: path, focusedListLine: verifiedFocusedLine)
        }
        gutter.update(document: presentation.document, blocks: blocks, focusedListLine: verifiedFocusedLine, in: textView)
        keyboard.updateActiveFormats(presentation.document.activeFormats(at: textView.selectedRange))
    }

    private func wireKeyboardActions() {
        textView.boldCommand = { [weak self] in self?.applyBold() }
        textView.bulletCommand = { [weak self] in self?.toggleListKind(.bullet) }
        textView.checklistCommand = { [weak self] in self?.toggleListKind(.checklist(false)) }

        keyboard.onBold = { [weak self] in self?.applyBold() }
        keyboard.onBullet = { [weak self] in self?.toggleListKind(.bullet) }
        keyboard.onChecklist = { [weak self] in self?.toggleListKind(.checklist(false)) }
        keyboard.onDismissKeyboard = { [weak self] in self?.view.endEditing(true) }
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

    private func toggleChecklist(atMarkerLocation markerLocation: Int) {
        guard let edit = presentation.document.checklistEdit(marker: markerLocation, selection: textView.selectedRange) else { return }
        applyMarkdownEdit(edit)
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

    // MARK: - UITextViewDelegate

    func textViewDidBeginEditing(_ textView: UITextView) {
        onFocusChange?(true)
        refreshPresentationAndGutter()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        onFocusChange?(false)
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
        refreshPresentationAndGutter()
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard !isProgrammaticUpdate, textView.markedTextRange == nil else { return true }

        if text == "\n", let edit = presentation.document.returnEdit(at: range) {
            applyMarkdownEdit(edit)
            return false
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
        refreshPresentationAndGutter()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        gutter.update(document: presentation.document, blocks: blocks, focusedListLine: currentFocusedListLine(), in: textView)
    }

    func textView(
        _ textView: UITextView,
        primaryActionFor textItem: UITextItem,
        defaultAction: UIAction
    ) -> UIAction? {
        guard case .link(let url) = textItem.content,
              let parsed = MarkdownPresentation.parseLinkURL(url) else {
            return defaultAction
        }
        return UIAction { [weak self] _ in
            self?.view.endEditing(true)
            self?.onOpenLinkedTarget?(parsed.target, parsed.isExternal)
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
        pill.text = "  • \(label.isEmpty ? "List item" : label)  "
        pill.font = UIFont.preferredFont(forTextStyle: .body)
        pill.textColor = .label
        pill.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.95)
        pill.layer.cornerRadius = 10
        pill.layer.masksToBounds = true
        pill.layer.borderWidth = 0.5
        pill.layer.borderColor = UIColor.separator.cgColor
        pill.sizeToFit()
        let width = min(view.bounds.width - 40, max(120, pill.bounds.width + 12))
        let height = max(36, pill.bounds.height + 12)
        pill.frame = CGRect(x: 20, y: y - height / 2, width: width, height: height)
        pill.alpha = 0.94
        view.addSubview(pill)
        dragPreviewView = pill
    }

    private func updateDragPreview(atY y: CGFloat) {
        guard let pill = dragPreviewView else { return }
        pill.center = CGPoint(x: pill.center.x, y: y)
    }

    private func updateDragTarget(atY y: CGFloat) {
        guard var drag = activeDrag else { return }
        let candidates = gutter.visibleListHits.filter { !drag.subtreeRange.contains($0.blockIndex) }
        guard let nearest = candidates.min(by: { abs($0.lineRect.midY - y) < abs($1.lineRect.midY - y) }) else {
            drag.targetBlockIndex = nil
            activeDrag = drag
            gutter.hideDropIndicator()
            return
        }
        drag.targetBlockIndex = nearest.blockIndex
        activeDrag = drag
        let indicatorY = y < nearest.lineRect.midY ? nearest.lineRect.minY : nearest.lineRect.maxY
        gutter.showDropIndicator(atY: indicatorY, leadingX: max(20, nearest.markerRect.minX))
    }

    private func cleanupDrag() {
        activeDrag = nil
        dragPreviewView?.removeFromSuperview()
        dragPreviewView = nil
        gutter.hideDropIndicator()
    }
}
