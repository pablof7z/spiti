import UIKit

@MainActor
final class MarkdownTextView: UITextView {
    var boldCommand: (() -> Void)?
    var bulletCommand: (() -> Void)?
    var checklistCommand: (() -> Void)?
    var indentCommand: (() -> Void)?
    var outdentCommand: (() -> Void)?
    var linkNoteCommand: (() -> Void)?

    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + [
            UIKeyCommand(title: "Bold", action: #selector(formatBold), input: "b", modifierFlags: .command),
            UIKeyCommand(title: "Bulleted List", action: #selector(formatBullets), input: "8", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Checklist", action: #selector(formatChecklist), input: "7", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Indent", action: #selector(indentList), input: "]", modifierFlags: .command),
            UIKeyCommand(title: "Outdent", action: #selector(outdentList), input: "[", modifierFlags: .command),
            UIKeyCommand(title: "Outdent", action: #selector(outdentList), input: "\t", modifierFlags: .shift),
            UIKeyCommand(title: "Create Linked Note", action: #selector(triggerLinkNote), input: "k", modifierFlags: .command),
        ]
    }

    @objc private func formatBold() { boldCommand?() }
    @objc private func formatBullets() { bulletCommand?() }
    @objc private func formatChecklist() { checklistCommand?() }
    @objc private func indentList() { indentCommand?() }
    @objc private func outdentList() { outdentCommand?() }
    @objc private func triggerLinkNote() { linkNoteCommand?() }
}

// MARK: - Single-TextView Markdown Presentation (TextKit 1 NSLayoutManager)

@MainActor
final class MarkdownPresentation: NSObject, @preconcurrency NSLayoutManagerDelegate {
    struct LinkSpan: Equatable {
        let fullRange: NSRange
        let labelRange: NSRange
        let target: String
        let isExternal: Bool
        let lineLocation: Int
    }

    private(set) var document = NoteMarkdown("")
    private(set) var linkSpans: [LinkSpan] = []
    private var hidden = IndexSet()
    private var lastFont: UIFont?
    private var lastLinesSignature: [Int] = []

    private static let markdownLinkRegex = try! NSRegularExpression(pattern: #"\[([^\[\]\r\n]+)\]\(([^)\r\n]+)\)"#)
    private static let bareFileLinkRegex = try! NSRegularExpression(pattern: #"(?<!\])\[([^\[\]\r\n]+\.md)\](?!\()"#, options: .caseInsensitive)

    static let linkColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.48, green: 0.68, blue: 1.0, alpha: 1)
            : UIColor(red: 0.16, green: 0.25, blue: 0.72, alpha: 1)
    }

    static let secondaryTextColor = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.72, alpha: 1) : UIColor(white: 0.36, alpha: 1)
    }

    static let depthStepWidth: CGFloat = 22
    static let disclosureSlotWidth: CGFloat = 24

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

    static func indentWidth(for depth: Int) -> CGFloat {
        CGFloat(min(max(0, depth), 6)) * depthStepWidth
    }

    static func makeLinkURL(sourcePath: String, target: String, isExternal: Bool) -> URL? {
        if isExternal, let url = URL(string: target) {
            return url
        }
        var components = URLComponents()
        components.scheme = "household-note-link"
        components.host = "open"
        components.queryItems = [
            URLQueryItem(name: "source", value: sourcePath),
            URLQueryItem(name: "target", value: target),
        ]
        return components.url
    }

    static func parseLinkURL(_ url: URL) -> (sourcePath: String, target: String, isExternal: Bool)? {
        if url.scheme == "household-note-link" {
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

    func update(_ textView: UITextView, projection: OutlineDocument) {
        guard textView.markedTextRange == nil else { return }
        let text = textView.text ?? ""
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: textView.traitCollection)
        let titleFont = Self.boldFont(for: .title1, compatibleWith: textView.traitCollection)
        let linesSignature = projection.lines.map { line in
            var hasher = Hasher()
            hasher.combine(line.projectedRange.location)
            hasher.combine(line.projectedRange.length)
            hasher.combine(line.baseDepth)
            hasher.combine(line.visualDepth)
            hasher.combine(line.isExpanded)
            hasher.combine(line.isCycle)
            hasher.combine(line.resolvedLinkPath)
            hasher.combine(line.isInlinePendingParent)
            return hasher.finalize()
        }
        let changed = !document.source.utf16Equals(text)
        guard changed || lastFont != font || lastLinesSignature != linesSignature else {
            updateTypingAttributes(in: textView, projection: projection, bodyFont: font, titleFont: titleFont)
            return
        }
        if changed { document = NoteMarkdown(text) }
        lastFont = font
        lastLinesSignature = linesSignature

        let lineMetaByLocation: [Int: ProjectedLine] = Dictionary(
            projection.lines.map { ($0.projectedRange.location, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // Find non-mention Markdown links and bare .md file links.
        let nsText = text as NSString
        let allRange = NSRange(location: 0, length: nsText.length)
        let mentionRanges = document.mentionSpans.map(\.range)
        let codeRanges = document.codeSpans.map(\.range)
        var detectedLinks: [LinkSpan] = []

        func overlapsMentionOrCode(_ range: NSRange) -> Bool {
            mentionRanges.contains { NSIntersectionRange($0, range).length > 0 }
                || codeRanges.contains { NSIntersectionRange($0, range).length > 0 }
        }

        for match in Self.markdownLinkRegex.matches(in: text, range: allRange) where !overlapsMentionOrCode(match.range) {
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
        for match in Self.bareFileLinkRegex.matches(in: text, range: allRange) where !overlapsMentionOrCode(match.range) {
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

        var suppressed = IndexSet()
        for span in document.boldSpans + document.italicSpans + document.mentionSpans {
            let label = span.range(at: 1)
            suppressed.insert(integersIn: span.range.location..<label.location)
            suppressed.insert(integersIn: NSMaxRange(label)..<NSMaxRange(span.range))
        }
        for link in linkSpans {
            if link.labelRange.location > link.fullRange.location {
                suppressed.insert(integersIn: link.fullRange.location..<link.labelRange.location)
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

            // Apply baseDepth indentation to non-list lines belonging to expanded child files.
            for line in projection.lines where line.baseDepth > 0 && line.fullLineRange.length > 0 {
                let clamped = NSIntersectionRange(line.fullLineRange, full)
                guard clamped.length > 0 else { continue }
                let indent = Self.indentWidth(for: line.baseDepth)
                let childPara = NSMutableParagraphStyle()
                childPara.lineSpacing = 4
                childPara.paragraphSpacing = 6
                childPara.firstLineHeadIndent = indent
                childPara.headIndent = indent
                storage.addAttribute(.paragraphStyle, value: childPara, range: clamped)
            }

            if let titleRange = document.titleLine, NSMaxRange(titleRange) <= storage.length {
                let titleMeta = lineMetaByLocation[titleRange.location]
                let baseIndent = Self.indentWidth(for: titleMeta?.baseDepth ?? 0)
                let titleParagraph = NSMutableParagraphStyle()
                titleParagraph.lineSpacing = 3
                titleParagraph.paragraphSpacing = 10
                titleParagraph.firstLineHeadIndent = baseIndent
                titleParagraph.headIndent = baseIndent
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
                let headingMeta = lineMetaByLocation[heading.line.location]
                let baseIndent = Self.indentWidth(for: headingMeta?.baseDepth ?? 0)
                let headingFont = Self.boldFont(for: headingStyle, compatibleWith: textView.traitCollection)
                let headingParagraph = NSMutableParagraphStyle()
                headingParagraph.lineSpacing = 3
                headingParagraph.paragraphSpacing = 8
                headingParagraph.firstLineHeadIndent = baseIndent
                headingParagraph.headIndent = baseIndent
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
                storage.addAttribute(.foregroundColor, value: UIColor.systemBlue, range: span.range(at: 1))
            }

            for item in document.listItems where NSMaxRange(item.line) <= storage.length {
                let meta = lineMetaByLocation[item.line.location]
                let totalDepth = (meta?.baseDepth ?? 0) + item.indentLevel
                let canExpandInline = (meta?.resolvedLinkPath != nil && meta?.isCycle == false)
                    || meta?.isInlinePendingParent == true
                let disclosureOffset: CGFloat = canExpandInline ? Self.disclosureSlotWidth : 0
                let indent = Self.indentWidth(for: totalDepth) + disclosureOffset

                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = 4
                paragraph.paragraphSpacing = 8
                paragraph.firstLineHeadIndent = indent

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

            // Apply interactive links on top so link color/underline + clickable URL stay active.
            for link in linkSpans where NSMaxRange(link.labelRange) <= storage.length {
                let ownerPath = lineMetaByLocation[link.lineLocation]?.ownerPath ?? projection.rootPath
                let isCheckedItem: Bool = {
                    guard let item = document.listItems.first(where: { $0.line.location == link.lineLocation }),
                          case .checklist(true) = item.kind else { return false }
                    return true
                }()
                if let url = Self.makeLinkURL(sourcePath: ownerPath, target: link.target, isExternal: link.isExternal) {
                    storage.addAttribute(.link, value: url, range: link.labelRange)
                }
                if !isCheckedItem {
                    storage.addAttributes([
                        .foregroundColor: Self.linkColor,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                    ], range: link.labelRange)
                }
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
        updateTypingAttributes(in: textView, projection: projection, bodyFont: font, titleFont: titleFont)
    }

    func normalizedSelection(_ selection: NSRange) -> NSRange {
        guard selection.length == 0 else { return selection }
        let base = document.normalizedSelection(selection)
        guard base.length == 0 else { return base }
        let loc = base.location
        // Keep collapsed cursor out of hidden `[` or `](target)` link syntax characters.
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

    func updateTypingAttributes(
        in textView: UITextView,
        projection: OutlineDocument,
        bodyFont: UIFont? = nil,
        titleFont: UIFont? = nil
    ) {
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

    // Hide Markdown syntax at glyph generation without altering UTF-16 ranges or native text selection.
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

// MARK: - Single-TextView Gutter Overlay (Bullets, Checkboxes, Disclosure Chevrons, Depth Rails, Drop Line)

@MainActor
final class MarkdownGutter: UIView {
    struct ListLineHit {
        let lineLocation: Int
        let ownerPath: String
        let blockIndex: Int
        let displayText: String
        let markerRect: CGRect     // in gutter / textView-overlay coordinates
        let lineRect: CGRect       // full visual line rect in overlay coordinates
        let textStartX: CGFloat
    }

    var onToggleChecklist: ((Int) -> Void)?
    var onToggleExpand: ((String) -> Void)?

    private var checkboxButtons: [Int: UIButton] = [:]
    private var disclosureButtons: [String: UIButton] = [:]
    private var cycleLabels: [String: UILabel] = [:]
    private var bulletMarkers: [(center: CGPoint, isLinked: Bool)] = []
    private var depthGuides: [(x: CGFloat, minY: CGFloat, maxY: CGFloat)] = []
    private(set) var visibleListHits: [ListLineHit] = []

    private var cachedBulletSize: CGFloat = 0
    private var cachedBulletImage: UIImage?
    private var cachedCheckSize: CGFloat = 0
    private var cachedCheckedImage: UIImage?
    private var cachedUncheckedImage: UIImage?
    private var cachedChevronSize: CGFloat = 0
    private var cachedChevronRight: UIImage?
    private var cachedChevronDown: UIImage?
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

        dropIndicator.backgroundColor = .systemBlue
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

    func update(
        document: NoteMarkdown,
        projection: OutlineDocument,
        in textView: UITextView
    ) {
        var visibleCheckboxes: Set<Int> = []
        var visibleDisclosures: Set<String> = []
        var visibleCycles: Set<String> = []
        bulletMarkers.removeAll()
        depthGuides.removeAll()
        visibleListHits.removeAll()

        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: textView.traitCollection)
        ensureSymbolImages(for: font)

        if !textView.bounds.isEmpty {
            let layout = textView.layoutManager
            let container = textView.textContainer
            let inset = textView.textContainerInset
            layout.ensureLayout(for: container)

            let visibleBounds = textView.bounds.offsetBy(dx: -inset.left, dy: -inset.top)
            let glyphs = layout.glyphRange(forBoundingRect: visibleBounds, in: container)
            let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)

            let lineMetaByLocation: [Int: ProjectedLine] = Dictionary(
                projection.lines.map { ($0.projectedRange.location, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let listItemByLineLoc: [Int: NoteMarkdown.ListItem] = Dictionary(
                document.listItems.map { ($0.line.location, $0) },
                uniquingKeysWith: { first, _ in first }
            )

            // 1. Depth guide rails for every visible projected line with visualDepth > 0.
            for line in projection.lines where line.visualDepth > 0 && line.projectedRange.location < layout.textStorage?.length ?? 0 {
                let checkRange = NSRange(location: line.projectedRange.location, length: max(1, line.projectedRange.length))
                guard NSIntersectionRange(checkRange, characters).length > 0 else { continue }
                let glyphRange = layout.glyphRange(forCharacterRange: checkRange, actualCharacterRange: nil)
                guard glyphRange.location != NSNotFound && glyphRange.location < layout.numberOfGlyphs else { continue }
                let rect = layout.boundingRect(forGlyphRange: glyphRange, in: container)
                let topLeft = textView.convert(CGPoint(x: inset.left, y: rect.minY + inset.top), to: self)
                let bottomLeft = textView.convert(CGPoint(x: inset.left, y: rect.maxY + inset.top), to: self)
                let depthCount = min(line.visualDepth, 6)
                for level in 0..<depthCount {
                    // Align straight beneath the parent's disclosure chevron center.
                    let x = inset.left + container.lineFragmentPadding + CGFloat(level) * MarkdownPresentation.depthStepWidth + 8
                    depthGuides.append((x: x, minY: topLeft.y, maxY: bottomLeft.y))
                }
            }

            // 2. List markers (bullets, checkboxes, disclosure chevrons, cycle badges, DnD hit zones).
            for item in document.listItems where NSIntersectionRange(item.line, characters).length > 0 {
                let meta = lineMetaByLocation[item.line.location]
                let glyphIndex = layout.glyphIndexForCharacter(at: item.prefix.location)
                guard glyphIndex < layout.numberOfGlyphs else { continue }
                let lineRect = layout.lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: nil)
                let totalDepth = (meta?.baseDepth ?? 0) + item.indentLevel
                let canExpandInline = (meta?.resolvedLinkPath != nil && meta?.isCycle == false)
                    || meta?.isInlinePendingParent == true
                let isLinked = meta?.block.linkTarget != nil
                let disclosureOffset: CGFloat = canExpandInline ? MarkdownPresentation.disclosureSlotWidth : 0
                let baseX = inset.left + container.lineFragmentPadding + MarkdownPresentation.indentWidth(for: totalDepth)
                let markerStartX = baseX + disclosureOffset
                let gutterWidth = MarkdownPresentation.gutterWidth(for: item.kind, font: font)
                let textStartX = markerStartX + gutterWidth

                // Optical vertical alignment with first text line cap-height center.
                let opticalCenterY = lineRect.minY + font.ascender - font.capHeight * 0.46
                let lineOriginInSelf = textView.convert(CGPoint(x: 0, y: lineRect.minY + inset.top), to: self)
                let overlayLineRect = CGRect(x: 0, y: lineOriginInSelf.y, width: bounds.width, height: lineRect.height)

                if let meta, !meta.isVirtualEmptyChild {
                    visibleListHits.append(ListLineHit(
                        lineLocation: item.line.location,
                        ownerPath: meta.ownerPath,
                        blockIndex: meta.blockIndex,
                        displayText: meta.block.displayText,
                        markerRect: CGRect(x: markerStartX, y: lineOriginInSelf.y, width: gutterWidth, height: lineRect.height),
                        lineRect: overlayLineRect,
                        textStartX: textStartX
                    ))
                }

                // Disclosure chevron button for expandable linked list items
                if let meta, canExpandInline {
                    let chevCenterInText = CGPoint(x: baseX + 8, y: opticalCenterY + inset.top)
                    let center = textView.convert(chevCenterInText, to: self)
                    let hitSize: CGFloat = 44
                    let frame = CGRect(x: center.x - hitSize / 2, y: center.y - hitSize / 2, width: hitSize, height: hitSize)
                    if frame.intersects(bounds) {
                        visibleDisclosures.insert(meta.id)
                        updateDisclosureButton(
                            id: meta.id,
                            in: frame,
                            expanded: meta.isExpanded || meta.isInlinePendingParent,
                            label: meta.block.displayText
                        )
                    }
                }

                // Cycle indicator badge
                if let meta, meta.isCycle {
                    let badgeY = textView.convert(CGPoint(x: 0, y: opticalCenterY + inset.top), to: self).y
                    visibleCycles.insert(meta.id)
                    updateCycleBadge(id: meta.id, centerY: badgeY)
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
                    let displayLabel = meta?.block.displayText ?? item.label
                    updateCheckboxButton(at: location, in: frame, checked: checked, label: displayLabel)

                case .ordered:
                    break
                }
            }

            // Include non-list visible lines for drop target calculation? No, DnD targets list lines.
            _ = listItemByLineLoc
        }

        for location in Set(checkboxButtons.keys).subtracting(visibleCheckboxes) {
            checkboxButtons.removeValue(forKey: location)?.removeFromSuperview()
        }
        for id in Set(disclosureButtons.keys).subtracting(visibleDisclosures) {
            disclosureButtons.removeValue(forKey: id)?.removeFromSuperview()
        }
        for id in Set(cycleLabels.keys).subtracting(visibleCycles) {
            cycleLabels.removeValue(forKey: id)?.removeFromSuperview()
        }

        let orderedChecks = checkboxButtons.keys.sorted().compactMap { checkboxButtons[$0] }
        let orderedChevs = disclosureButtons.values.sorted { $0.frame.minY < $1.frame.minY }
        let orderedBadges = cycleLabels.values.sorted { $0.frame.minY < $1.frame.minY }
        accessibilityElements = orderedChevs + orderedChecks + orderedBadges
        setNeedsDisplay()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        checkboxButtons.values.contains { $0.frame.contains(point) }
            || disclosureButtons.values.contains { $0.frame.contains(point) }
    }

    override func draw(_ rect: CGRect) {
        if !depthGuides.isEmpty {
            UIColor.separator.withAlphaComponent(0.45).setFill()
            for guide in depthGuides {
                UIRectFill(CGRect(x: guide.x, y: guide.minY, width: 1, height: max(1, guide.maxY - guide.minY)))
            }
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
            let cfg = UIImage.SymbolConfiguration(pointSize: bulletSize, weight: .regular)
            cachedBulletImage = UIImage(systemName: "circle.fill", withConfiguration: cfg)
        }
        let checkSize = min(32, round(font.pointSize * 1.12))
        if cachedCheckSize != checkSize || cachedCheckedImage == nil || cachedUncheckedImage == nil {
            cachedCheckSize = checkSize
            cachedUncheckedImage = UIImage(systemName: "circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: checkSize, weight: .regular))
            cachedCheckedImage = UIImage(systemName: "checkmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: checkSize, weight: .medium))
        }
        let chevSize = min(18, max(11, round(font.pointSize * 0.65)))
        if cachedChevronSize != chevSize || cachedChevronRight == nil || cachedChevronDown == nil {
            cachedChevronSize = chevSize
            let cfg = UIImage.SymbolConfiguration(pointSize: chevSize, weight: .semibold)
            cachedChevronRight = UIImage(systemName: "chevron.right", withConfiguration: cfg)
            cachedChevronDown = UIImage(systemName: "chevron.down", withConfiguration: cfg)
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
        button.tintColor = checked ? .systemBlue : Self.uncheckedTint
        let targetLabel = label.isEmpty ? "Checklist item" : label
        if button.accessibilityLabel != targetLabel { button.accessibilityLabel = targetLabel }
        let targetValue = checked ? "Completed" : "Incomplete"
        if button.accessibilityValue != targetValue { button.accessibilityValue = targetValue }
        let targetHint = checked ? "Marks this item incomplete" : "Marks this item complete"
        if button.accessibilityHint != targetHint { button.accessibilityHint = targetHint }
        button.accessibilityIdentifier = "Checklist item"
        if button.frame != rect { button.frame = rect }
    }

    private func updateDisclosureButton(id: String, in rect: CGRect, expanded: Bool, label: String) {
        let button: UIButton
        if let existing = disclosureButtons[id] {
            button = existing
        } else {
            button = UIButton(type: .system)
            button.tintColor = MarkdownPresentation.secondaryTextColor
            button.addAction(UIAction { [weak self] _ in
                self?.haptic.selectionChanged()
                self?.onToggleExpand?(id)
            }, for: .touchUpInside)
            addSubview(button)
            disclosureButtons[id] = button
        }
        let image = expanded ? cachedChevronDown : cachedChevronRight
        if button.image(for: .normal) !== image {
            button.setImage(image, for: .normal)
        }
        let targetLabel = "\(expanded ? "Collapse" : "Expand") \(label)"
        if button.accessibilityLabel != targetLabel { button.accessibilityLabel = targetLabel }
        let targetID = "expand-toggle-\(label)"
        if button.accessibilityIdentifier != targetID { button.accessibilityIdentifier = targetID }
        if button.frame != rect { button.frame = rect }
    }

    private func updateCycleBadge(id: String, centerY: CGFloat) {
        let label: UILabel
        if let existing = cycleLabels[id] {
            label = existing
        } else {
            label = UILabel()
            label.text = "Already shown above"
            label.font = .preferredFont(forTextStyle: .caption1)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = MarkdownPresentation.secondaryTextColor
            label.isUserInteractionEnabled = false
            addSubview(label)
            cycleLabels[id] = label
        }
        label.sizeToFit()
        let x = max(20, bounds.width - label.bounds.width - 20)
        label.frame = CGRect(x: x, y: centerY - label.bounds.height / 2, width: label.bounds.width, height: label.bounds.height)
    }
}

// MARK: - Keyboard Formatting Bar

@MainActor
final class MarkdownKeyboard: UIInputView {
    var onBold: (() -> Void)?
    var onBullet: (() -> Void)?
    var onChecklist: (() -> Void)?
    var onIndent: (() -> Void)?
    var onOutdent: (() -> Void)?
    var onLinkNote: (() -> Void)?
    var onMention: ((HouseholdMember) -> Void)?
    var onDismissSuggestions: (() -> Void)?
    var onDismissKeyboard: (() -> Void)?

    private let barContainer = UIView()
    private let actionsScroll = UIScrollView()
    private let actionsStack = UIStackView()
    private let suggestions = UIScrollView()
    private let choices = UIStackView()
    private let close = UIButton(type: .close)
    private var roster: HouseholdRoster?
    private var query: String?
    private var configured = false
    private var usesLargeText = false
    private var lastActiveFormats: NoteMarkdown.ActiveFormats?
    private var lastListActions: (isListItem: Bool, canOutdent: Bool, isLinked: Bool)?

    private lazy var boldButton = makeActionButton(symbol: "bold", label: "Bold") { [weak self] in self?.onBold?() }
    private lazy var bulletsButton = makeActionButton(symbol: "list.bullet", label: "Bulleted List") { [weak self] in self?.onBullet?() }
    private lazy var checklistButton = makeActionButton(symbol: "checklist", label: "Checklist") { [weak self] in self?.onChecklist?() }
    private lazy var outdentButton = makeActionButton(symbol: "decrease.indent", label: "Outdent") { [weak self] in self?.onOutdent?() }
    private lazy var indentButton = makeActionButton(symbol: "increase.indent", label: "Indent") { [weak self] in self?.onIndent?() }
    private lazy var linkNoteButton = makeActionButton(symbol: "doc.badge.plus", label: "Create linked note", id: "keyboard-create-linked-note") { [weak self] in self?.onLinkNote?() }
    private lazy var mentionButton: UIButton = {
        let button = makeActionButton(symbol: "at", label: "Mention", action: nil)
        button.showsMenuAsPrimaryAction = true
        return button
    }()
    private lazy var dismissButton = makeActionButton(symbol: "keyboard.chevron.compact.down", label: "Dismiss keyboard") { [weak self] in self?.onDismissKeyboard?() }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 48), inputViewStyle: .keyboard)
        translatesAutoresizingMaskIntoConstraints = true
        autoresizingMask = [.flexibleWidth]

        barContainer.translatesAutoresizingMaskIntoConstraints = false
        actionsScroll.translatesAutoresizingMaskIntoConstraints = false
        actionsScroll.showsHorizontalScrollIndicator = false
        actionsScroll.alwaysBounceHorizontal = false
        actionsStack.translatesAutoresizingMaskIntoConstraints = false
        actionsStack.axis = .horizontal
        actionsStack.alignment = .center
        actionsStack.spacing = 0

        for button in [boldButton, bulletsButton, checklistButton, outdentButton, indentButton, linkNoteButton, mentionButton] {
            actionsStack.addArrangedSubview(button)
        }
        actionsScroll.addSubview(actionsStack)
        barContainer.addSubview(actionsScroll)
        barContainer.addSubview(dismissButton)

        suggestions.translatesAutoresizingMaskIntoConstraints = false
        choices.translatesAutoresizingMaskIntoConstraints = false
        close.translatesAutoresizingMaskIntoConstraints = false
        choices.axis = .horizontal
        choices.spacing = 6
        suggestions.showsHorizontalScrollIndicator = false
        close.accessibilityLabel = "Dismiss mention suggestions"
        close.addAction(UIAction { [weak self] _ in self?.onDismissSuggestions?() }, for: .touchUpInside)

        addSubview(barContainer)
        addSubview(suggestions)
        addSubview(close)
        suggestions.addSubview(choices)

        NSLayoutConstraint.activate([
            barContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            barContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            barContainer.topAnchor.constraint(equalTo: topAnchor),
            barContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            actionsScroll.leadingAnchor.constraint(equalTo: barContainer.leadingAnchor, constant: 4),
            actionsScroll.trailingAnchor.constraint(equalTo: dismissButton.leadingAnchor, constant: -4),
            actionsScroll.topAnchor.constraint(equalTo: barContainer.topAnchor),
            actionsScroll.bottomAnchor.constraint(equalTo: barContainer.bottomAnchor),

            actionsStack.leadingAnchor.constraint(equalTo: actionsScroll.contentLayoutGuide.leadingAnchor),
            actionsStack.trailingAnchor.constraint(equalTo: actionsScroll.contentLayoutGuide.trailingAnchor),
            actionsStack.topAnchor.constraint(equalTo: actionsScroll.contentLayoutGuide.topAnchor),
            actionsStack.bottomAnchor.constraint(equalTo: actionsScroll.contentLayoutGuide.bottomAnchor),
            actionsStack.heightAnchor.constraint(equalTo: actionsScroll.frameLayoutGuide.heightAnchor),

            dismissButton.trailingAnchor.constraint(equalTo: barContainer.trailingAnchor, constant: -6),
            dismissButton.centerYAnchor.constraint(equalTo: barContainer.centerYAnchor),

            suggestions.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            suggestions.trailingAnchor.constraint(equalTo: close.leadingAnchor, constant: -4),
            suggestions.topAnchor.constraint(equalTo: topAnchor),
            suggestions.bottomAnchor.constraint(equalTo: bottomAnchor),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            close.widthAnchor.constraint(equalToConstant: 44),
            close.topAnchor.constraint(equalTo: topAnchor),
            close.bottomAnchor.constraint(equalTo: bottomAnchor),
            choices.leadingAnchor.constraint(equalTo: suggestions.contentLayoutGuide.leadingAnchor),
            choices.trailingAnchor.constraint(equalTo: suggestions.contentLayoutGuide.trailingAnchor),
            choices.topAnchor.constraint(equalTo: suggestions.contentLayoutGuide.topAnchor),
            choices.bottomAnchor.constraint(equalTo: suggestions.contentLayoutGuide.bottomAnchor),
            choices.heightAnchor.constraint(equalTo: suggestions.frameLayoutGuide.heightAnchor),
        ])

        update(roster: nil, query: nil)
        updateListActions(isListItem: false, canOutdent: false, isLinked: false)
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    private func makeActionButton(
        symbol: String,
        label: String,
        id: String? = nil,
        action: (() -> Void)?
    ) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
        config.baseForegroundColor = .label
        config.contentInsets = .zero
        let button = UIButton(configuration: config)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = label
        if let id { button.accessibilityIdentifier = id }
        if let action {
            button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        }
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

    func updateListActions(isListItem: Bool, canOutdent: Bool, isLinked: Bool) {
        if let last = lastListActions,
           last.isListItem == isListItem,
           last.canOutdent == canOutdent,
           last.isLinked == isLinked {
            return
        }
        lastListActions = (isListItem, canOutdent, isLinked)
        indentButton.isEnabled = isListItem
        outdentButton.isEnabled = isListItem && canOutdent
        linkNoteButton.isEnabled = isListItem
        var config = linkNoteButton.configuration ?? UIButton.Configuration.plain()
        config.image = UIImage(
            systemName: isLinked ? "arrow.up.right.square" : "doc.badge.plus",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        )
        linkNoteButton.configuration = config
        linkNoteButton.accessibilityLabel = isLinked ? "Open linked note" : "Create linked note"
    }

    func update(roster: HouseholdRoster?, query: String?) {
        let largeText = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        guard !configured || self.query != query || self.roster?.members != roster?.members
                || usesLargeText != largeText else { return }
        configured = true
        usesLargeText = largeText
        self.roster = roster
        self.query = query

        let eligible = roster?.choices ?? []
        let matches = eligible.filter {
            guard let query, !query.isEmpty else { return true }
            return $0.name.localizedCaseInsensitiveContains(query)
                || $0.detail?.localizedCaseInsensitiveContains(query) == true
        }
        let menuMembers = largeText ? matches : eligible
        let status = roster == nil ? "Connect to load household members" : "No matching people"
        let actions = roster.map { roster in
            menuMembers.map { member in
                UIAction(title: member.choiceLabel(in: roster)) { [weak self] _ in self?.onMention?(member) }
            }
        } ?? []
        mentionButton.menu = UIMenu(children: actions.isEmpty ? [UIAction(title: status, attributes: .disabled) { _ in }] : actions)
        mentionButton.accessibilityHint = largeText && query != nil ? "Shows matching household members" : nil

        let showsSuggestions = query != nil && !largeText
        barContainer.isHidden = showsSuggestions
        suggestions.isHidden = !showsSuggestions
        close.isHidden = !showsSuggestions
        choices.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard showsSuggestions else { return }
        for member in matches {
            var configuration = UIButton.Configuration.bordered()
            configuration.title = roster.map { member.choiceLabel(in: $0) } ?? member.name
            let button = UIButton(configuration: configuration)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.addAction(UIAction { [weak self] _ in self?.onMention?(member) }, for: .touchUpInside)
            choices.addArrangedSubview(button)
        }
        if matches.isEmpty {
            let label = UILabel()
            label.font = .preferredFont(forTextStyle: .subheadline)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = .secondaryLabel
            label.text = status
            choices.addArrangedSubview(label)
        }
    }
}

private extension NSString {
    func utf16Equals(_ text: String) -> Bool { (self as String).utf16.elementsEqual(text.utf16) }
}
