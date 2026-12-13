import SwiftUI
import UIKit

enum SegmentedHeadingLevel: Equatable {
    case body
    case h1
    case h2
    case h3
}

struct SegmentedProseActiveState: Equatable {
    var heading: SegmentedHeadingLevel = .body
    var isBullet: Bool = false
    var hasSelection: Bool = false
}

enum SegmentedProseAction: Equatable {
    case none
    case setHeading(SegmentedHeadingLevel)
    case toggleBold
    case toggleBullet
    case convertLineToChecklist
    case createPageFromSelection
}

extension NSAttributedString.Key {
    static let segmentedPillColor = NSAttributedString.Key("SpitiSegmentedPillColor")
}

private final class SegmentedPillLayoutManager: NSLayoutManager {
    weak var ownerTextView: UITextView?

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)

        guard let storage = textStorage, storage.length > 0 else { return }
        let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        guard charRange.location != NSNotFound, charRange.length > 0 else { return }

        storage.enumerateAttribute(.segmentedPillColor, in: charRange) { value, range, _ in
            guard let color = value as? UIColor else { return }
            let resolved = ownerTextView.map { color.resolvedColor(with: $0.traitCollection) } ?? color
            let pillGlyphRange = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard pillGlyphRange.location != NSNotFound, pillGlyphRange.length > 0 else { return }

            enumerateLineFragments(forGlyphRange: pillGlyphRange) { lineRect, _, textContainer, lineGlyphRange, _ in
                let clipped = NSIntersectionRange(pillGlyphRange, lineGlyphRange)
                guard clipped.length > 0 else { return }
                var rect = self.boundingRect(forGlyphRange: clipped, in: textContainer)
                let font = (storage.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont)
                    ?? UIFont.preferredFont(forTextStyle: .body)
                let targetHeight = ceil(font.lineHeight + 5)
                let baselineY = lineRect.minY + self.location(forGlyphAt: clipped.location).y
                let midY = baselineY - font.capHeight / 2
                rect.origin.x += origin.x
                rect.origin.y = origin.y + midY - targetHeight / 2
                rect.size.height = targetHeight
                resolved.withAlphaComponent(0.12).setFill()
                UIBezierPath(roundedRect: rect.insetBy(dx: -3, dy: 0), cornerRadius: 7).fill()
            }
        }
    }
}

private final class BackspaceAwareTextView: UITextView {
    var onDeleteAtStart: (() -> Bool)?
    var onPasteImage: ((UIImage) -> Void)?
    var onPasteText: ((String) -> Bool)?
    var isAutocompleteVisible: (() -> Bool)?
    var onAutocompleteMove: ((Int) -> Void)?
    var onAutocompleteAccept: (() -> Void)?
    var onAutocompleteDismiss: (() -> Void)?
    var onAppearanceChanged: (() -> Void)?

    convenience init() {
        let storage = NSTextStorage()
        let layoutManager = SegmentedPillLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
        layoutManager.ownerTextView = self
        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitAccessibilityContrast.self,
            UITraitPreferredContentSizeCategory.self
        ]) { (self: Self, _) in
            self.onAppearanceChanged?()
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        guard isAutocompleteVisible?() == true else { return super.keyCommands }
        let up = UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(handleAutoUp))
        up.wantsPriorityOverSystemBehavior = true
        let down = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(handleAutoDown))
        down.wantsPriorityOverSystemBehavior = true
        let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleAutoDismiss))
        esc.wantsPriorityOverSystemBehavior = true
        let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(handleAutoAccept))
        tab.wantsPriorityOverSystemBehavior = true
        return [up, down, tab, esc] + (super.keyCommands ?? [])
    }

    @objc private func handleAutoUp() { onAutocompleteMove?(-1) }
    @objc private func handleAutoDown() { onAutocompleteMove?(1) }
    @objc private func handleAutoAccept() { onAutocompleteAccept?() }
    @objc private func handleAutoDismiss() { onAutocompleteDismiss?() }

    override func deleteBackward() {
        if selectedRange.location == 0 && selectedRange.length == 0 {
            if onDeleteAtStart?() == true {
                return
            }
        }
        super.deleteBackward()
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(UIResponderStandardEditActions.paste(_:)),
           isEditable,
           UIPasteboard.general.hasImages {
            return true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        if isEditable, let image = UIPasteboard.general.image {
            onPasteImage?(image)
            return
        }
        if isEditable, let text = UIPasteboard.general.string, onPasteText?(text) == true { return }
        super.paste(sender)
    }
}

/// Lossless in-place styled Markdown editor backed by `MarkdownProseStyler` (`swift-markdown` / `cmark-gfm`).
/// The underlying `UITextView` always holds the real Markdown source string (1:1 UTF-16 offsets).
struct SegmentedProseTextView: UIViewRepresentable {
    @Binding var markdown: String
    @Binding var actionTrigger: SegmentedProseAction
    let isEditable: Bool
    let accentUIColor: UIColor
    var appearance: AppearanceSettings = .default
    let requestFocusToken: Int
    let workspaceRevisionTick: Int
    let resolveLinkedEntry: (String) -> WorkspaceEntrySummary?
    let onFocusChanged: (Bool) -> Void
    let onActiveStateChanged: (SegmentedProseActiveState) -> Void
    let onOpenLink: (String) -> Void
    let onOpenTag: (String) -> Void
    let onPromoteLine: (String) -> String?
    let onSpawnChecklist: (String, String, String) -> Void
    let onInsertPhoto: () -> Void
    let onPasteImage: (UIImage) -> Void
    let onDismissKeyboard: () -> Void
    let onBackspaceAtStart: () -> Bool
    var liveMarkers: [LiveCollaboratorMarker] = []
    var liveHighlights: [AuthoredRange] = []
    var requestedSourceOffset: Int? = nil
    var onSourceSelection: (Range<Int>?) -> Void = { _ in }
    var autocompleteItems: (SegmentedAutocompleteTrigger) -> [SegmentedAutocompleteItem] = { _ in [] }

    static func bulletLinkDescriptions(for entry: WorkspaceEntrySummary?) -> (short: String?, long: String?) {
        guard let entry else { return (nil, nil) }
        let short = entry.shortDescription.flatMap { raw -> String? in
            let normalized = raw
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return normalized.isEmpty ? nil : normalized
        }
        let long = entry.description.flatMap { raw -> String? in
            let normalized = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\r\n", with: "\u{2028}")
                .replacingOccurrences(of: "\n", with: "\u{2028}")
                .replacingOccurrences(of: "\r", with: "\u{2028}")
            return normalized.isEmpty ? nil : normalized
        }
        return (short, long)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = BackspaceAwareTextView()
        tv.delegate = context.coordinator
        tv.isScrollEnabled = false
        tv.isEditable = isEditable
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 2, left: 4, bottom: 2, right: 4)
        tv.font = AppearanceTypography.uiFont(for: appearance.bodyFont, textStyle: .body, fontSize: appearance.fontSize)
        tv.textColor = .label
        tv.adjustsFontForContentSizeCategory = true
        tv.tintColor = accentUIColor
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.onDeleteAtStart = { [weak coord = context.coordinator] in
            coord?.handleDeleteAtStart() ?? false
        }
        tv.onPasteImage = { [weak coord = context.coordinator] image in
            coord?.parent.onPasteImage(image)
        }
        tv.onPasteText = { [weak coordinator = context.coordinator] text in
            coordinator?.pasteURL(text) ?? false
        }
        tv.isAutocompleteVisible = { [weak coord = context.coordinator] in
            coord?.isAutocompleteVisible ?? false
        }
        tv.onAutocompleteMove = { [weak coord = context.coordinator] delta in
            coord?.moveAutocompleteSelection(by: delta)
        }
        tv.onAutocompleteAccept = { [weak coord = context.coordinator] in
            _ = coord?.acceptAutocompleteSelection()
        }
        tv.onAutocompleteDismiss = { [weak coord = context.coordinator] in
            coord?.dismissAutocomplete()
        }
        tv.onAppearanceChanged = { [weak coord = context.coordinator] in
            coord?.handleAppearanceChanged()
        }

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        tv.addGestureRecognizer(tap)

        #if !targetEnvironment(macCatalyst)
        tv.inputAccessoryView = context.coordinator.makeNativeKeyboardToolbar()
        #endif

        let overlay = CollaboratorMarkerOverlay(textView: tv)
        overlay.frame = tv.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tv.addSubview(overlay)
        context.coordinator.markerOverlay = overlay
        context.coordinator.textView = tv
        context.coordinator.lastFocusToken = requestFocusToken
        context.coordinator.lastRevisionTick = workspaceRevisionTick
        context.coordinator.lastIsEditable = isEditable
        context.coordinator.lastAppearance = appearance
        context.coordinator.loadMarkdown(markdown)
        if requestFocusToken > 0 && isEditable {
            DispatchQueue.main.async {
                tv.becomeFirstResponder()
                context.coordinator.placeRequestedCaret()
            }
        }
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.parent = self
        uiView.isEditable = isEditable
        if !isEditable && uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.resignFirstResponder()
            }
        }
        uiView.tintColor = accentUIColor

        let isActivelyEditing = uiView.isFirstResponder
        let markdownChangedExternally = context.coordinator.lastSyncedMarkdown != markdown
        let revisionChangedWhileIdle = !isActivelyEditing && context.coordinator.lastRevisionTick != workspaceRevisionTick
        let editabilityChanged = context.coordinator.lastIsEditable != isEditable
        let appearanceChanged = context.coordinator.lastAppearance != appearance
        context.coordinator.lastIsEditable = isEditable
        context.coordinator.lastAppearance = appearance
        if !context.coordinator.isApplyingInternalEdit && (markdownChangedExternally || revisionChangedWhileIdle || appearanceChanged) {
            context.coordinator.lastRevisionTick = workspaceRevisionTick
            context.coordinator.loadMarkdown(markdown, preservingCursor: isActivelyEditing)
        } else {
            context.coordinator.lastRevisionTick = workspaceRevisionTick
            if editabilityChanged && !context.coordinator.isApplyingInternalEdit {
                context.coordinator.loadMarkdown(markdown, preservingCursor: isActivelyEditing)
            }
        }

        if requestFocusToken != context.coordinator.lastFocusToken {
            context.coordinator.lastFocusToken = requestFocusToken
            if isEditable {
                DispatchQueue.main.async {
                    uiView.becomeFirstResponder()
                    context.coordinator.placeRequestedCaret()
                }
            }
        }

        context.coordinator.updatePresence()

        if actionTrigger != .none {
            let act = actionTrigger
            DispatchQueue.main.async {
                self.actionTrigger = .none
                context.coordinator.perform(action: act)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 680
        let fitting = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: max(30, fitting.height))
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: SegmentedProseTextView
        weak var textView: UITextView?
        weak var markerOverlay: CollaboratorMarkerOverlay?
        var lastSyncedMarkdown: String = ""
        var lastIsEditable: Bool = false
        var lastAppearance: AppearanceSettings = .default
        var lastRevisionTick: Int = 0
        var isApplyingInternalEdit = false
        var lastFocusToken: Int = 0
        private var styledLinks: [MarkdownProseStyler.StyledLinkRange] = []
        private var styledHashtags: [(range: NSRange, tag: String)] = []
        private var lastReportedActiveState: SegmentedProseActiveState?
        private var pendingSelectionTask: Task<Void, Never>?

        private lazy var autocompletePopover: SegmentedAutocompletePopover = {
            let pop = SegmentedAutocompletePopover()
            pop.onSelect = { [weak self] item in
                self?.applyAutocompleteSelection(item)
            }
            return pop
        }()
        private var activeAutocompleteTrigger: SegmentedAutocompleteTrigger?

        init(_ parent: SegmentedProseTextView) {
            self.parent = parent
        }

        var isAutocompleteVisible: Bool {
            autocompletePopover.isVisible
        }

        func moveAutocompleteSelection(by delta: Int) {
            autocompletePopover.moveSelection(by: delta)
        }

        func acceptAutocompleteSelection() -> Bool {
            autocompletePopover.acceptCurrentSelection()
        }

        func dismissAutocomplete() {
            activeAutocompleteTrigger = nil
            autocompletePopover.dismiss()
        }

        // MARK: - Load & Style (1:1 Source Buffer)

        func loadMarkdown(_ md: String, preservingCursor: Bool = false) {
            let oldText = textView?.text ?? ""
            let oldSelection = textView?.selectedRange ?? NSRange(location: 0, length: 0)
            lastSyncedMarkdown = md
            let targetSelection: NSRange?
            if preservingCursor, let tv = textView, tv.isFirstResponder {
                let adjusted = Self.adjustedCursorLocation(
                    oldLocation: oldSelection.location,
                    oldText: oldText,
                    newText: md
                )
                targetSelection = NSRange(location: adjusted, length: 0)
            } else {
                targetSelection = nil
            }
            applyStyling(to: md, targetSelection: targetSelection)
        }

        private func applyStyling(to md: String, targetSelection: NSRange?) {
            guard let tv = textView else { return }
            let saved = targetSelection ?? tv.selectedRange
            let styled = MarkdownProseStyler.style(
                markdown: md,
                accentColor: parent.accentUIColor,
                appearance: parent.appearance
            )
            styledLinks = styled.links
            styledHashtags = styled.hashtags

            isApplyingInternalEdit = true
            tv.attributedText = styled.attributedText
            let maxLen = styled.attributedText.length
            let safeLoc = max(0, min(saved.location, maxLen))
            let safeLen = max(0, min(saved.length, maxLen - safeLoc))
            tv.selectedRange = NSRange(location: safeLoc, length: safeLen)
            tv.typingAttributes = [
                .font: AppearanceTypography.uiFont(for: parent.appearance.bodyFont, textStyle: .body, fontSize: parent.appearance.fontSize),
                .foregroundColor: UIColor.label
            ]
            isApplyingInternalEdit = false
        }

        func handleAppearanceChanged() {
            guard !isApplyingInternalEdit else { return }
            applyStyling(to: lastSyncedMarkdown, targetSelection: textView?.selectedRange)
        }

        private func commitSource(_ updated: String, selection: NSRange) {
            lastSyncedMarkdown = updated
            applyStyling(to: updated, targetSelection: selection)
            isApplyingInternalEdit = true
            parent.markdown = updated
            isApplyingInternalEdit = false
            reportActiveState()
        }

        private static func adjustedCursorLocation(oldLocation: Int, oldText: String, newText: String) -> Int {
            let oldNS = oldText as NSString
            let newNS = newText as NSString
            let oldLen = oldNS.length
            let newLen = newNS.length
            let clampedOld = max(0, min(oldLocation, oldLen))

            var prefix = 0
            let minLen = min(oldLen, newLen)
            while prefix < minLen && oldNS.character(at: prefix) == newNS.character(at: prefix) {
                prefix += 1
            }
            if clampedOld <= prefix {
                return min(clampedOld, newLen)
            }
            let shifted = clampedOld + (newLen - oldLen)
            return max(prefix, min(shifted, newLen))
        }

        // MARK: - Presence & Caret (Exact 1:1 Offsets)

        func placeRequestedCaret() {
            guard let tv = textView else { return }
            let maxLen = (tv.text as NSString?)?.length ?? 0
            let offset = parent.requestedSourceOffset.map { max(0, min($0, maxLen)) } ?? maxLen
            tv.selectedRange = NSRange(location: offset, length: 0)
        }

        func updatePresence() {
            guard let markerOverlay else { return }
            let maxLen = (textView?.text as NSString?)?.length ?? 0
            guard !parent.liveMarkers.isEmpty || !parent.liveHighlights.isEmpty else {
                markerOverlay.update(markers: [], highlights: [])
                return
            }
            func clamped(_ range: Range<Int>) -> Range<Int> {
                let lower = max(0, min(range.lowerBound, maxLen))
                let upper = max(lower, min(range.upperBound, maxLen))
                return lower..<upper
            }
            markerOverlay.update(
                markers: parent.liveMarkers.map {
                    LiveCollaboratorMarker(
                        endpoint: $0.endpoint,
                        name: $0.name,
                        editing: $0.editing,
                        range: clamped($0.range),
                        showNameUntil: $0.showNameUntil
                    )
                },
                highlights: parent.liveHighlights.map {
                    AuthoredRange(author: $0.author, range: clamped($0.range))
                }
            )
        }

        // MARK: - Smart URL Paste (Exact 1:1 Source Selection)

        func pasteURL(_ text: String) -> Bool {
            guard let tv = textView, tv.markedTextRange == nil else { return false }
            let sourceSelection = tv.selectedRange
            switch SmartURLPaste.decidePaste(in: NoteMarkdown(lastSyncedMarkdown), selection: sourceSelection, pastedText: text) {
            case .passthrough:
                return false
            case .wrapSelection(let edit):
                applyMarkdownEdit(edit)
            case .insertBareURL(let edit, let range, let url):
                applyMarkdownEdit(edit)
                if SmartURLPaste.isPublicFetchableURL(url) {
                    Task { [weak self] in
                        guard let title = await URLTitleFetcher.fetchTitle(for: url),
                              let self, self.parent.isEditable, let tv = self.textView,
                              tv.window != nil, tv.markedTextRange == nil else { return }
                        guard let upgrade = SmartURLPaste.upgradeBareURLEdit(
                            in: self.lastSyncedMarkdown,
                            originalURL: url.absoluteString,
                            preferredRange: range,
                            title: title,
                            currentSelection: tv.selectedRange
                        ) else { return }
                        self.applyMarkdownEdit(upgrade)
                    }
                }
            }
            return true
        }

        private func applyMarkdownEdit(_ edit: MarkdownEdit) {
            let updated = (lastSyncedMarkdown as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
            commitSource(updated, selection: edit.selection)
        }

        // MARK: - Autocomplete

        private func updateAutocomplete(for tv: UITextView) {
            guard tv.isFirstResponder, tv.isEditable, tv.markedTextRange == nil, tv.selectedRange.length == 0 else {
                dismissAutocomplete()
                return
            }
            guard let trigger = SegmentedAutocompleteTrigger.detect(
                in: tv.text ?? "",
                caretLocation: tv.selectedRange.location
            ) else {
                dismissAutocomplete()
                return
            }
            let items = parent.autocompleteItems(trigger)
            guard !items.isEmpty, let pos = tv.selectedTextRange?.start else {
                dismissAutocomplete()
                return
            }
            activeAutocompleteTrigger = trigger
            let caret = tv.caretRect(for: pos)
            autocompletePopover.update(items: items, anchoredTo: caret, in: tv)
        }

        private func applyAutocompleteSelection(_ item: SegmentedAutocompleteItem) {
            guard let tv = textView, let trigger = activeAutocompleteTrigger else { return }
            let current = tv.text ?? ""
            let ns = current as NSString
            guard NSMaxRange(trigger.range) <= ns.length else {
                dismissAutocomplete()
                return
            }
            activeAutocompleteTrigger = nil
            autocompletePopover.dismiss()

            let insertion: String
            switch item.kind {
            case .tag(let tag):
                insertion = "#\(tag) "
            case .page(_, let relativeLink, _):
                insertion = "[[\(relativeLink)]] "
            case .member(let name, let reference):
                let parsedLink = SegmentedDocumentCodec.parseExactMarkdownLink(reference)
                let href = parsedLink?.href ?? reference
                insertion = "[@\(name)](\(href)) "
            }

            let updated = ns.replacingCharacters(in: trigger.range, with: insertion)
            let newCursor = trigger.range.location + (insertion as NSString).length
            commitSource(updated, selection: NSRange(location: newCursor, length: 0))
        }

        // MARK: - Line Helpers

        private func currentLineRange(in ns: NSString, at location: Int) -> NSRange {
            let safeLoc = max(0, min(location, ns.length))
            var start = 0
            var end = 0
            var contentsEnd = 0
            ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: safeLoc, length: 0))
            return NSRange(location: start, length: contentsEnd - start)
        }

        private func isInsideFencedCode(offset: Int, in markdown: String) -> Bool {
            SegmentedDocumentCodec.fencedCodeRanges(in: markdown).contains { NSLocationInRange(offset, $0) }
        }

        private func reportActiveState() {
            guard let tv = textView else { return }
            let text = tv.text ?? ""
            let ns = text as NSString
            let lineRange = currentLineRange(in: ns, at: tv.selectedRange.location)
            let line = ns.substring(with: lineRange)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let heading: SegmentedHeadingLevel
            if trimmed.hasPrefix("### ") || trimmed == "###" {
                heading = .h3
            } else if trimmed.hasPrefix("## ") || trimmed == "##" {
                heading = .h2
            } else if trimmed.hasPrefix("# ") || trimmed == "#" {
                heading = .h1
            } else {
                heading = .body
            }
            let isBullet = trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ")
            let next = SegmentedProseActiveState(
                heading: heading,
                isBullet: isBullet,
                hasSelection: tv.selectedRange.length > 0
            )
            guard next != lastReportedActiveState else { return }
            lastReportedActiveState = next
            parent.onActiveStateChanged(next)
        }

        private func scheduleSourceSelectionReport() {
            pendingSelectionTask?.cancel()
            pendingSelectionTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled, let self, let tv = self.textView, tv.isFirstResponder else { return }
                let selection = tv.selectedRange
                self.parent.onSourceSelection(selection.location..<NSMaxRange(selection))
            }
        }

        // MARK: - Tap on Link or Tag

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let tv = textView else { return }
            var location = gesture.location(in: tv)
            location.x -= tv.textContainerInset.left
            location.y -= tv.textContainerInset.top
            let charIndex = tv.layoutManager.characterIndex(
                for: location,
                in: tv.textContainer,
                fractionOfDistanceBetweenInsertionPoints: nil
            )
            for link in styledLinks where NSLocationInRange(charIndex, link.range) {
                UISelectionFeedbackGenerator().selectionChanged()
                tv.resignFirstResponder()
                parent.onOpenLink(link.target)
                return
            }
            for tag in styledHashtags where NSLocationInRange(charIndex, tag.range) {
                UISelectionFeedbackGenerator().selectionChanged()
                tv.resignFirstResponder()
                parent.onOpenTag(tag.tag)
                return
            }
        }

        // MARK: - UITextViewDelegate

        func textViewDidBeginEditing(_ textView: UITextView) {
            lastReportedActiveState = nil
            parent.onFocusChanged(true)
            reportActiveState()
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            pendingSelectionTask?.cancel()
            pendingSelectionTask = nil
            lastReportedActiveState = nil
            dismissAutocomplete()
            parent.onFocusChanged(false)
            parent.onSourceSelection(nil)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isApplyingInternalEdit else { return }
            if textView.isFirstResponder {
                scheduleSourceSelectionReport()
            }
            updateAutocomplete(for: textView)
            reportActiveState()
        }

        func handleDeleteAtStart() -> Bool {
            parent.onBackspaceAtStart()
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard textView.markedTextRange == nil else { return true }
            if (text == "\n" || text == "\t") && autocompletePopover.isVisible {
                if autocompletePopover.acceptCurrentSelection() {
                    return false
                }
            }

            if text == "\n" {
                let current = textView.text ?? ""
                guard !isInsideFencedCode(offset: range.location, in: current) else { return true }
                let ns = current as NSString
                let lineRange = currentLineRange(in: ns, at: range.location)
                let line = ns.substring(with: lineRange)
                let leading = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
                let rest = String(line.dropFirst(leading.count))

                for marker in ["- ", "* ", "+ "] where rest.hasPrefix(marker) {
                    let content = String(rest.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
                    if content.isEmpty && range.location >= lineRange.location + (leading + marker).utf16.count {
                        // Empty bullet Return exits bullet mode
                        let updated = ns.replacingCharacters(in: lineRange, with: "")
                        commitSource(updated, selection: NSRange(location: lineRange.location, length: 0))
                        return false
                    }
                    // Continue bullet on next line
                    let insertion = "\n" + leading + marker
                    let updated = ns.replacingCharacters(in: range, with: insertion)
                    let nextCursor = range.location + (insertion as NSString).length
                    commitSource(updated, selection: NSRange(location: nextCursor, length: 0))
                    return false
                }
            }

            return true
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isApplyingInternalEdit, textView.markedTextRange == nil else { return }
            let current = textView.text ?? ""
            let sel = textView.selectedRange
            let ns = current as NSString

            // Live checklist trigger: typing `[] ` or `- [ ] ` spawns a native checklist section
            if !isInsideFencedCode(offset: sel.location, in: current) {
                let lineRange = currentLineRange(in: ns, at: sel.location)
                let line = ns.substring(with: lineRange)
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed == "[]" || trimmed == "- [ ]" || line.hasPrefix("[] ") || line.hasPrefix("- [ ] ") {
                    let itemTitle = line.replacingOccurrences(of: #"^\s*(-\s*)?\[\s*\]\s*"#, with: "", options: .regularExpression)
                    let before = lineRange.location > 0
                        ? ns.substring(to: lineRange.location).trimmingCharacters(in: .newlines)
                        : ""
                    let afterStart = min(ns.length, NSMaxRange(lineRange))
                    let after = afterStart < ns.length
                        ? ns.substring(from: afterStart).trimmingCharacters(in: .newlines)
                        : ""
                    parent.onSpawnChecklist(before, itemTitle, after)
                    return
                }
            }

            commitSource(current, selection: sel)
            updateAutocomplete(for: textView)
        }

        // MARK: - Programmatic Toolbar Actions

        func perform(action: SegmentedProseAction) {
            guard let tv = textView, tv.markedTextRange == nil else { return }
            let current = tv.text ?? ""
            let ns = current as NSString
            let sel = tv.selectedRange
            guard !isInsideFencedCode(offset: sel.location, in: current) else { return }

            switch action {
            case .none:
                break

            case .setHeading(let level):
                let lineRange = currentLineRange(in: ns, at: sel.location)
                let line = ns.substring(with: lineRange)
                let stripped = line.replacingOccurrences(of: #"^\s*#{1,6}\s+"#, with: "", options: .regularExpression)
                let targetPrefix: String
                switch level {
                case .h1: targetPrefix = line.hasPrefix("# ") ? "" : "# "
                case .h2: targetPrefix = line.hasPrefix("## ") ? "" : "## "
                case .h3: targetPrefix = line.hasPrefix("### ") ? "" : "### "
                case .body: targetPrefix = ""
                }
                let replacement = targetPrefix + stripped
                let updated = ns.replacingCharacters(in: lineRange, with: replacement)
                let delta = (replacement as NSString).length - lineRange.length
                let nextLoc = max(lineRange.location, min((updated as NSString).length, sel.location + delta))
                commitSource(updated, selection: NSRange(location: nextLoc, length: 0))

            case .toggleBold:
                if sel.length > 0, NSMaxRange(sel) <= ns.length {
                    let selected = ns.substring(with: sel)
                    let hasSurroundingBold = sel.location >= 2
                        && NSMaxRange(sel) + 2 <= ns.length
                        && ns.substring(with: NSRange(location: sel.location - 2, length: 2)) == "**"
                        && ns.substring(with: NSRange(location: NSMaxRange(sel), length: 2)) == "**"
                    if selected.hasPrefix("**") && selected.hasSuffix("**") && selected.count >= 4 {
                        let replacement = String(selected.dropFirst(2).dropLast(2))
                        let updated = ns.replacingCharacters(in: sel, with: replacement)
                        commitSource(updated, selection: NSRange(location: sel.location, length: (replacement as NSString).length))
                    } else if hasSurroundingBold {
                        let outerRange = NSRange(location: sel.location - 2, length: sel.length + 4)
                        let updated = ns.replacingCharacters(in: outerRange, with: selected)
                        commitSource(updated, selection: NSRange(location: sel.location - 2, length: sel.length))
                    } else {
                        let replacement = "**\(selected)**"
                        let updated = ns.replacingCharacters(in: sel, with: replacement)
                        commitSource(updated, selection: NSRange(location: sel.location + 2, length: sel.length))
                    }
                } else {
                    let updated = ns.replacingCharacters(in: sel, with: "****")
                    commitSource(updated, selection: NSRange(location: sel.location + 2, length: 0))
                }

            case .toggleBullet:
                let lineRange = currentLineRange(in: ns, at: sel.location)
                let line = ns.substring(with: lineRange)
                let leading = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
                let rest = String(line.dropFirst(leading.count))
                let replacement: String
                if rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ") {
                    replacement = leading + String(rest.dropFirst(2))
                } else {
                    replacement = leading + "- " + rest
                }
                let updated = ns.replacingCharacters(in: lineRange, with: replacement)
                let delta = (replacement as NSString).length - lineRange.length
                let nextLoc = max(lineRange.location, min((updated as NSString).length, sel.location + delta))
                commitSource(updated, selection: NSRange(location: nextLoc, length: 0))

            case .convertLineToChecklist:
                let lineRange = currentLineRange(in: ns, at: sel.location)
                let line = ns.substring(with: lineRange)
                    .replacingOccurrences(of: #"^\s*(?:[-*+]|\d+\.|#{1,6}|>)\s+"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let before = lineRange.location > 0
                    ? ns.substring(to: lineRange.location).trimmingCharacters(in: .newlines)
                    : ""
                let afterStart = min(ns.length, NSMaxRange(lineRange))
                let after = afterStart < ns.length
                    ? ns.substring(from: afterStart).trimmingCharacters(in: .newlines)
                    : ""
                parent.onSpawnChecklist(before, line, after)

            case .createPageFromSelection:
                if sel.length > 0, NSMaxRange(sel) <= ns.length {
                    let selectedText = ns.substring(with: sel).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !selectedText.isEmpty, let relLink = parent.onPromoteLine(selectedText) else { return }
                    let replacement = "[[\(relLink)]]"
                    let updated = ns.replacingCharacters(in: sel, with: replacement)
                    commitSource(updated, selection: NSRange(location: sel.location + (replacement as NSString).length, length: 0))
                    tv.resignFirstResponder()
                    parent.onOpenLink(relLink)
                    return
                }
                let lineRange = currentLineRange(in: ns, at: sel.location)
                let line = ns.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)
                if let wiki = SegmentedDocumentCodec.parseExactWikilink(line) {
                    tv.resignFirstResponder()
                    parent.onOpenLink(wiki.target)
                    return
                }
                let title = line.replacingOccurrences(of: #"^(?:[-*+]|\d+\.|#{1,6}|>)\s+"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, let relLink = parent.onPromoteLine(title) else { return }
                let replacement = "[[\(relLink)]]"
                let updated = ns.replacingCharacters(in: lineRange, with: replacement)
                commitSource(updated, selection: NSRange(location: lineRange.location + (replacement as NSString).length, length: 0))
                tv.resignFirstResponder()
                parent.onOpenLink(relLink)
            }
        }

        // MARK: - Native System UIToolbar Keyboard Accessory

        #if !targetEnvironment(macCatalyst)
        func makeNativeKeyboardToolbar() -> UIToolbar {
            let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 390, height: 44))
            toolbar.sizeToFit()

            let headingMenu = UIMenu(title: "", children: [
                UIAction(title: "Heading 1") { [weak self] _ in self?.perform(action: .setHeading(.h1)) },
                UIAction(title: "Heading 2") { [weak self] _ in self?.perform(action: .setHeading(.h2)) },
                UIAction(title: "Heading 3") { [weak self] _ in self?.perform(action: .setHeading(.h3)) },
                UIAction(title: "Body") { [weak self] _ in self?.perform(action: .setHeading(.body)) }
            ])
            let aaButton = UIBarButtonItem(title: "Aa", menu: headingMenu)
            aaButton.accessibilityLabel = "Heading Style"
            let boldButton = UIBarButtonItem(
                image: UIImage(systemName: "bold"),
                style: .plain,
                target: self,
                action: #selector(toolbarToggleBold)
            )
            boldButton.accessibilityLabel = "Bold"
            let checklistButton = UIBarButtonItem(
                image: UIImage(systemName: "checklist"),
                style: .plain,
                target: self,
                action: #selector(toolbarToggleChecklist)
            )
            checklistButton.accessibilityLabel = "Checklist"
            let bulletButton = UIBarButtonItem(
                image: UIImage(systemName: "list.bullet"),
                style: .plain,
                target: self,
                action: #selector(toolbarToggleBullet)
            )
            bulletButton.accessibilityLabel = "Bulleted List"
            let pageButton = UIBarButtonItem(
                image: UIImage(systemName: "doc.badge.plus"),
                style: .plain,
                target: self,
                action: #selector(toolbarCreatePage)
            )
            pageButton.accessibilityLabel = "New Linked Note"
            let photoButton = UIBarButtonItem(
                image: UIImage(systemName: "photo"),
                style: .plain,
                target: self,
                action: #selector(toolbarInsertPhoto)
            )
            photoButton.accessibilityLabel = "Insert Photo"
            let spacer = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
            let doneButton = UIBarButtonItem(
                barButtonSystemItem: .done,
                target: self,
                action: #selector(toolbarDismissKeyboard)
            )

            toolbar.items = [aaButton, boldButton, checklistButton, bulletButton, pageButton, photoButton, spacer, doneButton]
            return toolbar
        }

        @objc private func toolbarToggleBold() {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            perform(action: .toggleBold)
        }

        @objc private func toolbarToggleChecklist() {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            perform(action: .convertLineToChecklist)
        }

        @objc private func toolbarToggleBullet() {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            perform(action: .toggleBullet)
        }

        @objc private func toolbarCreatePage() {
            perform(action: .createPageFromSelection)
        }

        @objc private func toolbarInsertPhoto() {
            parent.onInsertPhoto()
        }

        @objc private func toolbarDismissKeyboard() {
            textView?.resignFirstResponder()
            parent.onDismissKeyboard()
        }
        #endif
    }
}
