import UIKit

@MainActor
final class MarkdownTextView: UITextView {
    var boldCommand: (() -> Void)?
    var bulletCommand: (() -> Void)?
    var checklistCommand: (() -> Void)?

    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + [
            UIKeyCommand(title: "Bold", action: #selector(formatBold), input: "b", modifierFlags: .command),
            UIKeyCommand(title: "Bulleted List", action: #selector(formatBullets), input: "8", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Checklist", action: #selector(formatChecklist), input: "7", modifierFlags: [.command, .shift]),
        ]
    }

    @objc private func formatBold() { boldCommand?() }
    @objc private func formatBullets() { bulletCommand?() }
    @objc private func formatChecklist() { checklistCommand?() }
}

// MARK: - Single-File Markdown Presentation (TextKit 1 NSLayoutManager)

@MainActor
final class MarkdownPresentation: NSObject, @preconcurrency NSLayoutManagerDelegate {
    struct LinkSpan: Equatable {
        let fullRange: NSRange
        let labelRange: NSRange
        let target: String
        let isExternal: Bool
        let lineLocation: Int
    }

    struct ImageSpan: Equatable {
        let fullRange: NSRange
        let lineRange: NSRange
        let alt: String
        let target: String
        let resolvedAssetPath: String?
        let displayHeight: CGFloat
    }

    enum ParsedLink {
        case noteOrExternal(sourcePath: String, target: String, isExternal: Bool)
        case tag(String)
    }

    private(set) var document = NoteMarkdown("")
    private(set) var linkSpans: [LinkSpan] = []
    private(set) var linkIcons: [Int: String] = [:]
    private(set) var imageSpans: [ImageSpan] = []
    private var hidden = IndexSet()
    private var lastFont: UIFont?
    private var lastFocusedListLine: Int?
    private var lastSourcePath: String = ""
    private var lastAssetTick: Int = -1
    private var lastLayoutWidth: CGFloat = 0
    private var lastIconsByPath: [String: String] = [:]

    private static let markdownImageRegex = try! NSRegularExpression(pattern: #"!\[([^\[\]\r\n]*)\]\(([^)\r\n]+)\)"#)
    private static let markdownLinkRegex = try! NSRegularExpression(pattern: #"(?<!\!)\[([^\[\]\r\n]+)\]\(([^)\r\n]+)\)"#)
    private static let bareFileLinkRegex = try! NSRegularExpression(pattern: #"(?<!\])\[([^\[\]\r\n]+\.md)\](?!\()"#, options: .caseInsensitive)

    static let linkColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.48, green: 0.68, blue: 1.0, alpha: 1)
            : UIColor(red: 0.16, green: 0.25, blue: 0.72, alpha: 1)
    }

    static let hashtagColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.42, green: 0.80, blue: 0.72, alpha: 1)
            : UIColor(red: 0.04, green: 0.45, blue: 0.40, alpha: 1)
    }

    static let secondaryTextColor = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.72, alpha: 1) : UIColor(white: 0.36, alpha: 1)
    }

    static func bulletPointSize(for font: UIFont) -> CGFloat {
        min(18, max(8, round(font.pointSize * 0.46)))
    }

    static func gutterWidth(for kind: NoteMarkdown.ListKind, font: UIFont) -> CGFloat {
        switch kind {
        case .bullet:
            return max(24, round(bulletPointSize(for: font) * 2.1))
        case .checklist:
            return max(34, ceil(font.pointSize * 1.85))
        case .ordered:
            return max(26, ceil(font.pointSize * 1.6))
        }
    }

    static func indentWidth(for level: Int) -> CGFloat {
        CGFloat(min(max(0, level), 6)) * 22
    }

    static func makeLinkURL(sourcePath: String, target: String, isExternal: Bool) -> URL? {
        if isExternal, let url = URL(string: target) {
            return url
        }
        var components = URLComponents()
        components.scheme = "spiti-note-link"
        components.host = "open"
        components.queryItems = [
            URLQueryItem(name: "source", value: sourcePath),
            URLQueryItem(name: "target", value: target),
        ]
        return components.url
    }

    static func parseLinkURL(_ url: URL) -> (sourcePath: String, target: String, isExternal: Bool)? {
        if url.scheme == "spiti-note-link" {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let items = components.queryItems,
                  let source = items.first(where: { $0.name == "source" })?.value,
                  let target = items.first(where: { $0.name == "target" })?.value else {
                return nil
            }
            return (source, target, false)
        }
        return ("", url.absoluteString, true)
    }

    static func makeTagURL(_ tag: String) -> URL? {
        var components = URLComponents()
        components.scheme = "spiti-note-tag"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "tag", value: tag)]
        return components.url
    }

    static func parseURL(_ url: URL) -> ParsedLink? {
        if url.scheme == "spiti-note-tag" {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let tag = components.queryItems?.first(where: { $0.name == "tag" })?.value,
                  !tag.isEmpty else { return nil }
            return .tag(tag)
        }
        if let link = parseLinkURL(url) {
            return .noteOrExternal(sourcePath: link.sourcePath, target: link.target, isExternal: link.isExternal)
        }
        return nil
    }

    func update(
        _ textView: UITextView,
        sourcePath: String,
        focusedListLine: Int?,
        iconsByPath: [String: String] = [:],
        assetTick: Int = 0,
        imageProvider: ((String) -> UIImage?)? = nil
    ) {
        guard textView.markedTextRange == nil else { return }
        let text = textView.text ?? ""
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: textView.traitCollection)
        let titleFont = Self.boldFont(for: .title1, compatibleWith: textView.traitCollection)
        let availableWidth = max(200, textView.bounds.width - textView.textContainerInset.left - textView.textContainerInset.right)
        let changed = !document.source.utf16Equals(text)
        guard changed || lastFont != font || lastFocusedListLine != focusedListLine || lastSourcePath != sourcePath || lastAssetTick != assetTick || lastIconsByPath != iconsByPath || abs(lastLayoutWidth - availableWidth) > 2 else {
            updateTypingAttributes(in: textView, bodyFont: font, titleFont: titleFont)
            return
        }
        if changed { document = NoteMarkdown(text) }
        lastFont = font
        lastFocusedListLine = focusedListLine
        lastSourcePath = sourcePath
        lastAssetTick = assetTick
        lastLayoutWidth = availableWidth
        lastIconsByPath = iconsByPath

        let nsText = text as NSString
        let allRange = NSRange(location: 0, length: nsText.length)
        let mentionRanges = document.mentionSpans.map(\.range)
        let codeRanges = document.codeSpans.map(\.range)
        var detectedLinks: [LinkSpan] = []
        var detectedImages: [ImageSpan] = []

        func overlapsMentionOrCode(_ range: NSRange) -> Bool {
            mentionRanges.contains { NSIntersectionRange($0, range).length > 0 }
                || codeRanges.contains { NSIntersectionRange($0, range).length > 0 }
        }

        for match in Self.markdownImageRegex.matches(in: text, range: allRange) where !overlapsMentionOrCode(match.range) {
            let altRange = match.range(at: 1)
            let targetRange = match.range(at: 2)
            let alt = altRange.location != NSNotFound ? nsText.substring(with: altRange) : "Photo"
            let target = nsText.substring(with: targetRange).trimmingCharacters(in: .whitespaces)
            let resolved = WorkspacePath.resolveAssetLink(target, from: sourcePath)
            let lineRange = nsText.lineRange(for: NSRange(location: match.range.location, length: 0))
            let displayHeight: CGFloat
            if let resolved, let image = imageProvider?(resolved), image.size.width > 0, image.size.height > 0 {
                let ratio = image.size.height / image.size.width
                displayHeight = min(260, max(120, round(availableWidth * ratio)))
            } else {
                displayHeight = 140
            }
            detectedImages.append(ImageSpan(
                fullRange: match.range,
                lineRange: lineRange,
                alt: alt.isEmpty ? "Photo" : alt,
                target: target,
                resolvedAssetPath: resolved,
                displayHeight: displayHeight
            ))
        }
        imageSpans = detectedImages

        func overlapsImage(_ range: NSRange) -> Bool {
            detectedImages.contains { NSIntersectionRange($0.fullRange, range).length > 0 }
        }

        for match in Self.markdownLinkRegex.matches(in: text, range: allRange) where !overlapsMentionOrCode(match.range) && !overlapsImage(match.range) {
            let labelRange = match.range(at: 1)
            let targetRange = match.range(at: 2)
            let target = nsText.substring(with: targetRange).trimmingCharacters(in: .whitespaces)
            guard !target.hasPrefix("household-member:") else { continue }
            let lower = target.lowercased()
            let isExternal = lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:")
            let lineRange = nsText.lineRange(for: NSRange(location: match.range.location, length: 0))
            detectedLinks.append(LinkSpan(
                fullRange: match.range,
                labelRange: labelRange,
                target: target,
                isExternal: isExternal,
                lineLocation: lineRange.location
            ))
        }
        for match in Self.bareFileLinkRegex.matches(in: text, range: allRange) where !overlapsMentionOrCode(match.range) && !overlapsImage(match.range) {
            guard !detectedLinks.contains(where: { NSIntersectionRange($0.fullRange, match.range).length > 0 }) else { continue }
            let targetRange = match.range(at: 1)
            let target = nsText.substring(with: targetRange).trimmingCharacters(in: .whitespaces)
            let lineRange = nsText.lineRange(for: NSRange(location: match.range.location, length: 0))
            detectedLinks.append(LinkSpan(
                fullRange: match.range,
                labelRange: targetRange,
                target: target,
                isExternal: false,
                lineLocation: lineRange.location
            ))
        }
        linkSpans = detectedLinks
        linkIcons = Dictionary(detectedLinks.compactMap { link -> (Int, String)? in
            guard let path = WorkspacePath.resolveLink(link.target, from: sourcePath),
                  let emoji = iconsByPath[path.lowercased()] else { return nil }
            return (link.fullRange.location, emoji)
        }, uniquingKeysWith: { first, _ in first })

        var suppressed = IndexSet()
        for span in document.boldSpans + document.italicSpans + document.mentionSpans {
            let label = span.range(at: 1)
            suppressed.insert(integersIn: span.range.location..<label.location)
            suppressed.insert(integersIn: NSMaxRange(label)..<NSMaxRange(span.range))
        }
        for image in imageSpans {
            // Keep 1 leading character (`!`) as invisible anchor so layoutManager keeps a line fragment for the image card.
            if image.fullRange.length > 1 {
                suppressed.insert(integersIn: (image.fullRange.location + 1)..<NSMaxRange(image.fullRange))
            }
        }
        for link in linkSpans {
            if link.labelRange.location > link.fullRange.location {
                // An icon uses the existing opening bracket as its layout anchor.
                let start = link.fullRange.location + (linkIcons[link.fullRange.location] == nil ? 0 : 1)
                suppressed.insert(integersIn: start..<link.labelRange.location)
            }
            if NSMaxRange(link.labelRange) < NSMaxRange(link.fullRange) {
                suppressed.insert(integersIn: NSMaxRange(link.labelRange)..<NSMaxRange(link.fullRange))
            }
        }
        for heading in document.headings {
            suppressed.insert(integersIn: heading.marker.location..<NSMaxRange(heading.marker))
        }
        for item in document.listItems {
            switch item.kind {
            case .bullet, .checklist:
                if item.indent.length > 0 {
                    suppressed.insert(integersIn: item.indent.location..<NSMaxRange(item.indent))
                }
                if item.prefix.length > 1 {
                    suppressed.insert(integersIn: (item.prefix.location + 1)..<NSMaxRange(item.prefix))
                }
            case .ordered:
                if item.indent.length > 0 {
                    suppressed.insert(integersIn: item.indent.location..<NSMaxRange(item.indent))
                }
            }
        }

        let hiddenChanged = hidden != suppressed
        hidden = suppressed

        let storage = textView.textStorage
        let full = NSRange(location: 0, length: storage.length)
        if storage.length > 0 {
            let monoBody = UIFont.monospacedSystemFont(ofSize: max(13, font.pointSize * 0.92), weight: .regular)
            let bodyParagraph = NSMutableParagraphStyle()
            bodyParagraph.lineSpacing = 4
            bodyParagraph.paragraphSpacing = 6

            storage.beginEditing()
            storage.addAttributes([
                .font: font,
                .foregroundColor: UIColor.label,
                .paragraphStyle: bodyParagraph,
            ], range: full)
            storage.removeAttribute(.kern, range: full)
            storage.removeAttribute(.strikethroughStyle, range: full)
            storage.removeAttribute(.strikethroughColor, range: full)
            storage.removeAttribute(.backgroundColor, range: full)
            storage.removeAttribute(.underlineStyle, range: full)
            storage.removeAttribute(.link, range: full)

            if let titleRange = document.titleLine, NSMaxRange(titleRange) <= storage.length {
                let titleParagraph = NSMutableParagraphStyle()
                titleParagraph.lineSpacing = 3
                titleParagraph.paragraphSpacing = 10
                storage.addAttributes([
                    .font: titleFont,
                    .paragraphStyle: titleParagraph,
                ], range: titleRange)
            }

            for heading in document.headings where NSMaxRange(heading.line) <= storage.length {
                let headingStyle: UIFont.TextStyle
                switch heading.level {
                case 1: headingStyle = .title1
                case 2: headingStyle = .title2
                default: headingStyle = .title3
                }
                let headingFont = Self.boldFont(for: headingStyle, compatibleWith: textView.traitCollection)
                let headingParagraph = NSMutableParagraphStyle()
                headingParagraph.lineSpacing = 3
                headingParagraph.paragraphSpacing = 8
                storage.addAttributes([
                    .font: headingFont,
                    .paragraphStyle: headingParagraph,
                ], range: heading.line)
            }

            for span in document.boldSpans where NSMaxRange(span.range) <= storage.length {
                let target = span.range(at: 1)
                let base = storage.attribute(.font, at: target.location, effectiveRange: nil) as? UIFont ?? font
                storage.addAttribute(.font, value: Self.fontWithTraits(.traitBold, base: base), range: target)
            }
            for span in document.italicSpans where NSMaxRange(span.range) <= storage.length {
                let target = span.range(at: 1)
                let base = storage.attribute(.font, at: target.location, effectiveRange: nil) as? UIFont ?? font
                storage.addAttribute(.font, value: Self.fontWithTraits(.traitItalic, base: base), range: target)
            }
            for span in document.codeSpans where NSMaxRange(span.range) <= storage.length {
                storage.addAttributes([
                    .font: monoBody,
                    .backgroundColor: UIColor.tertiarySystemFill,
                ], range: span.range)
            }
            for span in document.mentionSpans where NSMaxRange(span.range) <= storage.length {
                storage.addAttribute(.foregroundColor, value: UIColor.spitiAccent, range: span.range(at: 1))
            }

            for item in document.listItems where NSMaxRange(item.line) <= storage.length {
                let indent = Self.indentWidth(for: item.indentLevel)
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = 4
                paragraph.paragraphSpacing = 8
                paragraph.firstLineHeadIndent = indent
                // Reserve space on the far right when the cursor is on this list item so text never overlaps the right caret.
                if focusedListLine == item.line.location {
                    paragraph.tailIndent = -36
                }

                switch item.kind {
                case .bullet, .checklist:
                    let gutter = Self.gutterWidth(for: item.kind, font: font)
                    paragraph.headIndent = indent + gutter
                    storage.addAttribute(.paragraphStyle, value: paragraph, range: item.line)
                    storage.addAttribute(.foregroundColor, value: UIColor.clear, range: item.prefix)

                    let anchorRange = NSRange(location: item.prefix.location, length: 1)
                    let anchorChar = document.source.substring(with: anchorRange) as NSString
                    let anchorWidth = anchorChar.size(withAttributes: [.font: font]).width
                    let kern = max(0, gutter - anchorWidth)
                    if kern > 0 {
                        storage.addAttribute(.kern, value: kern, range: anchorRange)
                    }

                    if case .checklist(true) = item.kind, item.content.length > 0 {
                        storage.addAttributes([
                            .foregroundColor: Self.secondaryTextColor,
                            .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                            .strikethroughColor: UIColor.tertiaryLabel,
                        ], range: item.content)
                    }

                case .ordered:
                    let prefixString = document.source.substring(with: item.prefix) as NSString
                    let prefixWidth = max(Self.gutterWidth(for: item.kind, font: font),
                                          ceil(prefixString.size(withAttributes: [.font: font]).width))
                    paragraph.headIndent = indent + prefixWidth
                    storage.addAttribute(.paragraphStyle, value: paragraph, range: item.line)
                    storage.addAttribute(.foregroundColor, value: Self.secondaryTextColor, range: item.marker)
                }
            }

            for link in linkSpans where NSMaxRange(link.labelRange) <= storage.length {
                if let emoji = linkIcons[link.fullRange.location] {
                    let location = link.fullRange.location
                    let face = storage.attribute(.font, at: location, effectiveRange: nil) as? UIFont ?? font
                    let width = ((emoji + " ") as NSString).size(withAttributes: [.font: face]).width
                    let bracketWidth = ("[" as NSString).size(withAttributes: [.font: face]).width
                    storage.addAttributes([.foregroundColor: UIColor.clear, .kern: width - bracketWidth],
                                          range: NSRange(location: location, length: 1))
                }
                let isCheckedItem: Bool = {
                    guard let item = document.listItems.first(where: { $0.line.location == link.lineLocation }),
                          case .checklist(true) = item.kind else { return false }
                    return true
                }()
                if let url = Self.makeLinkURL(sourcePath: sourcePath, target: link.target, isExternal: link.isExternal) {
                    storage.addAttribute(.link, value: url, range: link.labelRange)
                }
                if !isCheckedItem {
                    storage.addAttributes([
                        .foregroundColor: Self.linkColor,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                    ], range: link.labelRange)
                }
            }

            // Style inline #hashtags across the note body and make them tappable to filter/search.
            for (tagRange, tag) in WorkspaceHashtags.spans(in: text) where NSMaxRange(tagRange) <= storage.length {
                let overlapsLink = linkSpans.contains { NSIntersectionRange($0.fullRange, tagRange).length > 0 }
                let overlapsImg = imageSpans.contains { NSIntersectionRange($0.fullRange, tagRange).length > 0 }
                guard !overlapsLink, !overlapsImg else { continue }
                if let url = Self.makeTagURL(tag) {
                    storage.addAttribute(.link, value: url, range: tagRange)
                }
                let base = storage.attribute(.font, at: tagRange.location, effectiveRange: nil) as? UIFont ?? font
                storage.addAttributes([
                    .foregroundColor: Self.hashtagColor,
                    .font: Self.fontWithTraits(.traitBold, base: base),
                ], range: tagRange)
            }

            // Reserve vertical layout space for inline Markdown images without mutating UTF-16 text.
            for img in imageSpans where NSMaxRange(img.lineRange) <= storage.length {
                let paragraph = NSMutableParagraphStyle()
                paragraph.paragraphSpacingBefore = 6
                paragraph.paragraphSpacing = max(8, img.displayHeight - font.lineHeight + 14)
                storage.addAttributes([
                    .foregroundColor: UIColor.clear,
                    .paragraphStyle: paragraph,
                ], range: img.fullRange)
                storage.addAttribute(.paragraphStyle, value: paragraph, range: img.lineRange)
            }

            storage.endEditing()
            if hiddenChanged {
                textView.layoutManager.invalidateGlyphs(forCharacterRange: full, changeInLength: 0, actualCharacterRange: nil)
                textView.layoutManager.invalidateLayout(forCharacterRange: full, actualCharacterRange: nil)
            }
        }

        textView.linkTextAttributes = [
            .foregroundColor: Self.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ]
        updateTypingAttributes(in: textView, bodyFont: font, titleFont: titleFont)
    }

    func normalizedSelection(_ selection: NSRange) -> NSRange {
        guard selection.length == 0 else { return selection }
        let base = document.normalizedSelection(selection)
        guard base.length == 0 else { return base }
        let loc = base.location
        if let link = linkSpans.first(where: { loc > $0.fullRange.location && loc < NSMaxRange($0.fullRange) }) {
            if loc < link.labelRange.location {
                return NSRange(location: link.labelRange.location, length: 0)
            }
            if loc > NSMaxRange(link.labelRange) {
                return NSRange(location: NSMaxRange(link.labelRange), length: 0)
            }
        }
        return base
    }

    func updateTypingAttributes(in textView: UITextView, bodyFont: UIFont? = nil, titleFont: UIFont? = nil) {
        let font = bodyFont ?? UIFont.preferredFont(forTextStyle: .body, compatibleWith: textView.traitCollection)
        let title = titleFont ?? Self.boldFont(for: .title1, compatibleWith: textView.traitCollection)
        let selection = textView.selectedRange
        let isEmpty = (textView.text ?? "").isEmpty

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        paragraph.paragraphSpacing = 6

        if isEmpty {
            let titleParagraph = NSMutableParagraphStyle()
            titleParagraph.lineSpacing = 3
            titleParagraph.paragraphSpacing = 10
            textView.typingAttributes = [
                .font: title,
                .foregroundColor: UIColor.label,
                .paragraphStyle: titleParagraph,
            ]
            return
        }

        if let titleRange = document.titleLine,
           selection.location >= titleRange.location && selection.location <= NSMaxRange(titleRange) {
            let titleParagraph = NSMutableParagraphStyle()
            titleParagraph.lineSpacing = 3
            titleParagraph.paragraphSpacing = 10
            textView.typingAttributes = [
                .font: title,
                .foregroundColor: UIColor.label,
                .paragraphStyle: titleParagraph,
            ]
            return
        }

        let formats = document.activeFormats(at: selection)
        let activeFont = formats.isBold ? Self.fontWithTraits(.traitBold, base: font) : font
        textView.typingAttributes = [
            .font: activeFont,
            .foregroundColor: UIColor.label,
            .paragraphStyle: paragraph,
        ]
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes: UnsafePointer<Int>, font: UIFont, forGlyphRange range: NSRange) -> Int {
        guard !hidden.isEmpty else { return 0 }
        var modified = Array(UnsafeBufferPointer(start: properties, count: range.length))
        var changed = false
        for offset in 0..<range.length where hidden.contains(characterIndexes[offset]) {
            modified[offset].insert(.null)
            changed = true
        }
        guard changed else { return 0 }
        modified.withUnsafeBufferPointer {
            if let properties = $0.baseAddress {
                layoutManager.setGlyphs(glyphs, properties: properties, characterIndexes: characterIndexes,
                                        font: font, forGlyphRange: range)
            }
        }
        return range.length
    }

    private static func boldFont(for style: UIFont.TextStyle, compatibleWith traits: UITraitCollection) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
        return fontWithTraits(.traitBold, base: base)
    }

    private static func fontWithTraits(_ traits: UIFontDescriptor.SymbolicTraits, base: UIFont) -> UIFont {
        let combined = base.fontDescriptor.symbolicTraits.union(traits)
        guard let descriptor = base.fontDescriptor.withSymbolicTraits(combined) else { return base }
        return UIFont(descriptor: descriptor, size: base.pointSize)
    }
}

// MARK: - Single-TextView Gutter Overlay (Bullets, Checkboxes, Focused Right Caret, Drop Line)

@MainActor
final class MarkdownGutter: UIView {
    struct ListLineHit {
        let lineLocation: Int
        let blockIndex: Int
        let displayText: String
        let markerRect: CGRect
        let lineRect: CGRect
        let textStartX: CGFloat
    }

    var onToggleChecklist: ((Int) -> Void)?
    var onTapFocusedCaret: ((Int) -> Void)?
    var onTapImage: ((String, String) -> Void)?

    private var checkboxButtons: [Int: UIButton] = [:]
    private var imageCardButtons: [Int: UIButton] = [:]
    private var imageCardPaths: [Int: (path: String, alt: String)] = [:]
    private let trailingCaretButton = UIButton(type: .system)
    private var activeCaretLineLocation: Int?
    private var bulletMarkers: [(center: CGPoint, isLinked: Bool)] = []
    private(set) var visibleListHits: [ListLineHit] = []

    private var cachedBulletSize: CGFloat = 0
    private var cachedBulletImage: UIImage?
    private var cachedCheckSize: CGFloat = 0
    private var cachedCheckedImage: UIImage?
    private var cachedUncheckedImage: UIImage?
    private var cachedCaretSize: CGFloat = 0
    private var cachedCaretImage: UIImage?
    private let haptic = UISelectionFeedbackGenerator()
    private let dropIndicator = UIView()

    private static let uncheckedTint = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.65, alpha: 1) : UIColor(white: 0.42, alpha: 1)
    }

    init() {
        super.init(frame: .zero)
        isOpaque = false
        clipsToBounds = true
        isAccessibilityElement = false

        trailingCaretButton.tintColor = MarkdownPresentation.secondaryTextColor
        trailingCaretButton.isHidden = true
        trailingCaretButton.accessibilityIdentifier = "list-item-caret"
        trailingCaretButton.addAction(UIAction { [weak self] _ in
            guard let self, let lineLoc = self.activeCaretLineLocation else { return }
            self.haptic.selectionChanged()
            self.onTapFocusedCaret?(lineLoc)
        }, for: .touchUpInside)
        addSubview(trailingCaretButton)

        dropIndicator.backgroundColor = .spitiAccent
        dropIndicator.layer.cornerRadius = 1.5
        dropIndicator.isHidden = true
        dropIndicator.isUserInteractionEnabled = false
        addSubview(dropIndicator)
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    func showDropIndicator(atY y: CGFloat, leadingX: CGFloat) {
        let width = max(40, bounds.width - leadingX - 20)
        dropIndicator.frame = CGRect(x: leadingX, y: y - 1.5, width: width, height: 3)
        dropIndicator.isHidden = false
        bringSubviewToFront(dropIndicator)
    }

    func hideDropIndicator() {
        dropIndicator.isHidden = true
    }

    func hitTestListGutter(at pointInSelf: CGPoint) -> ListLineHit? {
        visibleListHits.first { hit in
            pointInSelf.y >= hit.lineRect.minY - 6
                && pointInSelf.y <= hit.lineRect.maxY + 6
                && pointInSelf.x < hit.textStartX
        }
    }

    private var visibleLinkIcons: [(emoji: String, origin: CGPoint, font: UIFont)] = []

    func update(
        document: NoteMarkdown,
        blocks: [MarkdownBlock],
        linkIcons: [Int: String],
        imageSpans: [MarkdownPresentation.ImageSpan] = [],
        imageProvider: ((String) -> UIImage?)? = nil,
        focusedListLine: Int?,
        in textView: UITextView
    ) {
        var visibleCheckboxes: Set<Int> = []
        var visibleImages: Set<Int> = []
        bulletMarkers.removeAll()
        visibleListHits.removeAll()
        visibleLinkIcons.removeAll()
        var foundCaretTarget = false

        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: textView.traitCollection)
        ensureSymbolImages(for: font)

        let blockByLineLoc: [Int: (index: Int, block: MarkdownBlock)] = Dictionary(
            blocks.enumerated().map { ($0.element.rawRange.location, ($0.offset, $0.element)) },
            uniquingKeysWith: { first, _ in first }
        )

        if (!document.listItems.isEmpty || !linkIcons.isEmpty) && !textView.bounds.isEmpty {
            let layout = textView.layoutManager
            let container = textView.textContainer
            let inset = textView.textContainerInset
            layout.ensureLayout(for: container)

            let visibleBounds = textView.bounds.offsetBy(dx: -inset.left, dy: -inset.top)
            let glyphs = layout.glyphRange(forBoundingRect: visibleBounds, in: container)
            let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)

            for (location, emoji) in linkIcons where NSLocationInRange(location, characters) {
                let glyph = layout.glyphIndexForCharacter(at: location)
                guard glyph < layout.numberOfGlyphs else { continue }
                let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let glyphOrigin = layout.location(forGlyphAt: glyph)
                let face = textView.textStorage.attribute(.font, at: location, effectiveRange: nil) as? UIFont ?? font
                let origin = CGPoint(x: fragment.minX + glyphOrigin.x + inset.left,
                                     y: fragment.minY + glyphOrigin.y + inset.top - face.ascender)
                visibleLinkIcons.append((emoji, textView.convert(origin, to: self), face))
            }

            for item in document.listItems where NSIntersectionRange(item.line, characters).length > 0 {
                let glyphIndex = layout.glyphIndexForCharacter(at: item.prefix.location)
                guard glyphIndex < layout.numberOfGlyphs else { continue }
                let lineRect = layout.lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: nil)
                let indent = MarkdownPresentation.indentWidth(for: item.indentLevel)
                let markerStartX = inset.left + container.lineFragmentPadding + indent
                let gutterWidth = MarkdownPresentation.gutterWidth(for: item.kind, font: font)
                let textStartX = markerStartX + gutterWidth

                let opticalCenterY = lineRect.minY + font.ascender - font.capHeight * 0.46
                let lineOriginInSelf = textView.convert(CGPoint(x: 0, y: lineRect.minY + inset.top), to: self)
                let overlayLineRect = CGRect(x: 0, y: lineOriginInSelf.y, width: bounds.width, height: lineRect.height)

                let matchedBlock = blockByLineLoc[item.line.location]
                let displayLabel = matchedBlock?.block.displayText ?? item.label
                let isLinked = matchedBlock?.block.linkTarget != nil

                if let matchedBlock {
                    visibleListHits.append(ListLineHit(
                        lineLocation: item.line.location,
                        blockIndex: matchedBlock.index,
                        displayText: displayLabel,
                        markerRect: CGRect(x: markerStartX, y: lineOriginInSelf.y, width: gutterWidth, height: lineRect.height),
                        lineRect: overlayLineRect,
                        textStartX: textStartX
                    ))
                }

                // Far-right `>` caret on the focused bullet or checkbox item when it has text.
                let isBulletOrChecklist: Bool = {
                    switch item.kind {
                    case .bullet, .checklist: return true
                    case .ordered: return false
                    }
                }()
                if isBulletOrChecklist,
                   focusedListLine == item.line.location,
                   !displayLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let centerY = textView.convert(CGPoint(x: 0, y: opticalCenterY + inset.top), to: self).y
                    let hitSize: CGFloat = 44
                    let caretFrame = CGRect(
                        x: bounds.width - hitSize - 4,
                        y: centerY - hitSize / 2,
                        width: hitSize,
                        height: hitSize
                    )
                    if caretFrame.intersects(bounds) {
                        foundCaretTarget = true
                        activeCaretLineLocation = item.line.location
                        if trailingCaretButton.image(for: .normal) !== cachedCaretImage {
                            trailingCaretButton.setImage(cachedCaretImage, for: .normal)
                        }
                        let a11yLabel = isLinked ? "Open \(displayLabel)" : "Create note \(displayLabel)"
                        if trailingCaretButton.accessibilityLabel != a11yLabel {
                            trailingCaretButton.accessibilityLabel = a11yLabel
                        }
                        if trailingCaretButton.frame != caretFrame {
                            trailingCaretButton.frame = caretFrame
                        }
                        trailingCaretButton.isHidden = false
                    }
                }

                switch item.kind {
                case .bullet:
                    let centerInText = CGPoint(x: markerStartX + gutterWidth * 0.45, y: opticalCenterY + inset.top)
                    let center = textView.convert(centerInText, to: self)
                    if bounds.insetBy(dx: -16, dy: -16).contains(center) {
                        bulletMarkers.append((center: center, isLinked: isLinked))
                    }

                case .checklist(let checked):
                    let iconVisualWidth = min(gutterWidth - 6, font.pointSize * 1.15)
                    let circleCenterX = markerStartX + iconVisualWidth * 0.5
                    let center = textView.convert(CGPoint(x: circleCenterX, y: opticalCenterY + inset.top), to: self)
                    let hitSize: CGFloat = 44
                    let frame = CGRect(x: center.x - hitSize / 2, y: center.y - hitSize / 2, width: hitSize, height: hitSize)
                    guard frame.intersects(bounds) else { continue }
                    let location = item.marker.location
                    visibleCheckboxes.insert(location)
                    updateCheckboxButton(at: location, in: frame, checked: checked, label: displayLabel)

                case .ordered:
                    break
                }
            }
        }

        if !imageSpans.isEmpty && !textView.bounds.isEmpty {
            let layout = textView.layoutManager
            let container = textView.textContainer
            let inset = textView.textContainerInset
            layout.ensureLayout(for: container)
            let cardWidth = max(120, textView.bounds.width - inset.left - inset.right)
            for span in imageSpans {
                guard span.fullRange.location < (textView.text as NSString).length else { continue }
                let glyphIndex = layout.glyphIndexForCharacter(at: span.fullRange.location)
                guard glyphIndex < layout.numberOfGlyphs else { continue }
                let lineRect = layout.lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: nil)
                let origin = textView.convert(CGPoint(x: inset.left, y: lineRect.minY + inset.top), to: self)
                let frame = CGRect(x: origin.x, y: origin.y, width: cardWidth, height: span.displayHeight)
                guard frame.intersects(bounds.insetBy(dx: 0, dy: -40)) else { continue }
                let key = span.fullRange.location
                visibleImages.insert(key)
                let loadedImage = span.resolvedAssetPath.flatMap { imageProvider?($0) }
                updateImageCardButton(
                    at: key,
                    in: frame,
                    image: loadedImage,
                    assetPath: span.resolvedAssetPath ?? span.target,
                    alt: span.alt
                )
            }
        }

        if !foundCaretTarget {
            activeCaretLineLocation = nil
            trailingCaretButton.isHidden = true
        }

        for location in Set(checkboxButtons.keys).subtracting(visibleCheckboxes) {
            checkboxButtons.removeValue(forKey: location)?.removeFromSuperview()
        }
        for location in Set(imageCardButtons.keys).subtracting(visibleImages) {
            imageCardButtons.removeValue(forKey: location)?.removeFromSuperview()
            imageCardPaths.removeValue(forKey: location)
        }

        var elements: [Any] = checkboxButtons.keys.sorted().compactMap { checkboxButtons[$0] }
        elements.append(contentsOf: imageCardButtons.keys.sorted().compactMap { imageCardButtons[$0] })
        if !trailingCaretButton.isHidden {
            elements.append(trailingCaretButton)
        }
        accessibilityElements = elements
        setNeedsDisplay()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if !trailingCaretButton.isHidden && trailingCaretButton.frame.contains(point) {
            return true
        }
        if imageCardButtons.values.contains(where: { $0.frame.contains(point) }) {
            return true
        }
        return checkboxButtons.values.contains { $0.frame.contains(point) }
    }

    override func draw(_ rect: CGRect) {
        for icon in visibleLinkIcons {
            (icon.emoji as NSString).draw(at: icon.origin, withAttributes: [.font: icon.font])
        }
        if let bulletImage = cachedBulletImage {
            let size = bulletImage.size
            for marker in bulletMarkers {
                let tinted = bulletImage.withTintColor(
                    marker.isLinked ? MarkdownPresentation.linkColor : UIColor.label,
                    renderingMode: .alwaysOriginal
                )
                let origin = CGPoint(x: marker.center.x - size.width / 2, y: marker.center.y - size.height / 2)
                tinted.draw(at: origin)
            }
        }
    }

    private func ensureSymbolImages(for font: UIFont) {
        let bulletSize = MarkdownPresentation.bulletPointSize(for: font)
        if cachedBulletSize != bulletSize || cachedBulletImage == nil {
            cachedBulletSize = bulletSize
            cachedBulletImage = UIImage(systemName: "circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: bulletSize, weight: .regular))
        }
        let checkSize = min(32, round(font.pointSize * 1.12))
        if cachedCheckSize != checkSize || cachedCheckedImage == nil || cachedUncheckedImage == nil {
            cachedCheckSize = checkSize
            cachedUncheckedImage = UIImage(systemName: "circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: checkSize, weight: .regular))
            cachedCheckedImage = UIImage(systemName: "checkmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: checkSize, weight: .medium))
        }
        let caretSize = min(20, max(13, round(font.pointSize * 0.78)))
        if cachedCaretSize != caretSize || cachedCaretImage == nil {
            cachedCaretSize = caretSize
            cachedCaretImage = UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: caretSize, weight: .semibold))
        }
    }

    private func updateCheckboxButton(at location: Int, in rect: CGRect, checked: Bool, label: String) {
        let button: UIButton
        if let existing = checkboxButtons[location] {
            button = existing
        } else {
            button = UIButton(type: .system)
            button.addAction(UIAction { [weak self] _ in
                self?.haptic.selectionChanged()
                self?.onToggleChecklist?(location)
            }, for: .touchUpInside)
            addSubview(button)
            checkboxButtons[location] = button
        }
        let image = checked ? cachedCheckedImage : cachedUncheckedImage
        if button.image(for: .normal) !== image {
            button.setImage(image, for: .normal)
        }
        button.tintColor = checked ? .spitiAccent : Self.uncheckedTint
        let targetLabel = label.isEmpty ? "Checklist item" : label
        if button.accessibilityLabel != targetLabel { button.accessibilityLabel = targetLabel }
        let targetValue = checked ? "Completed" : "Incomplete"
        if button.accessibilityValue != targetValue { button.accessibilityValue = targetValue }
        let targetHint = checked ? "Marks this item incomplete" : "Marks this item complete"
        if button.accessibilityHint != targetHint { button.accessibilityHint = targetHint }
        button.accessibilityIdentifier = "Checklist item"
        if button.frame != rect { button.frame = rect }
    }

    private func updateImageCardButton(at location: Int, in rect: CGRect, image: UIImage?, assetPath: String, alt: String) {
        let button: UIButton
        if let existing = imageCardButtons[location] {
            button = existing
        } else {
            button = UIButton(type: .custom)
            button.clipsToBounds = true
            button.layer.cornerRadius = 12
            button.layer.borderWidth = 0.5
            button.imageView?.contentMode = .scaleAspectFill
            button.contentHorizontalAlignment = .fill
            button.contentVerticalAlignment = .fill
            button.accessibilityIdentifier = "inline-photo-card"
            button.addAction(UIAction { [weak self] _ in
                guard let self, let info = self.imageCardPaths[location] else { return }
                self.onTapImage?(info.path, info.alt)
            }, for: .touchUpInside)
            addSubview(button)
            imageCardButtons[location] = button
        }
        imageCardPaths[location] = (assetPath, alt)
        button.layer.borderColor = UIColor.separator.cgColor
        if let image {
            button.backgroundColor = .secondarySystemBackground
            if button.image(for: .normal) !== image {
                button.setImage(image, for: .normal)
            }
            button.setTitle(nil, for: .normal)
            button.imageView?.contentMode = .scaleAspectFill
        } else {
            button.backgroundColor = .secondarySystemBackground
            let placeholder = UIImage(systemName: "photo", withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .regular))
            button.setImage(placeholder, for: .normal)
            button.tintColor = MarkdownPresentation.secondaryTextColor
            button.imageView?.contentMode = .center
            button.contentHorizontalAlignment = .center
            button.contentVerticalAlignment = .center
        }
        button.accessibilityLabel = alt.isEmpty ? "Photo" : alt
        button.accessibilityHint = "Opens photo full screen"
        if button.frame != rect {
            button.frame = rect
        }
    }
}

// MARK: - Minimal Keyboard Formatting Bar (Bold, Bullets, Checklist, Photo, Dismiss)

@MainActor
final class MarkdownKeyboard: UIInputView {
    var onBold: (() -> Void)?
    var onBullet: (() -> Void)?
    var onChecklist: (() -> Void)?
    var onInsertPhoto: (() -> Void)?
    var onDismissKeyboard: (() -> Void)?

    private let stack = UIStackView()
    private var lastActiveFormats: NoteMarkdown.ActiveFormats?

    private lazy var boldButton = makeActionButton(symbol: "bold", label: "Bold") { [weak self] in self?.onBold?() }
    private lazy var bulletsButton = makeActionButton(symbol: "list.bullet", label: "Bulleted List") { [weak self] in self?.onBullet?() }
    private lazy var checklistButton = makeActionButton(symbol: "checklist", label: "Checklist") { [weak self] in self?.onChecklist?() }
    private lazy var photoButton: UIButton = {
        let btn = makeActionButton(symbol: "photo.badge.plus", label: "Insert photo") { [weak self] in self?.onInsertPhoto?() }
        btn.accessibilityIdentifier = "keyboard-insert-photo"
        return btn
    }()
    private lazy var dismissButton = makeActionButton(symbol: "keyboard.chevron.compact.down", label: "Dismiss keyboard") { [weak self] in self?.onDismissKeyboard?() }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 48), inputViewStyle: .keyboard)
        translatesAutoresizingMaskIntoConstraints = true
        autoresizingMask = [.flexibleWidth]

        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 4

        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        for view in [boldButton, bulletsButton, checklistButton, photoButton, spacer, dismissButton] {
            stack.addArrangedSubview(view)
        }
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    private func makeActionButton(symbol: String, label: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
        config.baseForegroundColor = .label
        config.contentInsets = .zero
        let button = UIButton(configuration: config)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = label
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
        ])
        return button
    }

    private func applySelectionStyle(_ button: UIButton, selected: Bool) {
        button.isSelected = selected
        var config = button.configuration ?? UIButton.Configuration.plain()
        config.baseForegroundColor = selected ? .tintColor : .label
        config.background.backgroundColor = selected ? UIColor.tintColor.withAlphaComponent(0.14) : .clear
        config.background.cornerRadius = 8
        button.configuration = config
    }

    func updateActiveFormats(_ formats: NoteMarkdown.ActiveFormats) {
        guard lastActiveFormats != formats else { return }
        lastActiveFormats = formats
        applySelectionStyle(boldButton, selected: formats.isBold)
        applySelectionStyle(bulletsButton, selected: formats.isBullet)
        applySelectionStyle(checklistButton, selected: formats.isChecklist)
    }
}

private extension NSString {
    func utf16Equals(_ text: String) -> Bool { (self as String).utf16.elementsEqual(text.utf16) }
}
