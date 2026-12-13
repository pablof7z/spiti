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

private extension NSAttributedString.Key {
    static let segmentedLineKind = NSAttributedString.Key("SpitiSegmentedLineKind")
    static let segmentedBulletPrefix = NSAttributedString.Key("SpitiSegmentedBulletPrefix")
    static let segmentedBulletIndent = NSAttributedString.Key("SpitiSegmentedBulletIndent")
    static let segmentedSourcePrefix = NSAttributedString.Key("SpitiSegmentedSourcePrefix")
    static let segmentedBold = NSAttributedString.Key("SpitiSegmentedBold")
    static let segmentedItalic = NSAttributedString.Key("SpitiSegmentedItalic")
    static let segmentedCode = NSAttributedString.Key("SpitiSegmentedCode")
    static let segmentedStrikethrough = NSAttributedString.Key("SpitiSegmentedStrikethrough")
    static let segmentedLinkPreview = NSAttributedString.Key("SpitiSegmentedLinkPreview")
    static let segmentedHashtag = NSAttributedString.Key("SpitiSegmentedHashtag")
    static let segmentedHashtagColor = NSAttributedString.Key("SpitiSegmentedHashtagColor")
}

// MARK: - Shared Inline Pill Renderer

private enum SegmentedInlinePillRenderer {
    static let horizontalPadding: CGFloat = 8
    static let verticalPadding: CGFloat = 2.5
    static let cornerRadius: CGFloat = 7
    static let backgroundAlpha: CGFloat = 0.12

    static func renderPill(
        text: String,
        icon: String?,
        tint: UIColor,
        traitCollection: UITraitCollection?
    ) -> UIImage {
        let resolvedTint = traitCollection.map { tint.resolvedColor(with: $0) } ?? tint
        let labelText = icon.map { "\($0) \(text)" } ?? text
        let font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize - 1, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: resolvedTint
        ]
        let textSize = (labelText as NSString).size(withAttributes: attrs)
        let size = CGSize(
            width: ceil(textSize.width + horizontalPadding * 2),
            height: ceil(textSize.height + verticalPadding * 2)
        )
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            let rect = CGRect(origin: .zero, size: size)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: cornerRadius)
            resolvedTint.withAlphaComponent(backgroundAlpha).setFill()
            path.fill()

            let textOrigin = CGPoint(x: horizontalPadding, y: (size.height - textSize.height) / 2.0)
            (labelText as NSString).draw(at: textOrigin, withAttributes: attrs)
        }
    }

    static func baselineYOffset(for imageSize: CGSize) -> CGFloat {
        let bodyFont = UIFont.preferredFont(forTextStyle: .body)
        return (bodyFont.capHeight - imageSize.height) / 2.0
    }
}

// MARK: - Inline Link Pill Attachment

private final class SegmentedInlineLinkPillAttachment: NSTextAttachment {
    let target: String
    let displayTitle: String
    let explicitAlias: String?
    let originalLabel: String
    let usesWikilink: Bool

    init(
        target: String,
        displayTitle: String,
        explicitAlias: String? = nil,
        originalLabel: String? = nil,
        icon: String?,
        usesWikilink: Bool,
        tintColor: UIColor,
        traitCollection: UITraitCollection? = nil
    ) {
        self.target = target
        self.displayTitle = displayTitle
        self.explicitAlias = explicitAlias
        self.originalLabel = originalLabel ?? displayTitle
        self.usesWikilink = usesWikilink
        super.init(data: nil, ofType: nil)

        let rendered = SegmentedInlinePillRenderer.renderPill(
            text: displayTitle,
            icon: icon,
            tint: tintColor,
            traitCollection: traitCollection
        )
        self.image = rendered
        let yOffset = SegmentedInlinePillRenderer.baselineYOffset(for: rendered.size)
        self.bounds = CGRect(x: 0, y: yOffset, width: rendered.size.width, height: rendered.size.height)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - Inline Hashtag Pill Attachment

private final class SegmentedInlineTagPillAttachment: NSTextAttachment {
    let tag: String
    let rawText: String

    init(
        tag: String,
        rawText: String,
        tintColor: UIColor,
        traitCollection: UITraitCollection? = nil
    ) {
        self.tag = tag
        self.rawText = rawText
        super.init(data: nil, ofType: nil)

        let rendered = SegmentedInlinePillRenderer.renderPill(
            text: rawText,
            icon: nil,
            tint: tintColor,
            traitCollection: traitCollection
        )
        self.image = rendered
        let yOffset = SegmentedInlinePillRenderer.baselineYOffset(for: rendered.size)
        self.bounds = CGRect(x: 0, y: yOffset, width: rendered.size.width, height: rendered.size.height)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - Hashtag Pill Background Layout Manager (Edit Mode)

private final class HashtagPillLayoutManager: NSLayoutManager {
    weak var ownerTextView: UITextView?

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)

        guard let storage = textStorage, storage.length > 0 else { return }
        let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        guard charRange.location != NSNotFound, charRange.length > 0 else { return }

        let traits = ownerTextView?.traitCollection
        storage.enumerateAttribute(.segmentedHashtagColor, in: charRange, options: []) { value, range, _ in
            guard let color = value as? UIColor else { return }
            let resolved = traits.map { color.resolvedColor(with: $0) } ?? color
            let tagGlyphRange = self.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard tagGlyphRange.location != NSNotFound, tagGlyphRange.length > 0 else { return }

            let font = (storage.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont)
                ?? UIFont.preferredFont(forTextStyle: .body)

            self.enumerateLineFragments(forGlyphRange: tagGlyphRange) { lineRect, _, textContainer, lineGlyphRange, _ in
                let clipped = NSIntersectionRange(tagGlyphRange, lineGlyphRange)
                guard clipped.length > 0 else { return }
                var rect = self.boundingRect(forGlyphRange: clipped, in: textContainer)
                let targetHeight = ceil(font.lineHeight + SegmentedInlinePillRenderer.verticalPadding * 2)
                let baselineY = lineRect.minY + self.location(forGlyphAt: clipped.location).y
                let midY = baselineY - font.capHeight / 2.0
                rect.origin.x += origin.x
                rect.origin.y = origin.y + midY - targetHeight / 2.0
                rect.size.height = targetHeight
                let pillRect = rect.insetBy(dx: -3, dy: 0)

                resolved.withAlphaComponent(SegmentedInlinePillRenderer.backgroundAlpha).setFill()
                UIBezierPath(roundedRect: pillRect, cornerRadius: SegmentedInlinePillRenderer.cornerRadius).fill()
            }
        }
    }
}

private enum SegmentedProseLineKind: String, Equatable {
    case heading1
    case heading2
    case heading3
    case bullet
    case ordered
    case blockquote
    case body
}

private enum SegmentedInlineSegment: Equatable {
    case text(String)
    case bold(String)
    case italic(String)
    case code(String)
    case strikethrough(String)
    case link(target: String, fallbackLabel: String, explicitAlias: String? = nil, usesWikilink: Bool)
}

private struct SegmentedProseLine {
    var kind: SegmentedProseLineKind
    var bulletIndent: String = ""
    var sourcePrefix: String? = nil
    var segments: [SegmentedInlineSegment]

    var plainTextForExport: String {
        segments.map { seg in
            switch seg {
            case .text(let s), .bold(let s), .italic(let s), .code(let s), .strikethrough(let s): return s
            case .link(_, let label, let alias, _): return alias ?? label
            }
        }.joined()
    }

    var markdownBodyForExport: String {
        segments.map { seg -> String in
            switch seg {
            case .text(let s): return s
            case .bold(let s): return "**\(s)**"
            case .italic(let s): return "*\(s)*"
            case .code(let s): return "`\(s)`"
            case .strikethrough(let s): return "~~\(s)~~"
            case .link(let target, let label, let alias, let usesWikilink):
                if usesWikilink {
                    if let alias, !alias.isEmpty {
                        return "[[\(target)|\(alias)]]"
                    }
                    return "[[\(target)]]"
                } else {
                    return "[\(label)](\(target))"
                }
            }
        }.joined()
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
        let layoutManager = HashtagPillLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
        layoutManager.ownerTextView = self
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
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

struct SegmentedProseTextView: UIViewRepresentable {
    @Binding var markdown: String
    @Binding var actionTrigger: SegmentedProseAction
    let isEditable: Bool
    let accentUIColor: UIColor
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
        tv.font = .preferredFont(forTextStyle: .body)
        tv.textColor = .label
        tv.adjustsFontForContentSizeCategory = true
        tv.tintColor = accentUIColor
        tv.linkTextAttributes = [:]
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
        tv.addInteraction(UIPointerInteraction(delegate: context.coordinator))
        #endif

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
        context.coordinator.lastIsEditable = isEditable
        if !context.coordinator.isApplyingInternalEdit && (markdownChangedExternally || revisionChangedWhileIdle) {
            context.coordinator.lastRevisionTick = workspaceRevisionTick
            context.coordinator.loadMarkdown(markdown, preservingCursor: isActivelyEditing)
        } else {
            context.coordinator.lastRevisionTick = workspaceRevisionTick
            if editabilityChanged && !context.coordinator.isApplyingInternalEdit {
                context.coordinator.renderAttributedText(preservingSelection: isActivelyEditing)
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

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate, UIPointerInteractionDelegate {
        var parent: SegmentedProseTextView
        weak var textView: UITextView?
        private var lines: [SegmentedProseLine] = []
        var lastSyncedMarkdown: String = ""
        var lastIsEditable: Bool = false
        var lastRevisionTick: Int = 0
        var isApplyingInternalEdit = false
        var lastFocusToken: Int = 0
        private lazy var autocompletePopover: SegmentedAutocompletePopover = {
            let pop = SegmentedAutocompletePopover()
            pop.onSelect = { [weak self] item in
                self?.applyAutocompleteSelection(item)
            }
            return pop
        }()
        private var activeAutocompleteTrigger: SegmentedAutocompleteTrigger?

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

        private func updateAutocomplete(for tv: UITextView) {
            guard tv.isFirstResponder, tv.isEditable, tv.markedTextRange == nil, tv.selectedRange.length == 0 else {
                dismissAutocomplete()
                return
            }
            guard let trigger = SegmentedAutocompleteTrigger.detect(
                in: tv.attributedText.string,
                caretLocation: tv.selectedRange.location
            ) else {
                dismissAutocomplete()
                return
            }
            let items = parent.autocompleteItems(trigger)
            guard !items.isEmpty,
                  let pos = tv.selectedTextRange?.start else {
                dismissAutocomplete()
                return
            }
            activeAutocompleteTrigger = trigger
            let caret = tv.caretRect(for: pos)
            autocompletePopover.update(items: items, anchoredTo: caret, in: tv)
        }

        private func applyAutocompleteSelection(_ item: SegmentedAutocompleteItem) {
            guard let tv = textView, let trigger = activeAutocompleteTrigger else { return }
            let replaceRange = trigger.range
            guard replaceRange.location + replaceRange.length <= tv.attributedText.length else {
                dismissAutocomplete()
                return
            }
            activeAutocompleteTrigger = nil
            let bodyFont = UIFont.preferredFont(forTextStyle: .body)
            let mutable = NSMutableAttributedString(attributedString: tv.attributedText)
            let cursorAfter: Int

            switch item.kind {
            case .tag(let tag):
                let tagText = "#\(tag) "
                let tagColor = HashtagColor.foreground(for: tag)
                let attr = NSMutableAttributedString(string: tagText, attributes: [
                    .font: bodyFont,
                    .foregroundColor: UIColor.label
                ])
                let tagRange = NSRange(location: 0, length: tag.utf16.count + 1)
                attr.addAttributes([
                    .foregroundColor: tagColor,
                    .segmentedHashtag: tag,
                    .segmentedHashtagColor: tagColor
                ], range: tagRange)
                mutable.replaceCharacters(in: replaceRange, with: attr)
                cursorAfter = replaceRange.location + attr.length

            case .page(let title, let relativeLink, let icon):
                let pill = SegmentedInlineLinkPillAttachment(
                    target: relativeLink,
                    displayTitle: title,
                    icon: icon,
                    usesWikilink: true,
                    tintColor: parent.accentUIColor,
                    traitCollection: tv.traitCollection
                )
                let replacement = NSMutableAttributedString(attachment: pill)
                replacement.append(NSAttributedString(string: " ", attributes: [
                    .font: bodyFont,
                    .foregroundColor: UIColor.label
                ]))
                mutable.replaceCharacters(in: replaceRange, with: replacement)
                cursorAfter = replaceRange.location + replacement.length

            case .member(let name, let reference):
                let parsedLink = SegmentedDocumentCodec.parseExactMarkdownLink(reference)
                let href = parsedLink?.href ?? reference
                let label = "@\(name)"
                let pill = SegmentedInlineLinkPillAttachment(
                    target: href,
                    displayTitle: label,
                    originalLabel: label,
                    icon: nil,
                    usesWikilink: false,
                    tintColor: parent.accentUIColor,
                    traitCollection: tv.traitCollection
                )
                let replacement = NSMutableAttributedString(attachment: pill)
                replacement.append(NSAttributedString(string: " ", attributes: [
                    .font: bodyFont,
                    .foregroundColor: UIColor.label
                ]))
                mutable.replaceCharacters(in: replaceRange, with: replacement)
                cursorAfter = replaceRange.location + replacement.length
            }

            isApplyingInternalEdit = true
            tv.attributedText = mutable
            tv.selectedRange = NSRange(location: min(cursorAfter, mutable.length), length: 0)
            isApplyingInternalEdit = false

            lines = extractLinesFromTextView(tv)
            renderAttributedText(preservingSelection: false, targetCursorLocation: cursorAfter)
            syncUp()
            reportActiveState()
        }

        // Matches [[target|label]], [[target]], [label](target with balanced parens), **bold**, `code`, ~~strike~~, or *italic*
        private static let inlineTokenRegex = try! NSRegularExpression(
            pattern: #"\[\[([^\]|]+)(?:\|([^\]]+))?\]\]|\[([^\]]+)\]\(((?:[^()\s]|\([^()\s]*\))+)\)|\*\*([^*]+)\*\*|`([^`\r\n]+)`|~~([^~\r\n]+)~~|(?<!\*)\*([^\s*][^*\r\n]*?)\*(?!\*)"#
        )
        private static let orderedPrefixRegex = try! NSRegularExpression(pattern: #"^(\d+\.\s+)"#)

        init(_ parent: SegmentedProseTextView) {
            self.parent = parent
        }

        weak var markerOverlay: CollaboratorMarkerOverlay?
        private var offsets: ProseOffsetMap?
        private var lastReportedActiveState: SegmentedProseActiveState?
        private var pendingSelectionTask: Task<Void, Never>?

        private func offsetMap() -> ProseOffsetMap? {
            guard let rendered = textView?.attributedText?.string else { return nil }
            if offsets?.source != lastSyncedMarkdown || offsets?.rendered != rendered {
                offsets = ProseOffsetMap(source: lastSyncedMarkdown, rendered: rendered)
            }
            return offsets
        }

        private func scheduleSourceSelectionReport() {
            pendingSelectionTask?.cancel()
            pendingSelectionTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled, let self, let tv = self.textView, tv.isFirstResponder,
                      let offsets = self.offsetMap() else { return }
                let current = tv.selectedRange
                self.parent.onSourceSelection(
                    offsets.sourceOffset(current.location)..<offsets.sourceOffset(NSMaxRange(current))
                )
            }
        }

        func pasteURL(_ text: String) -> Bool {
            guard let tv = textView, tv.markedTextRange == nil, let offsets = offsetMap() else { return false }
            let selection = tv.selectedRange
            let lower = offsets.sourceOffset(selection.location)
            let upper = offsets.sourceOffset(NSMaxRange(selection))
            let sourceSelection = NSRange(location: lower, length: upper - lower)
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
                              tv.window != nil, tv.markedTextRange == nil,
                              let offsets = self.offsetMap() else { return }
                        let selection = tv.selectedRange
                        let lower = offsets.sourceOffset(selection.location)
                        let upper = offsets.sourceOffset(NSMaxRange(selection))
                        guard let upgrade = SmartURLPaste.upgradeBareURLEdit(
                            in: self.lastSyncedMarkdown, originalURL: url.absoluteString, preferredRange: range,
                            title: title, currentSelection: NSRange(location: lower, length: upper - lower)
                        ) else { return }
                        self.applyMarkdownEdit(upgrade)
                    }
                }
            }
            return true
        }

        private func applyMarkdownEdit(_ edit: MarkdownEdit) {
            let updated = (lastSyncedMarkdown as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
            loadMarkdown(updated)
            if let offsets = offsetMap(), let tv = textView {
                let lower = offsets.displayOffset(edit.selection.location)
                let upper = offsets.displayOffset(NSMaxRange(edit.selection))
                tv.selectedRange = NSRange(location: lower, length: upper - lower)
            }
            parent.markdown = updated
        }

        func placeRequestedCaret() {
            guard let tv = textView else { return }
            let displayOffset = parent.requestedSourceOffset.flatMap { offsetMap()?.displayOffset($0) }
            tv.selectedRange = NSRange(location: displayOffset ?? tv.attributedText.length, length: 0)
        }

        func updatePresence() {
            guard let markerOverlay else { return }
            guard !parent.liveMarkers.isEmpty || !parent.liveHighlights.isEmpty, let offsets = offsetMap() else {
                markerOverlay.update(markers: [], highlights: [])
                return
            }
            func displayRange(_ range: Range<Int>) -> Range<Int> {
                offsets.displayOffset(range.lowerBound)..<offsets.displayOffset(range.upperBound)
            }
            markerOverlay.update(
                markers: parent.liveMarkers.map {
                    LiveCollaboratorMarker(endpoint: $0.endpoint, name: $0.name, editing: $0.editing,
                                           range: displayRange($0.range), showNameUntil: $0.showNameUntil)
                },
                highlights: parent.liveHighlights.map {
                    AuthoredRange(author: $0.author, range: displayRange($0.range))
                }
            )
        }

        // MARK: - Parse & Serialize (True Inline Pills + Bold + Headings + Bullets)

        func loadMarkdown(_ md: String, preservingCursor: Bool = false) {
            let oldText = textView?.attributedText.string ?? ""
            let oldSelection = textView?.selectedRange ?? NSRange(location: 0, length: 0)
            lastSyncedMarkdown = md
            lines = parseProseMarkdown(md)
            if preservingCursor, let tv = textView, tv.isFirstResponder {
                renderAttributedText(preservingSelection: false, targetCursorLocation: nil)
                let newText = tv.attributedText.string
                let adjusted = Self.adjustedCursorLocation(
                    oldLocation: oldSelection.location,
                    oldText: oldText,
                    newText: newText
                )
                isApplyingInternalEdit = true
                tv.selectedRange = NSRange(location: adjusted, length: 0)
                isApplyingInternalEdit = false
            } else {
                renderAttributedText(preservingSelection: false)
            }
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

        private func parseProseMarkdown(_ md: String) -> [SegmentedProseLine] {
            if md.isEmpty {
                return [SegmentedProseLine(kind: .body, segments: [])]
            }
            let literals = SegmentedDocumentCodec.fencedCodeRanges(in: md)
            var offset = 0
            return md.components(separatedBy: "\n").map { raw in
                let location = offset
                offset += raw.utf16.count + 1
                if literals.contains(where: { NSLocationInRange(location, $0) }) {
                    return SegmentedProseLine(kind: .body, segments: [.text(raw)])
                }
                let leading = String(raw.prefix(while: { $0 == " " || $0 == "\t" }))
                let rest = String(raw.dropFirst(leading.count))
                for (prefix, kind): (String, SegmentedProseLineKind) in [
                    ("### ", .heading3), ("## ", .heading2), ("# ", .heading1),
                    ("* ", .bullet), ("- ", .bullet), ("+ ", .bullet),
                    ("> ", .blockquote)
                ] where rest.hasPrefix(prefix) {
                    return SegmentedProseLine(
                        kind: kind, bulletIndent: kind == .bullet ? leading : "", sourcePrefix: leading + prefix,
                        segments: parseInlineSegments(String(rest.dropFirst(prefix.count)))
                    )
                }
                let restNS = rest as NSString
                if let orderedMatch = Self.orderedPrefixRegex.firstMatch(in: rest, range: NSRange(location: 0, length: restNS.length)) {
                    let prefix = restNS.substring(with: orderedMatch.range(at: 1))
                    return SegmentedProseLine(
                        kind: .ordered,
                        bulletIndent: leading,
                        sourcePrefix: leading + prefix,
                        segments: parseInlineSegments(String(rest.dropFirst(prefix.count)))
                    )
                }
                return SegmentedProseLine(kind: .body, segments: parseInlineSegments(raw))
            }
        }

        private func isLiteralLine(_ index: Int) -> Bool {
            let markdown = serialize(lines)
            let offset = markdown.components(separatedBy: "\n").prefix(index).reduce(0) { $0 + $1.utf16.count + 1 }
            return SegmentedDocumentCodec.fencedCodeRanges(in: markdown).contains { NSLocationInRange(offset, $0) }
        }

        private func parseInlineSegments(_ text: String) -> [SegmentedInlineSegment] {
            guard !text.isEmpty else { return [] }
            let ns = text as NSString
            let matches = Self.inlineTokenRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { return [.text(text)] }

            var segments: [SegmentedInlineSegment] = []
            var cursor = 0

            for match in matches {
                if match.range.location > cursor {
                    let plain = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                    if !plain.isEmpty { segments.append(.text(plain)) }
                }

                if match.range(at: 1).location != NSNotFound {
                    let target = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
                    let explicitLabel = match.range(at: 2).location != NSNotFound
                        ? ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
                        : nil
                    let normalizedAlias = explicitLabel?.isEmpty == false ? explicitLabel : nil
                    let fallback = normalizedAlias ?? WorkspacePath.displayName(for: target)
                    segments.append(.link(
                        target: target,
                        fallbackLabel: fallback,
                        explicitAlias: normalizedAlias,
                        usesWikilink: true
                    ))
                } else if match.range(at: 3).location != NSNotFound && match.range(at: 4).location != NSNotFound {
                    let label = ns.substring(with: match.range(at: 3))
                    let target = ns.substring(with: match.range(at: 4))
                    segments.append(.link(target: target, fallbackLabel: label, explicitAlias: nil, usesWikilink: false))
                } else if match.range(at: 5).location != NSNotFound {
                    let boldText = ns.substring(with: match.range(at: 5))
                    segments.append(.bold(boldText))
                } else if match.range(at: 6).location != NSNotFound {
                    let codeText = ns.substring(with: match.range(at: 6))
                    segments.append(.code(codeText))
                } else if match.range(at: 7).location != NSNotFound {
                    let strikeText = ns.substring(with: match.range(at: 7))
                    segments.append(.strikethrough(strikeText))
                } else if match.range(at: 8).location != NSNotFound {
                    let italicText = ns.substring(with: match.range(at: 8))
                    segments.append(.italic(italicText))
                }

                cursor = match.range.location + match.range.length
            }

            if cursor < ns.length {
                let tail = ns.substring(from: cursor)
                if !tail.isEmpty { segments.append(.text(tail)) }
            }
            return segments
        }

        private func serialize(_ list: [SegmentedProseLine]) -> String {
            list.map { line -> String in
                let body = line.markdownBodyForExport
                if let prefix = line.sourcePrefix, line.kind != .body { return prefix + body }
                switch line.kind {
                case .heading1: return "# \(body)"
                case .heading2: return "## \(body)"
                case .heading3: return "### \(body)"
                case .bullet: return "\(line.bulletIndent)- \(body)"
                case .ordered: return "\(line.bulletIndent)1. \(body)"
                case .blockquote: return "> \(body)"
                case .body: return body
                }
            }.joined(separator: "\n")
        }

        /// Reconstructs `lines` directly from `textView.attributedText` preserving per-line kinds, bullet indents, inline pills, and explicit bold runs.
        private func extractLinesFromTextView(_ tv: UITextView) -> [SegmentedProseLine] {
            let attr = tv.attributedText ?? NSAttributedString()
            let fullString = attr.string as NSString
            let rawParagraphs = attr.string.components(separatedBy: "\n")
            var extracted: [SegmentedProseLine] = []
            var offset = 0

            for (idx, para) in rawParagraphs.enumerated() {
                let paraLen = (para as NSString).length
                let paraRange = NSRange(location: offset, length: paraLen)

                // Determine line kind from the paragraph's own attributed metadata first
                var detectedKind: SegmentedProseLineKind?
                var detectedIndent: String = ""
                var sourcePrefix: String?
                if paraLen > 0 {
                    if let rawKind = attr.attribute(.segmentedLineKind, at: offset, effectiveRange: nil) as? String,
                       let parsedKind = SegmentedProseLineKind(rawValue: rawKind) {
                        detectedKind = parsedKind
                    }
                    sourcePrefix = attr.attribute(.segmentedSourcePrefix, at: offset, effectiveRange: nil) as? String
                    if let indent = attr.attribute(.segmentedBulletIndent, at: offset, effectiveRange: nil) as? String {
                        detectedIndent = indent
                    }
                } else if rawParagraphs.count == lines.count && idx < lines.count {
                    detectedKind = lines[idx].kind
                    detectedIndent = lines[idx].bulletIndent
                    sourcePrefix = lines[idx].sourcePrefix
                }
                let existingKind = detectedKind ?? .body

                var segments: [SegmentedInlineSegment] = []
                if paraLen > 0 {
                    attr.enumerateAttributes(in: paraRange, options: []) { attrs, subRange, _ in
                        // Never serialize visual "•  " / ordered prefixes or read-only link previews back into Markdown
                        if attrs[.segmentedBulletPrefix] as? Bool == true || attrs[.segmentedLinkPreview] as? Bool == true {
                            return
                        }
                        if let pill = attrs[.attachment] as? SegmentedInlineLinkPillAttachment {
                            segments.append(.link(
                                target: pill.target,
                                fallbackLabel: pill.originalLabel,
                                explicitAlias: pill.explicitAlias,
                                usesWikilink: pill.usesWikilink
                            ))
                            return
                        }
                        let rawPiece: String
                        if let tagPill = attrs[.attachment] as? SegmentedInlineTagPillAttachment {
                            rawPiece = tagPill.rawText
                        } else {
                            rawPiece = fullString.substring(with: subRange)
                                .replacingOccurrences(of: "\u{FFFC}", with: "")
                                .replacingOccurrences(of: "\u{2028}", with: "")
                        }
                        guard !rawPiece.isEmpty else { return }

                        if attrs[.segmentedCode] as? Bool == true {
                            if case .code(let prev) = segments.last {
                                segments[segments.count - 1] = .code(prev + rawPiece)
                            } else {
                                segments.append(.code(rawPiece))
                            }
                            return
                        }
                        if attrs[.segmentedStrikethrough] as? Bool == true {
                            if case .strikethrough(let prev) = segments.last {
                                segments[segments.count - 1] = .strikethrough(prev + rawPiece)
                            } else {
                                segments.append(.strikethrough(rawPiece))
                            }
                            return
                        }
                        if attrs[.segmentedItalic] as? Bool == true {
                            if case .italic(let prev) = segments.last {
                                segments[segments.count - 1] = .italic(prev + rawPiece)
                            } else {
                                segments.append(.italic(rawPiece))
                            }
                            return
                        }

                        let isExplicitBold: Bool = {
                            if let marked = attrs[.segmentedBold] as? Bool {
                                return marked
                            }
                            guard existingKind == .body || existingKind == .bullet || existingKind == .ordered || existingKind == .blockquote,
                                  let font = attrs[.font] as? UIFont else { return false }
                            // Only treat unmarked bold font as bold if this run isn't from a merged heading
                            if let runKind = attrs[.segmentedLineKind] as? String,
                               runKind == SegmentedProseLineKind.heading1.rawValue
                                || runKind == SegmentedProseLineKind.heading2.rawValue
                                || runKind == SegmentedProseLineKind.heading3.rawValue {
                                return false
                            }
                            return font.fontDescriptor.symbolicTraits.contains(.traitBold)
                        }()

                        if isExplicitBold {
                            if case .bold(let prev) = segments.last {
                                segments[segments.count - 1] = .bold(prev + rawPiece)
                            } else {
                                segments.append(.bold(rawPiece))
                            }
                        } else {
                            if case .text(let prev) = segments.last {
                                segments[segments.count - 1] = .text(prev + rawPiece)
                            } else {
                                segments.append(.text(rawPiece))
                            }
                        }
                    }
                }

                extracted.append(SegmentedProseLine(kind: existingKind, bulletIndent: detectedIndent, sourcePrefix: sourcePrefix, segments: segments))
                offset += paraLen + 1
            }

            return extracted
        }

        private func syncUp() {
            let md = serialize(lines)
            lastSyncedMarkdown = md
            isApplyingInternalEdit = true
            parent.markdown = md
            isApplyingInternalEdit = false
        }

        private func reportActiveState() {
            guard let tv = textView else { return }
            let idx = min(lineIndex(forCharOffset: tv.selectedRange.location, in: tv.attributedText.string), max(0, lines.count - 1))
            guard idx < lines.count else { return }
            let kind = lines[idx].kind
            let heading: SegmentedHeadingLevel
            switch kind {
            case .heading1: heading = .h1
            case .heading2: heading = .h2
            case .heading3: heading = .h3
            case .body, .bullet, .ordered, .blockquote: heading = .body
            }
            let next = SegmentedProseActiveState(
                heading: heading,
                isBullet: kind == .bullet,
                hasSelection: tv.selectedRange.length > 0
            )
            guard next != lastReportedActiveState else { return }
            lastReportedActiveState = next
            parent.onActiveStateChanged(next)
        }

        // MARK: - Rich Native Rendering

        func handleAppearanceChanged() {
            guard let tv = textView, !isApplyingInternalEdit else { return }
            renderAttributedText(preservingSelection: tv.isFirstResponder)
        }

        private static func linkURL(for target: String) -> URL {
            var components = URLComponents()
            components.scheme = "spiti-link"
            components.host = "open"
            components.queryItems = [URLQueryItem(name: "target", value: target)]
            return components.url ?? URL(string: "spiti-link://open")!
        }

        private static func tagURL(for tag: String) -> URL {
            var components = URLComponents()
            components.scheme = "spiti-tag"
            components.host = "open"
            components.queryItems = [URLQueryItem(name: "tag", value: tag)]
            return components.url ?? URL(string: "spiti-tag://open")!
        }

        func renderAttributedText(preservingSelection: Bool, targetCursorLocation: Int? = nil) {
            guard let tv = textView else { return }
            let saved = tv.selectedRange
            let output = NSMutableAttributedString()
            let bodyFont = UIFont.preferredFont(forTextStyle: .body)
            let boldFont = UIFont.boldSystemFont(ofSize: bodyFont.pointSize)
            let h1Font = UIFont.systemFont(ofSize: bodyFont.pointSize + 9, weight: .bold)
            let h2Font = UIFont.systemFont(ofSize: bodyFont.pointSize + 4, weight: .bold)
            let h3Font = UIFont.systemFont(ofSize: bodyFont.pointSize + 2, weight: .semibold)

            for (idx, line) in lines.enumerated() {
                let start = output.length
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = 4

                let baseFont: UIFont
                let kindValue = line.kind.rawValue
                switch line.kind {
                case .heading1:
                    paragraph.paragraphSpacingBefore = idx == 0 ? 0 : 14
                    paragraph.paragraphSpacing = 6
                    baseFont = h1Font
                case .heading2:
                    paragraph.paragraphSpacingBefore = idx == 0 ? 0 : 10
                    paragraph.paragraphSpacing = 4
                    baseFont = h2Font
                case .heading3:
                    paragraph.paragraphSpacingBefore = idx == 0 ? 0 : 8
                    paragraph.paragraphSpacing = 3
                    baseFont = h3Font
                case .bullet:
                    let indentDepth = line.bulletIndent.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2
                    let extraIndent = CGFloat(min(indentDepth, 4)) * 18
                    paragraph.paragraphSpacing = 5
                    paragraph.firstLineHeadIndent = extraIndent
                    paragraph.headIndent = 22 + extraIndent
                    baseFont = bodyFont
                    output.append(NSAttributedString(string: "•", attributes: [
                        .font: UIFont.systemFont(ofSize: bodyFont.pointSize + 8, weight: .bold),
                        .foregroundColor: UIColor.label,
                        .baselineOffset: -1.5,
                        .paragraphStyle: paragraph,
                        .segmentedLineKind: kindValue,
                        .segmentedBulletPrefix: true,
                        .segmentedBulletIndent: line.bulletIndent
                    ]))
                    output.append(NSAttributedString(string: "  ", attributes: [
                        .font: bodyFont,
                        .foregroundColor: UIColor.label,
                        .paragraphStyle: paragraph,
                        .segmentedLineKind: kindValue,
                        .segmentedBulletPrefix: true,
                        .segmentedBulletIndent: line.bulletIndent
                    ]))
                case .ordered:
                    let indentDepth = line.bulletIndent.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2
                    let extraIndent = CGFloat(min(indentDepth, 4)) * 18
                    paragraph.paragraphSpacing = 5
                    paragraph.firstLineHeadIndent = extraIndent
                    paragraph.headIndent = 26 + extraIndent
                    baseFont = bodyFont
                    let marker = line.sourcePrefix?.trimmingCharacters(in: .whitespaces) ?? "1."
                    output.append(NSAttributedString(string: "\(marker) ", attributes: [
                        .font: bodyFont,
                        .foregroundColor: UIColor.secondaryLabel,
                        .paragraphStyle: paragraph,
                        .segmentedLineKind: kindValue,
                        .segmentedBulletPrefix: true,
                        .segmentedBulletIndent: line.bulletIndent
                    ]))
                case .blockquote:
                    paragraph.paragraphSpacing = 5
                    paragraph.firstLineHeadIndent = 14
                    paragraph.headIndent = 14
                    let italicDescriptor = bodyFont.fontDescriptor.withSymbolicTraits(.traitItalic) ?? bodyFont.fontDescriptor
                    baseFont = UIFont(descriptor: italicDescriptor, size: bodyFont.pointSize)
                case .body:
                    paragraph.paragraphSpacing = 4
                    baseFont = bodyFont
                }

                let defaultTextColor: UIColor = line.kind == .blockquote ? .secondaryLabel : .label
                let italicFont: UIFont = {
                    let desc = bodyFont.fontDescriptor.withSymbolicTraits(.traitItalic) ?? bodyFont.fontDescriptor
                    return UIFont(descriptor: desc, size: bodyFont.pointSize)
                }()
                let codeFont = UIFont.monospacedSystemFont(ofSize: max(12, bodyFont.pointSize - 1.5), weight: .regular)

                for seg in line.segments {
                    switch seg {
                    case .text(let s):
                        appendStyledText(s, attributes: [
                            .font: baseFont,
                            .foregroundColor: defaultTextColor,
                            .paragraphStyle: paragraph,
                            .segmentedLineKind: kindValue,
                            .segmentedBulletIndent: line.bulletIndent
                        ], to: output, traitCollection: tv.traitCollection)

                    case .bold(let s):
                        let isBodyLike = line.kind == .body || line.kind == .bullet || line.kind == .ordered || line.kind == .blockquote
                        appendStyledText(s, attributes: [
                            .font: isBodyLike ? boldFont : baseFont,
                            .foregroundColor: defaultTextColor,
                            .paragraphStyle: paragraph,
                            .segmentedLineKind: kindValue,
                            .segmentedBulletIndent: line.bulletIndent,
                            .segmentedBold: true
                        ], to: output, traitCollection: tv.traitCollection)

                    case .italic(let s):
                        appendStyledText(s, attributes: [
                            .font: italicFont,
                            .foregroundColor: defaultTextColor,
                            .paragraphStyle: paragraph,
                            .segmentedLineKind: kindValue,
                            .segmentedBulletIndent: line.bulletIndent,
                            .segmentedItalic: true
                        ], to: output, traitCollection: tv.traitCollection)

                    case .code(let s):
                        let attr = NSMutableAttributedString(string: s, attributes: [
                            .font: codeFont,
                            .foregroundColor: UIColor.label,
                            .backgroundColor: UIColor.secondarySystemFill,
                            .paragraphStyle: paragraph,
                            .segmentedLineKind: kindValue,
                            .segmentedBulletIndent: line.bulletIndent,
                            .segmentedCode: true
                        ])
                        output.append(attr)

                    case .strikethrough(let s):
                        let attr = NSMutableAttributedString(string: s, attributes: [
                            .font: baseFont,
                            .foregroundColor: UIColor.secondaryLabel,
                            .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                            .strikethroughColor: UIColor.secondaryLabel,
                            .paragraphStyle: paragraph,
                            .segmentedLineKind: kindValue,
                            .segmentedBulletIndent: line.bulletIndent,
                            .segmentedStrikethrough: true
                        ])
                        output.append(attr)

                    case .link(let target, let fallbackLabel, let explicitAlias, let usesWikilink):
                        let resolved = parent.resolveLinkedEntry(target)
                        let displayTitle: String
                        if usesWikilink {
                            displayTitle = explicitAlias ?? resolved?.title ?? fallbackLabel
                        } else {
                            displayTitle = fallbackLabel.isEmpty ? (resolved?.title ?? WorkspacePath.displayName(for: target)) : fallbackLabel
                        }
                        let pill = SegmentedInlineLinkPillAttachment(
                            target: target,
                            displayTitle: displayTitle,
                            explicitAlias: explicitAlias,
                            originalLabel: fallbackLabel,
                            icon: resolved?.icon,
                            usesWikilink: usesWikilink,
                            tintColor: parent.accentUIColor,
                            traitCollection: tv.traitCollection
                        )
                        let pillAttr = NSMutableAttributedString(attachment: pill)
                        pillAttr.addAttributes([
                            .paragraphStyle: paragraph,
                            .segmentedLineKind: kindValue,
                            .segmentedBulletIndent: line.bulletIndent,
                            .link: Self.linkURL(for: target)
                        ], range: NSRange(location: 0, length: pillAttr.length))
                        output.append(pillAttr)

                        // Render explicit frontmatter descriptions (short-description / description) for standalone bullet links
                        if line.kind == .bullet, line.segments.count == 1 {
                            let descriptions = SegmentedProseTextView.bulletLinkDescriptions(for: resolved)
                            if let short = descriptions.short {
                                let shortAttr = NSAttributedString(string: "  \(short)", attributes: [
                                    .font: UIFont.preferredFont(forTextStyle: .footnote),
                                    .foregroundColor: UIColor.secondaryLabel,
                                    .paragraphStyle: paragraph,
                                    .segmentedLineKind: kindValue,
                                    .segmentedBulletIndent: line.bulletIndent,
                                    .segmentedLinkPreview: true
                                ])
                                output.append(shortAttr)
                            }
                            if let long = descriptions.long {
                                let longAttr = NSAttributedString(string: "\u{2028}\(long)", attributes: [
                                    .font: UIFont.preferredFont(forTextStyle: .subheadline),
                                    .foregroundColor: UIColor.secondaryLabel,
                                    .paragraphStyle: paragraph,
                                    .segmentedLineKind: kindValue,
                                    .segmentedBulletIndent: line.bulletIndent,
                                    .segmentedLinkPreview: true
                                ])
                                output.append(longAttr)
                            }
                        }
                    }
                }

                if let prefix = line.sourcePrefix, output.length > start {
                    output.addAttribute(.segmentedSourcePrefix, value: prefix, range: NSRange(location: start, length: output.length - start))
                }
                if idx < lines.count - 1 {
                    output.append(NSAttributedString(string: "\n", attributes: [
                        .font: bodyFont,
                        .foregroundColor: UIColor.label
                    ]))
                }
            }

            isApplyingInternalEdit = true
            tv.attributedText = output
            let maxLen = output.length
            if let loc = targetCursorLocation {
                tv.selectedRange = NSRange(location: min(loc, maxLen), length: 0)
            } else if preservingSelection {
                tv.selectedRange = NSRange(location: min(saved.location, maxLen), length: 0)
            }
            tv.typingAttributes = [
                .font: bodyFont,
                .foregroundColor: UIColor.label
            ]
            isApplyingInternalEdit = false
        }

        private func appendStyledText(
            _ text: String,
            attributes: [NSAttributedString.Key: Any],
            to output: NSMutableAttributedString,
            traitCollection: UITraitCollection
        ) {
            guard !parent.isEditable else {
                let attr = NSMutableAttributedString(string: text, attributes: attributes)
                applyTagStyling(to: attr)
                output.append(attr)
                return
            }

            let spans = WorkspaceHashtags.spans(in: text)
            guard !spans.isEmpty else {
                output.append(NSAttributedString(string: text, attributes: attributes))
                return
            }

            let ns = text as NSString
            var cursor = 0
            for span in spans {
                if span.range.location > cursor {
                    let prefix = ns.substring(with: NSRange(location: cursor, length: span.range.location - cursor))
                    output.append(NSAttributedString(string: prefix, attributes: attributes))
                }
                let rawTag = ns.substring(with: span.range)
                let tagColor = HashtagColor.foreground(for: span.tag)
                let pill = SegmentedInlineTagPillAttachment(
                    tag: span.tag,
                    rawText: rawTag,
                    tintColor: tagColor,
                    traitCollection: traitCollection
                )
                let pillAttr = NSMutableAttributedString(attachment: pill)
                var pillAttributes = attributes
                pillAttributes.removeValue(forKey: .font)
                pillAttributes.removeValue(forKey: .foregroundColor)
                pillAttributes[.link] = Self.tagURL(for: span.tag)
                pillAttributes[.segmentedHashtag] = span.tag
                pillAttr.addAttributes(pillAttributes, range: NSRange(location: 0, length: pillAttr.length))
                output.append(pillAttr)
                cursor = NSMaxRange(span.range)
            }
            if cursor < ns.length {
                let tail = ns.substring(from: cursor)
                output.append(NSAttributedString(string: tail, attributes: attributes))
            }
        }

        private func applyTagStyling(to attr: NSMutableAttributedString) {
            for span in WorkspaceHashtags.spans(in: attr.string) {
                let tagColor = HashtagColor.foreground(for: span.tag)
                attr.addAttributes([
                    .foregroundColor: tagColor,
                    .segmentedHashtag: span.tag,
                    .segmentedHashtagColor: tagColor
                ], range: span.range)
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

        // MARK: - Tap, Link Activation & Hover Pointer on Inline Link Pill or Tag

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        func textView(
            _ textView: UITextView,
            primaryActionFor textItem: UITextItem,
            defaultAction: UIAction
        ) -> UIAction? {
            guard case .link(let url) = textItem.content else { return defaultAction }
            if url.scheme == "spiti-link" {
                let target: String? = {
                    if textItem.range.location < textView.attributedText.length,
                       let pill = textView.attributedText.attribute(.attachment, at: textItem.range.location, effectiveRange: nil) as? SegmentedInlineLinkPillAttachment {
                        return pill.target
                    }
                    return URLComponents(url: url, resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "target" })?.value
                }()
                guard let target else { return nil }
                return UIAction { [weak self, weak textView] _ in
                    UISelectionFeedbackGenerator().selectionChanged()
                    DispatchQueue.main.async {
                        textView?.resignFirstResponder()
                        self?.parent.onOpenLink(target)
                    }
                }
            }
            if url.scheme == "spiti-tag" {
                let tag: String? = {
                    if textItem.range.location < textView.attributedText.length,
                       let pill = textView.attributedText.attribute(.attachment, at: textItem.range.location, effectiveRange: nil) as? SegmentedInlineTagPillAttachment {
                        return pill.tag
                    }
                    return URLComponents(url: url, resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "tag" })?.value
                }()
                guard let tag else { return nil }
                return UIAction { [weak self] _ in
                    UISelectionFeedbackGenerator().selectionChanged()
                    DispatchQueue.main.async {
                        self?.parent.onOpenTag(tag)
                    }
                }
            }
            return defaultAction
        }

        func textView(
            _ textView: UITextView,
            menuConfigurationFor textItem: UITextItem,
            defaultMenu: UIMenu
        ) -> UITextItem.MenuConfiguration? {
            if case .link(let url) = textItem.content,
               url.scheme == "spiti-link" || url.scheme == "spiti-tag" {
                return nil
            }
            return UITextItem.MenuConfiguration(menu: defaultMenu)
        }

        func pointerInteraction(
            _ interaction: UIPointerInteraction,
            regionFor request: UIPointerRegionRequest,
            defaultRegion: UIPointerRegion
        ) -> UIPointerRegion? {
            guard let tv = textView, let pillRect = interactivePillRect(at: request.location, in: tv) else {
                return nil
            }
            return UIPointerRegion(rect: pillRect, identifier: "spiti-inline-pill" as NSString)
        }

        func pointerInteraction(
            _ interaction: UIPointerInteraction,
            styleFor region: UIPointerRegion
        ) -> UIPointerStyle? {
            UIPointerStyle(shape: .roundedRect(region.rect, radius: SegmentedInlinePillRenderer.cornerRadius))
        }

        private func interactivePillRect(at pointInView: CGPoint, in tv: UITextView) -> CGRect? {
            guard tv.attributedText.length > 0 else { return nil }
            let location = CGPoint(
                x: pointInView.x - tv.textContainerInset.left,
                y: pointInView.y - tv.textContainerInset.top
            )
            let charIndex = tv.layoutManager.characterIndex(
                for: location,
                in: tv.textContainer,
                fractionOfDistanceBetweenInsertionPoints: nil
            )
            guard charIndex < tv.attributedText.length else { return nil }

            for idx in [charIndex, max(0, charIndex - 1)] {
                guard idx < tv.attributedText.length else { continue }
                let attachment = tv.attributedText.attribute(.attachment, at: idx, effectiveRange: nil)
                if attachment is SegmentedInlineLinkPillAttachment || attachment is SegmentedInlineTagPillAttachment {
                    let glyphRange = tv.layoutManager.glyphRange(forCharacterRange: NSRange(location: idx, length: 1), actualCharacterRange: nil)
                    let rect = tv.layoutManager.boundingRect(forGlyphRange: glyphRange, in: tv.textContainer)
                    if rect.insetBy(dx: -4, dy: -4).contains(location) {
                        return rect.offsetBy(dx: tv.textContainerInset.left, dy: tv.textContainerInset.top)
                    }
                }
            }

            if !tv.isEditable {
                var effectiveRange = NSRange()
                if tv.attributedText.attribute(.segmentedHashtag, at: charIndex, effectiveRange: &effectiveRange) != nil {
                    let glyphRange = tv.layoutManager.glyphRange(forCharacterRange: effectiveRange, actualCharacterRange: nil)
                    let rect = tv.layoutManager.boundingRect(forGlyphRange: glyphRange, in: tv.textContainer)
                    if rect.insetBy(dx: -4, dy: -4).contains(location) {
                        return rect.offsetBy(dx: tv.textContainerInset.left, dy: tv.textContainerInset.top)
                    }
                }
            }

            return nil
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let tv = textView else { return }
            // In read-only mode, UITextViewDelegate primaryActionFor handles .link pills directly.
            guard tv.isEditable else { return }
            var location = gesture.location(in: tv)
            location.x -= tv.textContainerInset.left
            location.y -= tv.textContainerInset.top

            let charIndex = tv.layoutManager.characterIndex(
                for: location,
                in: tv.textContainer,
                fractionOfDistanceBetweenInsertionPoints: nil
            )
            guard charIndex < tv.attributedText.length else { return }

            // Tap directly on an inline link pill while editing opens the linked note!
            for idx in [charIndex, max(0, charIndex - 1)] {
                guard idx < tv.attributedText.length else { continue }
                if let pill = tv.attributedText.attribute(.attachment, at: idx, effectiveRange: nil) as? SegmentedInlineLinkPillAttachment {
                    let glyphRange = tv.layoutManager.glyphRange(forCharacterRange: NSRange(location: idx, length: 1), actualCharacterRange: nil)
                    let rect = tv.layoutManager.boundingRect(forGlyphRange: glyphRange, in: tv.textContainer).insetBy(dx: -6, dy: -8)
                    if rect.contains(location) {
                        UISelectionFeedbackGenerator().selectionChanged()
                        DispatchQueue.main.async {
                            tv.resignFirstResponder()
                            self.parent.onOpenLink(pill.target)
                        }
                        return
                    }
                }
            }
        }

        // MARK: - Editing & Live Markdown Shortcuts

        private func lineIndex(forCharOffset offset: Int, in string: String) -> Int {
            let prefix = (string as NSString).substring(to: min(offset, (string as NSString).length))
            return prefix.components(separatedBy: "\n").count - 1
        }

        private func lineStartOffset(forLine targetLine: Int) -> Int {
            guard let tv = textView else { return 0 }
            let rawLines = tv.attributedText.string.components(separatedBy: "\n")
            var offset = 0
            for i in 0..<min(targetLine, rawLines.count) {
                offset += (rawLines[i] as NSString).length + 1
            }
            return offset
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            lastReportedActiveState = nil
            parent.onFocusChanged(true)
            reportActiveState()
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            pendingSelectionTask?.cancel()
            pendingSelectionTask = nil
            lastReportedActiveState = nil
            activeAutocompleteTrigger = nil
            autocompletePopover.detach()
            parent.onFocusChanged(false)
            parent.onSourceSelection(nil)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isApplyingInternalEdit else { return }
            let sel = textView.selectedRange
            if sel.length == 0 {
                let idx = lineIndex(forCharOffset: sel.location, in: textView.attributedText.string)
                if idx < lines.count, lines[idx].kind == .bullet {
                    let minPos = lineStartOffset(forLine: idx) + 3
                    if sel.location < minPos && minPos <= textView.attributedText.length {
                        isApplyingInternalEdit = true
                        textView.selectedRange = NSRange(location: minPos, length: 0)
                        textView.typingAttributes = [
                            .font: UIFont.preferredFont(forTextStyle: .body),
                            .foregroundColor: UIColor.label
                        ]
                        isApplyingInternalEdit = false
                    }
                }
                // Keep caret out of read-only bullet link preview runs
                if sel.location < textView.attributedText.length,
                   textView.attributedText.attribute(.segmentedLinkPreview, at: sel.location, effectiveRange: nil) as? Bool == true {
                    var clamped = sel.location
                    while clamped > 0 && textView.attributedText.attribute(.segmentedLinkPreview, at: clamped - 1, effectiveRange: nil) as? Bool == true {
                        clamped -= 1
                    }
                    isApplyingInternalEdit = true
                    textView.selectedRange = NSRange(location: clamped, length: 0)
                    isApplyingInternalEdit = false
                }
            }
            if textView.isFirstResponder {
                scheduleSourceSelectionReport()
            }
            updateAutocomplete(for: textView)
            reportActiveState()
        }

        func handleDeleteAtStart() -> Bool {
            if let first = lines.first, first.kind != .body {
                lines[0].kind = .body
                renderAttributedText(preservingSelection: false, targetCursorLocation: 0)
                syncUp()
                reportActiveState()
                return true
            }
            return parent.onBackspaceAtStart()
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard textView.markedTextRange == nil else { return true }
            if (text == "\n" || text == "\t") && autocompletePopover.isVisible {
                if autocompletePopover.acceptCurrentSelection() {
                    return false
                }
            }
            if text == "\n" {
                let idx = lineIndex(forCharOffset: range.location, in: textView.attributedText.string)
                guard idx < lines.count, !isLiteralLine(idx) else { return true }

                let currentKind = lines[idx].kind

                // Empty bullet Return exits bullet mode
                if currentKind == .bullet && lines[idx].plainTextForExport.trimmingCharacters(in: .whitespaces).isEmpty && lines[idx].segments.allSatisfy({ if case .link = $0 { return false }; return true }) {
                    lines[idx].kind = .body
                    let start = lineStartOffset(forLine: idx)
                    renderAttributedText(preservingSelection: false, targetCursorLocation: start)
                    syncUp()
                    reportActiveState()
                    return false
                }

                // Perform the split natively on the attributed text so inline pills stay intact!
                let mutable = NSMutableAttributedString(attributedString: textView.attributedText)
                let bodyFont = UIFont.preferredFont(forTextStyle: .body)
                let nl = NSAttributedString(string: "\n", attributes: [.font: bodyFont, .foregroundColor: UIColor.label])
                mutable.replaceCharacters(in: range, with: nl)

                isApplyingInternalEdit = true
                textView.attributedText = mutable
                isApplyingInternalEdit = false

                let nextKind: SegmentedProseLineKind = (currentKind == .bullet) ? .bullet : .body
                let nextIndent: String = (currentKind == .bullet) ? lines[idx].bulletIndent : ""
                var extracted = extractLinesFromTextView(textView)
                if idx + 1 < extracted.count {
                    extracted[idx + 1].kind = nextKind
                    extracted[idx + 1].bulletIndent = nextIndent
                }
                lines = extracted
                renderAttributedText(preservingSelection: false)
                let nextCursor = lineStartOffset(forLine: idx + 1) + (nextKind == .bullet ? 3 : 0)
                textView.selectedRange = NSRange(location: min(nextCursor, textView.attributedText.length), length: 0)
                syncUp()
                reportActiveState()
                return false
            }

            // Backspace at start of bullet/heading reverts to body
            if text.isEmpty && range.length == 1 {
                let idx = lineIndex(forCharOffset: range.location, in: textView.attributedText.string)
                let start = lineStartOffset(forLine: idx)
                if idx < lines.count && range.location <= start + 2 {
                    if lines[idx].kind == .bullet || (lines[idx].kind != .body && lines[idx].segments.isEmpty) {
                        lines[idx].kind = .body
                        renderAttributedText(preservingSelection: false, targetCursorLocation: start)
                        syncUp()
                        reportActiveState()
                        return false
                    }
                }
            }

            return true
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isApplyingInternalEdit, textView.markedTextRange == nil else { return }
            lines = extractLinesFromTextView(textView)

            // Check live Markdown typing triggers on the current line
            let idx = min(lineIndex(forCharOffset: textView.selectedRange.location, in: textView.attributedText.string), max(0, lines.count - 1))
            if idx < lines.count, !isLiteralLine(idx),
               lines[idx].segments.count == 1,
               case .text(let raw) = lines[idx].segments[0] {
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                if trimmed == "[]" || trimmed == "- [ ]" || raw.hasPrefix("[] ") || raw.hasPrefix("- [ ] ")
                    || (lines[idx].kind == .bullet && (trimmed == "[ ]" || raw.hasPrefix("[ ] "))) {
                    let itemTitle = raw.replacingOccurrences(of: #"^\s*(-\s*)?\[\s*\]\s*"#, with: "", options: .regularExpression)
                    let before = serialize(Array(lines.prefix(idx)))
                    let after = idx + 1 < lines.count ? serialize(Array(lines.dropFirst(idx + 1))) : ""
                    parent.onSpawnChecklist(before, itemTitle, after)
                    return
                }

                if raw.hasPrefix("### ") {
                    lines[idx].kind = .heading3
                    lines[idx].sourcePrefix = nil
                    lines[idx].segments = [.text(String(raw.dropFirst(4)))]
                    renderAttributedText(preservingSelection: false, targetCursorLocation: lineStartOffset(forLine: idx) + (String(raw.dropFirst(4)) as NSString).length)
                    syncUp()
                    reportActiveState()
                    return
                } else if raw.hasPrefix("## ") {
                    lines[idx].kind = .heading2
                    lines[idx].sourcePrefix = nil
                    lines[idx].segments = [.text(String(raw.dropFirst(3)))]
                    renderAttributedText(preservingSelection: false, targetCursorLocation: lineStartOffset(forLine: idx) + (String(raw.dropFirst(3)) as NSString).length)
                    syncUp()
                    reportActiveState()
                    return
                } else if raw.hasPrefix("# ") {
                    lines[idx].kind = .heading1
                    lines[idx].sourcePrefix = nil
                    lines[idx].segments = [.text(String(raw.dropFirst(2)))]
                    renderAttributedText(preservingSelection: false, targetCursorLocation: lineStartOffset(forLine: idx) + (String(raw.dropFirst(2)) as NSString).length)
                    syncUp()
                    reportActiveState()
                    return
                } else if raw.hasPrefix("* ") || raw.hasPrefix("- ") {
                    lines[idx].kind = .bullet
                    lines[idx].sourcePrefix = nil
                    lines[idx].segments = [.text(String(raw.dropFirst(2)))]
                    renderAttributedText(preservingSelection: false, targetCursorLocation: lineStartOffset(forLine: idx) + 3 + (String(raw.dropFirst(2)) as NSString).length)
                    syncUp()
                    reportActiveState()
                    return
                }
            }

            syncUp()
            updateAutocomplete(for: textView)
            reportActiveState()
        }

        // MARK: - Programmatic Actions

        func perform(action: SegmentedProseAction) {
            guard let tv = textView else { return }
            let idx = min(lineIndex(forCharOffset: tv.selectedRange.location, in: tv.attributedText.string), max(0, lines.count - 1))
            guard idx < lines.count, !isLiteralLine(idx), tv.markedTextRange == nil else { return }

            switch action {
            case .none:
                break

            case .setHeading(let level):
                lines[idx].sourcePrefix = nil
                switch level {
                case .h1: lines[idx].kind = lines[idx].kind == .heading1 ? .body : .heading1
                case .h2: lines[idx].kind = lines[idx].kind == .heading2 ? .body : .heading2
                case .h3: lines[idx].kind = lines[idx].kind == .heading3 ? .body : .heading3
                case .body: lines[idx].kind = .body
                }
                renderAttributedText(preservingSelection: true)
                syncUp()
                reportActiveState()

            case .toggleBold:
                let sel = tv.selectedRange
                let bodyFont = UIFont.preferredFont(forTextStyle: .body)
                let boldFont = UIFont.boldSystemFont(ofSize: bodyFont.pointSize)
                if sel.length > 0, sel.location + sel.length <= tv.attributedText.length {
                    let mutable = NSMutableAttributedString(attributedString: tv.attributedText)
                    var allBold = true
                    mutable.enumerateAttribute(.segmentedBold, in: sel, options: []) { val, _, _ in
                        if val as? Bool != true { allBold = false }
                    }
                    let nextBold = !allBold
                    mutable.addAttribute(.segmentedBold, value: nextBold, range: sel)
                    mutable.addAttribute(.font, value: nextBold ? boldFont : bodyFont, range: sel)
                    isApplyingInternalEdit = true
                    tv.attributedText = mutable
                    tv.selectedRange = sel
                    isApplyingInternalEdit = false
                    lines = extractLinesFromTextView(tv)
                    syncUp()
                    reportActiveState()
                } else {
                    let isCurrentlyBold = (tv.typingAttributes[.segmentedBold] as? Bool) == true
                    tv.typingAttributes[.segmentedBold] = !isCurrentlyBold
                    tv.typingAttributes[.font] = !isCurrentlyBold ? boldFont : bodyFont
                }

            case .toggleBullet:
                lines[idx].sourcePrefix = nil
                let wasBullet = lines[idx].kind == .bullet
                lines[idx].kind = wasBullet ? .body : .bullet
                let lineStart = lineStartOffset(forLine: idx)
                let newCursor: Int
                if wasBullet {
                    newCursor = max(lineStart, tv.selectedRange.location - 3)
                } else {
                    newCursor = max(lineStart + 3, tv.selectedRange.location + 3)
                }
                renderAttributedText(preservingSelection: false, targetCursorLocation: newCursor)
                syncUp()
                reportActiveState()

            case .convertLineToChecklist:
                let itemTitle = lines[idx].markdownBodyForExport.trimmingCharacters(in: .whitespacesAndNewlines)
                let before = serialize(Array(lines.prefix(idx)))
                let after = idx + 1 < lines.count ? serialize(Array(lines.dropFirst(idx + 1))) : ""
                parent.onSpawnChecklist(before, itemTitle, after)

            case .createPageFromSelection:
                let sel = tv.selectedRange
                if sel.length > 0, sel.location + sel.length <= tv.attributedText.length {
                    let selectedText = (tv.attributedText.string as NSString)
                        .substring(with: sel)
                        .replacingOccurrences(of: "\u{FFFC}", with: "")
                        .replacingOccurrences(of: "^•\\s*", with: "", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !selectedText.isEmpty, let relLink = parent.onPromoteLine(selectedText) else { return }

                    // Replace ONLY the selected range with an inline link pill — keeping the rest of the sentence intact!
                    let pill = SegmentedInlineLinkPillAttachment(
                        target: relLink,
                        displayTitle: selectedText,
                        icon: nil,
                        usesWikilink: true,
                        tintColor: parent.accentUIColor,
                        traitCollection: tv.traitCollection
                    )
                    let mutable = NSMutableAttributedString(attributedString: tv.attributedText)
                    mutable.replaceCharacters(in: sel, with: NSAttributedString(attachment: pill))
                    isApplyingInternalEdit = true
                    tv.attributedText = mutable
                    isApplyingInternalEdit = false

                    lines = extractLinesFromTextView(tv)
                    renderAttributedText(preservingSelection: false)
                    syncUp()
                    tv.resignFirstResponder()
                    parent.onOpenLink(relLink)
                    return
                }

                // No selection: if the line is a single link, open it; otherwise promote whole line to a pill
                if lines[idx].segments.count == 1, case .link(let target, _, _, _) = lines[idx].segments[0] {
                    tv.resignFirstResponder()
                    parent.onOpenLink(target)
                    return
                }
                let title = lines[idx].plainTextForExport.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, let relLink = parent.onPromoteLine(title) else { return }
                lines[idx].segments = [.link(target: relLink, fallbackLabel: title, explicitAlias: nil, usesWikilink: true)]
                renderAttributedText(preservingSelection: false)
                syncUp()
                tv.resignFirstResponder()
                parent.onOpenLink(relLink)
            }
        }
    }
}

/// Maps UITextView positions to the Markdown it displays, including hidden formatting and inline attachments.
private struct ProseOffsetMap {
    let source: String
    let rendered: String
    private let isIdentity: Bool
    private let identityLength: Int
    private let toSource: [Int]
    private let toDisplay: [Int]

    init(source: String, rendered: String) {
        self.source = source
        self.rendered = rendered
        if source == rendered {
            self.isIdentity = true
            self.identityLength = source.utf16.count
            self.toSource = []
            self.toDisplay = []
            return
        }
        self.isIdentity = false
        self.identityLength = 0
        let raw = Array(source.utf16)
        let display = Array(rendered.utf16)
        let difference = display.difference(from: raw)
        var removed: Set<Int> = []
        var inserted: Set<Int> = []
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var toSource = Array(repeating: raw.count, count: display.count + 1)
        var toDisplay = Array(repeating: display.count, count: raw.count + 1)
        var i = 0
        var j = 0
        while i < raw.count || j < display.count {
            if removed.contains(i) {
                toDisplay[i] = j
                i += 1
            } else if inserted.contains(j) {
                toSource[j] = i
                j += 1
            } else {
                toSource[j] = i
                toDisplay[i] = j
                i += 1
                j += 1
            }
        }
        self.toSource = toSource
        self.toDisplay = toDisplay
    }

    func displayOffset(_ offset: Int) -> Int {
        if isIdentity { return max(0, min(offset, identityLength)) }
        return toDisplay[max(0, min(offset, toDisplay.count - 1))]
    }

    func sourceOffset(_ offset: Int) -> Int {
        if isIdentity { return max(0, min(offset, identityLength)) }
        return toSource[max(0, min(offset, toSource.count - 1))]
    }
}
