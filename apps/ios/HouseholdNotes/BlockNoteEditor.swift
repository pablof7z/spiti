import SwiftUI
import UIKit

struct BlockNoteEditor: UIViewControllerRepresentable {
    let rootPath: String
    let revision: Int
    let bodyForPath: (String) -> String
    let expansionStore: ExpansionStateStore
    let roster: HouseholdRoster?
    let autoFocus: Bool
    let focusTitleTrigger: Int
    let onEditFile: (String, String) -> Void
    let onOpenSubNote: (String, MarkdownBlock) -> Void
    let onPromoteInlineSubNote: (String, MarkdownBlock, String, String) -> Void
    let onProposeChildPath: (String, String) -> String
    let onOpenLinkedTarget: (String, String, Bool) -> Void
    let onVisiblePathsChange: ([String]) -> Void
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
    private struct PendingTextChange {
        let range: NSRange
        let replacement: String
    }

    private struct ActiveDrag {
        let ownerPath: String
        let sourceBlockIndex: Int
        let subtreeRange: Range<Int>
        let label: String
        var targetBlockIndex: Int?
    }

    // TextKit 1 layout manager so NSLayoutManagerDelegate glyph hiding keeps exact UTF-16 ranges & native selection.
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

    private var rootPath: String = WorkspacePath.rootReadme
    private var lastRevision: Int = -1
    private var lastExpansionRevision: Int = -1
    private var bodyForPath: (String) -> String = { _ in "" }
    private var expansionStore: ExpansionStateStore?
    private var roster: HouseholdRoster?
    private var autoFocus = false
    private var didAutoFocus = false
    private var lastFocusTitleTrigger = 0

    private var projection: OutlineDocument = OutlineDocument.build(
        rootPath: WorkspacePath.rootReadme,
        bodyForPath: { _ in "" },
        isExpanded: { _, _ in false }
    )
    private var inlinePending: InlinePendingBranch?
    private var pendingChange: PendingTextChange?
    private var suppressedMention: NoteMarkdown.MentionQuery?
    private var isProgrammaticUpdate = false
    private var isUpdatingFromLocalEdit = false
    private var lastReportedVisiblePaths: [String] = []

    private var onEditFile: ((String, String) -> Void)?
    private var onOpenSubNote: ((String, MarkdownBlock) -> Void)?
    private var onPromoteInlineSubNote: ((String, MarkdownBlock, String, String) -> Void)?
    private var onProposeChildPath: ((String, String) -> String)?
    private var onOpenLinkedTarget: ((String, String, Bool) -> Void)?
    private var onVisiblePathsChange: (([String]) -> Void)?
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
        gutter.onToggleExpand = { [weak self] lineID in
            self?.toggleExpand(lineID: lineID)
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

        rebuildAndSync(forceTextSync: true)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        gutter.update(document: presentation.document, projection: projection, in: textView)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if autoFocus && !didAutoFocus && bodyForPath(rootPath).isEmpty {
            didAutoFocus = true
            textView.becomeFirstResponder()
        }
    }

    func configure(from parent: BlockNoteEditor) {
        let pathChanged = self.rootPath != parent.rootPath
        let revisionChanged = self.lastRevision != parent.revision
        let expansionRevisionChanged = self.lastExpansionRevision != parent.expansionStore.revision
        let rosterChanged = self.roster?.members != parent.roster?.members

        self.rootPath = parent.rootPath
        self.lastRevision = parent.revision
        self.lastExpansionRevision = parent.expansionStore.revision
        self.bodyForPath = parent.bodyForPath
        self.expansionStore = parent.expansionStore
        self.roster = parent.roster
        self.autoFocus = parent.autoFocus
        self.onEditFile = parent.onEditFile
        self.onOpenSubNote = parent.onOpenSubNote
        self.onPromoteInlineSubNote = parent.onPromoteInlineSubNote
        self.onProposeChildPath = parent.onProposeChildPath
        self.onOpenLinkedTarget = parent.onOpenLinkedTarget
        self.onVisiblePathsChange = parent.onVisiblePathsChange
        self.onFocusChange = parent.onFocusChange

        if pathChanged {
            self.didAutoFocus = false
            self.inlinePending = nil
            self.suppressedMention = nil
        }

        if isViewLoaded && (pathChanged || revisionChanged || expansionRevisionChanged) {
            if !isUpdatingFromLocalEdit {
                rebuildAndSync(forceTextSync: pathChanged)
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

        if isViewLoaded && (pathChanged || revisionChanged || expansionRevisionChanged || rosterChanged) {
            updateKeyboardState()
        }
    }

    // MARK: - Projection & Rendering Sync

    private func buildProjection() -> OutlineDocument {
        OutlineDocument.build(
            rootPath: rootPath,
            bodyForPath: bodyForPath,
            isExpanded: { [weak self] child, parent in
                self?.expansionStore?.isExpanded(childPath: child, in: parent) ?? false
            },
            inlinePending: inlinePending
        )
    }

    private func rebuildAndSync(forceTextSync: Bool, desiredSelection: NSRange? = nil) {
        let next = buildProjection()
        projection = next

        let currentText = textView.text ?? ""
        if forceTextSync || currentText != next.text {
            let previousSelection = desiredSelection ?? textView.selectedRange
            isProgrammaticUpdate = true
            textView.text = next.text
            let maxLen = (next.text as NSString).length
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

        refreshPresentationAndGutter()
        reportVisiblePathsIfNeeded()
    }

    private func refreshPresentationAndGutter() {
        let bodyFont = UIFont.preferredFont(forTextStyle: .title1, compatibleWith: traitCollection)
        let desc = bodyFont.fontDescriptor.withSymbolicTraits(.traitBold) ?? bodyFont.fontDescriptor
        placeholderLabel.font = UIFont(descriptor: desc, size: bodyFont.pointSize)
        placeholderLabel.isHidden = !(textView.text ?? "").isEmpty

        presentation.update(textView, projection: projection)
        gutter.update(document: presentation.document, projection: projection, in: textView)
        updateKeyboardState()
    }

    private func reportVisiblePathsIfNeeded() {
        let visiblePaths = projection.visibleOwnerPaths
        if visiblePaths != lastReportedVisiblePaths {
            lastReportedVisiblePaths = visiblePaths
            DispatchQueue.main.async { [weak self] in
                self?.onVisiblePathsChange?(visiblePaths)
            }
        }
    }

    // MARK: - Keyboard Toolbar & Shortcuts

    private func wireKeyboardActions() {
        textView.boldCommand = { [weak self] in self?.applyBold() }
        textView.bulletCommand = { [weak self] in self?.toggleListKind(.bullet) }
        textView.checklistCommand = { [weak self] in self?.toggleListKind(.checklist(false)) }
        textView.indentCommand = { [weak self] in self?.indentSelection(outdent: false) }
        textView.outdentCommand = { [weak self] in self?.indentSelection(outdent: true) }
        textView.linkNoteCommand = { [weak self] in self?.promoteOrOpenCurrentLine(inlineExpand: false) }

        keyboard.onBold = { [weak self] in self?.applyBold() }
        keyboard.onBullet = { [weak self] in self?.toggleListKind(.bullet) }
        keyboard.onChecklist = { [weak self] in self?.toggleListKind(.checklist(false)) }
        keyboard.onIndent = { [weak self] in self?.indentSelection(outdent: false) }
        keyboard.onOutdent = { [weak self] in self?.indentSelection(outdent: true) }
        keyboard.onLinkNote = { [weak self] in self?.promoteOrOpenCurrentLine(inlineExpand: false) }
        keyboard.onMention = { [weak self] member in self?.insertMention(member) }
        keyboard.onDismissSuggestions = { [weak self] in
            guard let self else { return }
            self.suppressedMention = self.presentation.document.mentionQuery(at: self.textView.selectedRange)
            self.updateKeyboardState()
        }
        keyboard.onDismissKeyboard = { [weak self] in
            self?.view.endEditing(true)
        }
    }

    private func updateKeyboardState() {
        let sel = textView.selectedRange
        let doc = presentation.document
        keyboard.updateActiveFormats(doc.activeFormats(at: sel))

        let line = projection.line(atUTF16Offset: sel.location)
        let isList = line?.block.isListItem == true && line?.isVirtualEmptyChild == false
        let canOutdent = (line?.block.indentLevel ?? 0) > 0
        let isLinked = line?.block.linkTarget != nil
        keyboard.updateListActions(isListItem: isList, canOutdent: canOutdent, isLinked: isLinked)

        let query = doc.mentionQuery(at: sel)
        if query != suppressedMention { suppressedMention = nil }
        keyboard.update(roster: roster, query: query == suppressedMention ? nil : query?.text)
    }

    // MARK: - Applying Programmatic Edits

    private func applyMarkdownEdit(_ edit: MarkdownEdit) {
        let projectedNS = projection.text as NSString
        guard edit.range.location != NSNotFound,
              edit.range.location <= projectedNS.length,
              edit.range.length <= projectedNS.length - edit.range.location else { return }

        if commitRoutedEdit(range: edit.range, replacement: edit.replacement, desiredSelection: edit.selection) {
            return
        }
    }

    @discardableResult
    private func commitRoutedEdit(range: NSRange, replacement: String, desiredSelection: NSRange?) -> Bool {
        // Check inline pending lazy promotion first.
        if let pending = inlinePending,
           let segIdx = projection.segmentIndex(containing: range.location),
           projection.segments[segIdx].isInlinePendingChild {
            let seg = projection.segments[segIdx]
            let localRange = NSRange(location: range.location - seg.projectedRange.location, length: range.length)
            let segText = (projection.text as NSString).substring(with: seg.projectedRange) as NSString
            let updatedLine = segText.replacingCharacters(in: localRange, with: replacement)
            let contentOnly = updatedLine
                .replacingOccurrences(of: #"^\s*[-+*]\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !contentOnly.isEmpty {
                let childContent = "# \(pending.initialTitle)\n\(updatedLine)"
                inlinePending = nil
                isUpdatingFromLocalEdit = true
                expansionStore?.setExpanded(true, childPath: pending.targetPath, in: pending.parentPath)
                onPromoteInlineSubNote?(pending.parentPath, pending.block, pending.targetPath, childContent)
                isUpdatingFromLocalEdit = false
                let next = buildProjection()
                let caretOffset: Int = {
                    if let promotedLine = next.lines.first(where: {
                        $0.ownerPath.caseInsensitiveCompare(pending.targetPath) == .orderedSame
                    }) {
                        return NSMaxRange(promotedLine.projectedRange)
                    }
                    return desiredSelection?.location ?? (range.location + replacement.utf16.count)
                }()
                rebuildAndSync(forceTextSync: true, desiredSelection: NSRange(location: caretOffset, length: 0))
                return true
            }
            return false
        }

        let edits = projection.routeEdit(range: range, replacement: replacement, bodyForPath: bodyForPath)
        guard !edits.isEmpty else { return false }

        isUpdatingFromLocalEdit = true
        for edit in edits {
            if edit.newBody != bodyForPath(edit.path) {
                onEditFile?(edit.path, edit.newBody)
            }
        }
        isUpdatingFromLocalEdit = false

        let fallbackSelection = NSRange(location: range.location + replacement.utf16.count, length: 0)
        rebuildAndSync(forceTextSync: true, desiredSelection: desiredSelection ?? fallbackSelection)
        return true
    }

    private func applyBold() {
        guard let edit = presentation.document.boldEdit(at: textView.selectedRange) else { return }
        applyMarkdownEdit(edit)
    }

    private func toggleListKind(_ kind: NoteMarkdown.ListKind) {
        guard let edit = presentation.document.listEdit(kind, at: textView.selectedRange) else { return }
        applyMarkdownEdit(edit)
    }

    private func indentSelection(outdent: Bool) {
        guard let edit = presentation.document.indentEdit(outdent: outdent, at: textView.selectedRange) else { return }
        applyMarkdownEdit(edit)
    }

    private func insertMention(_ member: HouseholdMember) {
        guard let roster else { return }
        let selection = textView.selectedRange
        let range = presentation.document.mentionQuery(at: selection)?.range ?? selection
        let reference = member.reference(in: roster) + " "
        let nextSelection = NSRange(location: range.location + reference.utf16.count, length: 0)
        applyMarkdownEdit(MarkdownEdit(range: range, replacement: reference, selection: nextSelection))
    }

    private func toggleChecklist(atMarkerLocation markerLocation: Int) {
        guard let edit = presentation.document.checklistEdit(marker: markerLocation, selection: textView.selectedRange) else { return }
        applyMarkdownEdit(edit)
    }

    private func toggleExpand(lineID: String) {
        guard let line = projection.lines.first(where: { $0.id == lineID }) else { return }
        if line.isInlinePendingParent {
            inlinePending = nil
            rebuildAndSync(forceTextSync: true)
            return
        }
        guard let childPath = line.resolvedLinkPath, !line.isCycle else { return }
        expansionStore?.toggleExpanded(childPath: childPath, in: line.ownerPath)
        rebuildAndSync(forceTextSync: true)
    }

    private func promoteOrOpenCurrentLine(inlineExpand: Bool) {
        guard let line = projection.line(atUTF16Offset: textView.selectedRange.location) else { return }
        promoteOrOpenLine(line, inlineExpand: inlineExpand)
    }

    private func promoteOrOpenLine(_ line: ProjectedLine, inlineExpand: Bool) {
        guard !line.isVirtualEmptyChild else { return }
        if let target = line.block.linkTarget {
            view.endEditing(true)
            onOpenLinkedTarget?(line.ownerPath, target, line.block.isExternalLink)
            return
        }
        guard line.block.isListItem else { return }
        if inlineExpand {
            let label = line.block.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
            let proposed = onProposeChildPath?(line.ownerPath, label.isEmpty ? "note" : label)
                ?? WorkspacePath.proposeChildPath(for: label.isEmpty ? "note" : label, from: line.ownerPath, existingPaths: [])
            inlinePending = InlinePendingBranch(
                parentPath: line.ownerPath,
                blockRawRange: line.block.rawRange,
                blockRawText: line.block.rawText,
                block: line.block,
                targetPath: proposed,
                initialTitle: label.isEmpty ? WorkspacePath.displayName(for: proposed) : label
            )
            rebuildAndSync(forceTextSync: true)
            if let childLine = projection.lines.first(where: { $0.isInlinePendingChild }) {
                textView.becomeFirstResponder()
                textView.selectedRange = NSRange(location: NSMaxRange(childLine.projectedRange), length: 0)
            }
        } else {
            view.endEditing(true)
            onOpenSubNote?(line.ownerPath, line.block)
        }
    }

    private func canMoveLine(_ line: ProjectedLine, delta: Int) -> Bool {
        guard !line.isVirtualEmptyChild, line.block.isListItem else { return false }
        return MarkdownBlocks.moveSubtreeByStep(at: line.blockIndex, delta: delta, in: bodyForPath(line.ownerPath)) != nil
    }

    private func moveLine(_ line: ProjectedLine, delta: Int) {
        guard !line.isVirtualEmptyChild, line.block.isListItem else { return }
        let currentBody = bodyForPath(line.ownerPath)
        guard let (updated, _) = MarkdownBlocks.moveSubtreeByStep(at: line.blockIndex, delta: delta, in: currentBody) else { return }
        selectionHaptic.selectionChanged()
        isUpdatingFromLocalEdit = true
        onEditFile?(line.ownerPath, updated)
        isUpdatingFromLocalEdit = false
        rebuildAndSync(forceTextSync: true)
    }

    // MARK: - UITextViewDelegate

    func textViewDidBeginEditing(_ textView: UITextView) {
        onFocusChange?(true)
        updateKeyboardState()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        onFocusChange?(false)
        if inlinePending != nil {
            inlinePending = nil
            rebuildAndSync(forceTextSync: true)
        }
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard !isProgrammaticUpdate, textView.markedTextRange == nil else { return }
        let normalized = presentation.normalizedSelection(textView.selectedRange)
        if normalized != textView.selectedRange {
            isProgrammaticUpdate = true
            textView.selectedRange = normalized
            isProgrammaticUpdate = false
        }
        presentation.updateTypingAttributes(in: textView, projection: projection)
        updateKeyboardState()
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard !isProgrammaticUpdate, textView.markedTextRange == nil else { return true }

        // Prevent Backspace from accidentally merging two different files across a segment boundary newline.
        if projection.isMultiFile && text.isEmpty && range.length == 1 && textView.selectedRange.length == 0 {
            let touchesLeft = projection.segments.firstIndex { NSMaxRange($0.projectedRange) == range.location }
            let touchesRight = projection.segments.firstIndex { $0.projectedRange.location == NSMaxRange(range) }
            if let l = touchesLeft, let r = touchesRight, l != r {
                if projection.segments[r].isInlinePendingChild {
                    inlinePending = nil
                    rebuildAndSync(forceTextSync: true, desiredSelection: NSRange(location: range.location, length: 0))
                    return false
                }
                textView.selectedRange = NSRange(location: range.location, length: 0)
                return false
            }
        }

        // Smart Return on list items (continue bullets/checklists/ordered lists, exit empty list items).
        if text == "\n", let edit = presentation.document.returnEdit(at: range) {
            if let line = projection.line(atUTF16Offset: range.location), line.isInlinePendingChild {
                // Keep Return inside inlinePending harmless until user types text.
                return false
            }
            applyMarkdownEdit(edit)
            return false
        }

        // Smart Backspace at list prefix or mention boundary.
        if text.isEmpty && range.length == 1 && textView.selectedRange.length == 0 {
            if let line = projection.line(atUTF16Offset: range.location), line.isInlinePendingChild {
                let prefixEnd = line.projectedRange.location + 2
                if textView.selectedRange.location <= prefixEnd {
                    inlinePending = nil
                    let parentLoc = max(0, line.projectedRange.location - 1)
                    rebuildAndSync(forceTextSync: true, desiredSelection: NSRange(location: parentLoc, length: 0))
                    return false
                }
            }
            if let edit = presentation.document.backspaceEdit(at: textView.selectedRange) {
                applyMarkdownEdit(edit)
                return false
            }
        }

        // Tab indents list items.
        if text == "\t", let edit = presentation.document.indentEdit(outdent: false, at: range) {
            applyMarkdownEdit(edit)
            return false
        }

        // Multi-file inline pending child typing: route immediately so lazy creation fires on first character.
        if inlinePending != nil,
           let segIdx = projection.segmentIndex(containing: range.location),
           projection.segments[segIdx].isInlinePendingChild {
            let promoted = commitRoutedEdit(range: range, replacement: text, desiredSelection: nil)
            if promoted { return false }
        }

        pendingChange = PendingTextChange(range: range, replacement: text)
        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !isProgrammaticUpdate else { return }
        if textView.markedTextRange != nil {
            placeholderLabel.isHidden = !(textView.text ?? "").isEmpty
            return
        }

        let liveText = textView.text ?? ""
        let liveSelection = textView.selectedRange
        let change = pendingChange
        pendingChange = nil

        if !projection.isMultiFile {
            isUpdatingFromLocalEdit = true
            onEditFile?(rootPath, liveText)
            isUpdatingFromLocalEdit = false
            projection = buildProjection()
            refreshPresentationAndGutter()
            reportVisiblePathsIfNeeded()
            return
        }

        // Multi-file projection: route the diff back to the owning file(s).
        if let change {
            let edits = projection.routeEdit(range: change.range, replacement: change.replacement, bodyForPath: bodyForPath)
            if !edits.isEmpty {
                isUpdatingFromLocalEdit = true
                for edit in edits {
                    if edit.newBody != bodyForPath(edit.path) {
                        onEditFile?(edit.path, edit.newBody)
                    }
                }
                isUpdatingFromLocalEdit = false
            }
        }
        let next = buildProjection()
        projection = next
        if next.text != liveText {
            isProgrammaticUpdate = true
            textView.text = next.text
            let maxLen = (next.text as NSString).length
            let loc = max(0, min(liveSelection.location, maxLen))
            textView.selectedRange = NSRange(location: loc, length: 0)
            isProgrammaticUpdate = false
        }
        refreshPresentationAndGutter()
        reportVisiblePathsIfNeeded()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        gutter.update(document: presentation.document, projection: projection, in: textView)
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
            self?.onOpenLinkedTarget?(parsed.sourcePath, parsed.target, parsed.isExternal)
        }
    }

    func textView(
        _ textView: UITextView,
        editMenuForTextIn range: NSRange,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        guard let line = projection.line(atUTF16Offset: range.location),
              !line.isVirtualEmptyChild,
              line.block.isListItem else {
            return UIMenu(children: suggestedActions)
        }

        var outlineActions: [UIMenuElement] = []
        if line.block.linkTarget != nil {
            outlineActions.append(UIAction(title: "Open note", image: UIImage(systemName: "arrow.up.right.square")) { [weak self] _ in
                self?.promoteOrOpenLine(line, inlineExpand: false)
            })
            if line.resolvedLinkPath != nil && !line.isCycle {
                let title = line.isExpanded ? "Collapse inline" : "Expand inline"
                let icon = line.isExpanded ? "chevron.up" : "chevron.down"
                outlineActions.append(UIAction(title: title, image: UIImage(systemName: icon)) { [weak self] _ in
                    self?.toggleExpand(lineID: line.id)
                })
            }
        } else {
            outlineActions.append(UIAction(title: "Create linked note", image: UIImage(systemName: "doc.badge.plus")) { [weak self] _ in
                self?.promoteOrOpenLine(line, inlineExpand: false)
            })
            outlineActions.append(UIAction(title: "Expand as linked note", image: UIImage(systemName: "chevron.down.circle")) { [weak self] _ in
                self?.promoteOrOpenLine(line, inlineExpand: true)
            })
        }

        outlineActions.append(UIAction(title: "Indent", image: UIImage(systemName: "increase.indent")) { [weak self] _ in
            self?.indentSelection(outdent: false)
        })
        if line.block.indentLevel > 0 {
            outlineActions.append(UIAction(title: "Outdent", image: UIImage(systemName: "decrease.indent")) { [weak self] _ in
                self?.indentSelection(outdent: true)
            })
        }
        if canMoveLine(line, delta: -1) {
            outlineActions.append(UIAction(title: "Move up", image: UIImage(systemName: "arrow.up")) { [weak self] _ in
                self?.moveLine(line, delta: -1)
            })
        }
        if canMoveLine(line, delta: 1) {
            outlineActions.append(UIAction(title: "Move down", image: UIImage(systemName: "arrow.down")) { [weak self] _ in
                self?.moveLine(line, delta: 1)
            })
        }

        let outlineMenu = UIMenu(title: "Outline", options: .displayInline, children: outlineActions)
        return UIMenu(children: [outlineMenu] + suggestedActions)
    }

    // MARK: - Gutter Drag-and-Drop Subtree Reordering (Touch & Mac Pointer)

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
            let ownerBlocks = MarkdownBlocks.parse(bodyForPath(hit.ownerPath))
            let subtree = MarkdownBlocks.subtreeRange(at: hit.blockIndex, in: ownerBlocks)
            let extraCount = max(0, subtree.count - 1)
            let pillText = extraCount > 0 ? "\(hit.displayText) (+\(extraCount))" : hit.displayText

            view.endEditing(true)
            impactHaptic.impactOccurred()
            activeDrag = ActiveDrag(
                ownerPath: hit.ownerPath,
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
            let currentBody = bodyForPath(drag.ownerPath)
            guard let updated = MarkdownBlocks.moveSubtree(
                from: drag.sourceBlockIndex,
                to: targetBlockIndex,
                in: currentBody
            ) else { return }
            selectionHaptic.selectionChanged()
            isUpdatingFromLocalEdit = true
            onEditFile?(drag.ownerPath, updated)
            isUpdatingFromLocalEdit = false
            rebuildAndSync(forceTextSync: true)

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
        let candidates = gutter.visibleListHits.filter {
            $0.ownerPath.caseInsensitiveCompare(drag.ownerPath) == .orderedSame
                && !drag.subtreeRange.contains($0.blockIndex)
        }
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
