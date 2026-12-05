import UIKit

@MainActor
final class MarkdownTextView: UITextView {
    var boldCommand: (() -> Void)?
    var bulletCommand: (() -> Void)?
    var checklistCommand: (() -> Void)?
    var indentCommand: (() -> Void)?
    var outdentCommand: (() -> Void)?

    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + [
            UIKeyCommand(title: "Bold", action: #selector(formatBold), input: "b", modifierFlags: .command),
            UIKeyCommand(title: "Bulleted List", action: #selector(formatBullets), input: "8", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Checklist", action: #selector(formatChecklist), input: "7", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Indent", action: #selector(indentList), input: "]", modifierFlags: .command),
            UIKeyCommand(title: "Outdent", action: #selector(outdentList), input: "[", modifierFlags: .command),
            UIKeyCommand(title: "Outdent", action: #selector(outdentList), input: "\t", modifierFlags: .shift),
        ]
    }

    @objc private func formatBold() { boldCommand?() }
    @objc private func formatBullets() { bulletCommand?() }
    @objc private func formatChecklist() { checklistCommand?() }
    @objc private func indentList() { indentCommand?() }
    @objc private func outdentList() { outdentCommand?() }
}

@MainActor
final class MarkdownPresentation: NSObject, @preconcurrency NSLayoutManagerDelegate {
    private(set) var document = NoteMarkdown("")
    private var hidden = IndexSet()
    private var lastFont: UIFont?

    static func gutterWidth(for kind: NoteMarkdown.ListKind, font: UIFont) -> CGFloat {
        switch kind {
        case .bullet: return ceil(font.pointSize * 1.45)
        case .checklist: return ceil(font.pointSize * 1.85)
        case .ordered: return ceil(font.pointSize * 1.6)
        }
    }

    static func indentWidth(for level: Int) -> CGFloat {
        CGFloat(max(0, level)) * 20
    }

    func update(_ textView: UITextView) {
        guard textView.markedTextRange == nil else { return }
        let text = textView.text ?? ""
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: textView.traitCollection)
        let titleFont = Self.boldFont(for: .title2, compatibleWith: textView.traitCollection)
        let changed = !document.source.utf16Equals(text)
        guard changed || lastFont != font else {
            updateTypingAttributes(in: textView, bodyFont: font, titleFont: titleFont)
            return
        }
        if changed { document = NoteMarkdown(text) }
        lastFont = font

        var suppressed = IndexSet()
        for span in document.boldSpans + document.italicSpans + document.mentionSpans {
            let label = span.range(at: 1)
            suppressed.insert(integersIn: span.range.location..<label.location)
            suppressed.insert(integersIn: NSMaxRange(label)..<NSMaxRange(span.range))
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
            let boldBody = Self.fontWithTraits(.traitBold, base: font)
            let italicBody = Self.fontWithTraits(.traitItalic, base: font)
            let monoBody = UIFont.monospacedSystemFont(ofSize: max(13, font.pointSize * 0.92), weight: .regular)
            let bodyParagraph = NSMutableParagraphStyle()
            bodyParagraph.lineSpacing = 4
            bodyParagraph.paragraphSpacing = 4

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

            if let titleRange = document.titleLine {
                let titleParagraph = NSMutableParagraphStyle()
                titleParagraph.lineSpacing = 3
                titleParagraph.paragraphSpacing = 8
                storage.addAttributes([
                    .font: titleFont,
                    .paragraphStyle: titleParagraph,
                ], range: titleRange)
            }

            for heading in document.headings {
                let headingStyle: UIFont.TextStyle
                switch heading.level {
                case 1: headingStyle = .title1
                case 2: headingStyle = .title2
                default: headingStyle = .title3
                }
                let headingFont = Self.boldFont(for: headingStyle, compatibleWith: textView.traitCollection)
                let headingParagraph = NSMutableParagraphStyle()
                headingParagraph.lineSpacing = 3
                headingParagraph.paragraphSpacing = 6
                storage.addAttributes([
                    .font: headingFont,
                    .paragraphStyle: headingParagraph,
                ], range: heading.line)
            }

            for span in document.boldSpans {
                let target = span.range(at: 1)
                let base = storage.attribute(.font, at: target.location, effectiveRange: nil) as? UIFont ?? font
                storage.addAttribute(.font, value: Self.fontWithTraits(.traitBold, base: base), range: target)
            }
            for span in document.italicSpans {
                let target = span.range(at: 1)
                let base = storage.attribute(.font, at: target.location, effectiveRange: nil) as? UIFont ?? font
                storage.addAttribute(.font, value: Self.fontWithTraits(.traitItalic, base: base), range: target)
            }
            for span in document.codeSpans {
                storage.addAttributes([
                    .font: monoBody,
                    .backgroundColor: UIColor.tertiarySystemFill,
                ], range: span.range)
            }
            for span in document.mentionSpans {
                storage.addAttribute(.foregroundColor, value: UIColor.systemBlue, range: span.range(at: 1))
            }

            for item in document.listItems {
                let indent = Self.indentWidth(for: item.indentLevel)
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = 4
                paragraph.paragraphSpacing = 6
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
                            .foregroundColor: UIColor.secondaryLabel,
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
                    storage.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: item.marker)
                }
            }
            storage.endEditing()
            if hiddenChanged {
                textView.layoutManager.invalidateGlyphs(forCharacterRange: full, changeInLength: 0, actualCharacterRange: nil)
            }
        }
        updateTypingAttributes(in: textView, bodyFont: font, titleFont: titleFont)
    }

    func updateTypingAttributes(in textView: UITextView, bodyFont: UIFont? = nil, titleFont: UIFont? = nil) {
        let font = bodyFont ?? UIFont.preferredFont(forTextStyle: .body, compatibleWith: textView.traitCollection)
        let title = titleFont ?? Self.boldFont(for: .title2, compatibleWith: textView.traitCollection)
        let selection = textView.selectedRange
        let isEmpty = (textView.text ?? "").isEmpty

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        paragraph.paragraphSpacing = 4

        if isEmpty {
            let titleParagraph = NSMutableParagraphStyle()
            titleParagraph.lineSpacing = 3
            titleParagraph.paragraphSpacing = 8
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
            titleParagraph.paragraphSpacing = 8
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

    // Hide syntax at glyph generation without changing the note, selection, or live UTF-16 ranges.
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

@MainActor
final class MarkdownGutter: UIView {
    var onToggle: ((Int) -> Void)?
    private var buttons: [Int: UIButton] = [:]
    private var dots: [CGPoint] = []
    private var dotRadius: CGFloat = 2.6
    private var cachedSymbolFontSize: CGFloat = 0
    private var cachedCheckedImage: UIImage?
    private var cachedUncheckedImage: UIImage?
    private let haptic = UISelectionFeedbackGenerator()

    private static let uncheckedTint = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.65, alpha: 1) : UIColor(white: 0.42, alpha: 1)
    }

    init() {
        super.init(frame: .zero)
        isOpaque = false
        clipsToBounds = true
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    func update(_ items: [NoteMarkdown.ListItem], in textView: UITextView) {
        var visible: Set<Int> = []
        dots.removeAll()
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: textView.traitCollection)
        dotRadius = max(2.6, font.pointSize * 0.15)
        ensureSymbolImages(for: font)

        if !items.isEmpty && !textView.bounds.isEmpty {
            let layout = textView.layoutManager
            let container = textView.textContainer
            let inset = textView.textContainerInset
            let visibleBounds = textView.bounds.offsetBy(dx: -inset.left, dy: -inset.top)
            let glyphs = layout.glyphRange(forBoundingRect: visibleBounds, in: container)
            let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)

            for item in items where NSIntersectionRange(item.prefix, characters).length > 0 {
                switch item.kind {
                case .ordered:
                    continue
                case .bullet, .checklist:
                    let glyphIndex = layout.glyphIndexForCharacter(at: item.prefix.location)
                    guard glyphIndex < layout.numberOfGlyphs else { continue }
                    let lineRect = layout.lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: nil)
                    let gutterWidth = MarkdownPresentation.gutterWidth(for: item.kind, font: font)
                    let indent = MarkdownPresentation.indentWidth(for: item.indentLevel)
                    let lineStartX = container.lineFragmentPadding + indent
                    // Align vertically with the optical cap-height midpoint of the first text line.
                    let opticalCenterY = lineRect.minY + font.ascender - font.capHeight * 0.46

                    switch item.kind {
                    case .bullet:
                        let centerInText = CGPoint(x: lineStartX + gutterWidth * 0.40 + inset.left,
                                                   y: opticalCenterY + inset.top)
                        let center = textView.convert(centerInText, to: self)
                        if bounds.insetBy(dx: -8, dy: -8).contains(center) {
                            dots.append(center)
                        }

                    case .checklist(let checked):
                        let iconVisualWidth = min(gutterWidth - 8, font.pointSize * 1.15)
                        let circleCenterX = lineStartX + iconVisualWidth * 0.5 + inset.left
                        let center = textView.convert(CGPoint(x: circleCenterX, y: opticalCenterY + inset.top), to: self)
                        let hitSize: CGFloat = 44
                        let frame = CGRect(x: center.x - hitSize / 2,
                                           y: center.y - hitSize / 2,
                                           width: hitSize,
                                           height: hitSize)
                        guard frame.intersects(self.bounds) else { continue }
                        let location = item.marker.location
                        visible.insert(location)
                        updateButton(at: location, in: frame, checked: checked, label: item.label)

                    case .ordered:
                        break
                    }
                }
            }
        }
        for location in Set(buttons.keys).subtracting(visible) {
            buttons.removeValue(forKey: location)?.removeFromSuperview()
        }
        accessibilityElements = buttons.keys.sorted().compactMap { buttons[$0] }
        setNeedsDisplay()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        buttons.values.contains { $0.frame.contains(point) }
    }

    override func draw(_ rect: CGRect) {
        UIColor.label.setFill()
        for dot in dots {
            UIBezierPath(ovalIn: CGRect(x: dot.x - dotRadius, y: dot.y - dotRadius,
                                        width: 2 * dotRadius, height: 2 * dotRadius)).fill()
        }
    }

    private func ensureSymbolImages(for font: UIFont) {
        let size = round(font.pointSize * 1.15)
        guard cachedSymbolFontSize != size || cachedCheckedImage == nil || cachedUncheckedImage == nil else { return }
        cachedSymbolFontSize = size
        let uncheckedConfig = UIImage.SymbolConfiguration(pointSize: size, weight: .regular)
        let checkedConfig = UIImage.SymbolConfiguration(pointSize: size, weight: .medium)
        cachedUncheckedImage = UIImage(systemName: "circle", withConfiguration: uncheckedConfig)
        cachedCheckedImage = UIImage(systemName: "checkmark.circle.fill", withConfiguration: checkedConfig)
    }

    private func updateButton(at location: Int, in rect: CGRect, checked: Bool, label: String) {
        let button: UIButton
        if let existing = buttons[location] {
            button = existing
        } else {
            button = UIButton(type: .system)
            button.addAction(UIAction { [weak self] _ in
                self?.haptic.selectionChanged()
                self?.onToggle?(location)
            }, for: .touchUpInside)
            addSubview(button)
            buttons[location] = button
        }
        let image = checked ? cachedCheckedImage : cachedUncheckedImage
        if button.image(for: .normal) !== image {
            button.setImage(image, for: .normal)
        }
        button.tintColor = checked ? .systemBlue : Self.uncheckedTint
        button.accessibilityLabel = label.isEmpty ? "Checklist item" : label
        button.accessibilityValue = checked ? "Completed" : "Incomplete"
        button.accessibilityHint = checked ? "Marks this item incomplete" : "Marks this item complete"
        button.accessibilityIdentifier = "Checklist item"
        if button.frame != rect {
            button.frame = rect
        }
    }
}

@MainActor
final class MarkdownKeyboard: UIInputView {
    var onBold: (() -> Void)?
    var onBullet: (() -> Void)?
    var onChecklist: (() -> Void)?
    var onMention: ((HouseholdMember) -> Void)?
    var onDismissSuggestions: (() -> Void)?
    var onDismissKeyboard: (() -> Void)?

    private let toolbar = UIToolbar()
    private let suggestions = UIScrollView()
    private let choices = UIStackView()
    private let close = UIButton(type: .close)
    private var roster: HouseholdRoster?
    private var query: String?
    private var configured = false
    private var usesLargeText = false
    private lazy var boldItem = UIBarButtonItem(image: UIImage(systemName: "bold"), primaryAction:
        UIAction { [weak self] _ in self?.onBold?() }
    )
    private lazy var bulletsItem = UIBarButtonItem(image: UIImage(systemName: "list.bullet"), primaryAction:
        UIAction { [weak self] _ in self?.onBullet?() }
    )
    private lazy var checklistItem = UIBarButtonItem(image: UIImage(systemName: "checklist"), primaryAction:
        UIAction { [weak self] _ in self?.onChecklist?() }
    )
    private lazy var mentionItem = UIBarButtonItem(image: UIImage(systemName: "at"), menu: nil)
    private lazy var dismissItem = UIBarButtonItem(image: UIImage(systemName: "keyboard.chevron.compact.down"), primaryAction:
        UIAction { [weak self] _ in self?.onDismissKeyboard?() }
    )

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 48), inputViewStyle: .keyboard)
        translatesAutoresizingMaskIntoConstraints = true
        autoresizingMask = [.flexibleWidth]
        boldItem.accessibilityLabel = "Bold"
        bulletsItem.accessibilityLabel = "Bulleted List"
        checklistItem.accessibilityLabel = "Checklist"
        mentionItem.accessibilityLabel = "Mention"
        dismissItem.accessibilityLabel = "Dismiss keyboard"

        toolbar.items = [
            boldItem,
            bulletsItem,
            checklistItem,
            mentionItem,
            .flexibleSpace(),
            dismissItem,
        ]
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        suggestions.translatesAutoresizingMaskIntoConstraints = false
        choices.translatesAutoresizingMaskIntoConstraints = false
        close.translatesAutoresizingMaskIntoConstraints = false
        choices.axis = .horizontal
        choices.spacing = 6
        suggestions.showsHorizontalScrollIndicator = false
        close.accessibilityLabel = "Dismiss mention suggestions"
        close.addAction(UIAction { [weak self] _ in self?.onDismissSuggestions?() }, for: .touchUpInside)

        addSubview(toolbar)
        addSubview(suggestions)
        addSubview(close)
        suggestions.addSubview(choices)
        NSLayoutConstraint.activate([
            toolbar.leadingAnchor.constraint(equalTo: leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: trailingAnchor),
            toolbar.topAnchor.constraint(equalTo: topAnchor),
            toolbar.bottomAnchor.constraint(equalTo: bottomAnchor),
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
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    func updateActiveFormats(_ formats: NoteMarkdown.ActiveFormats) {
        boldItem.isSelected = formats.isBold
        bulletsItem.isSelected = formats.isBullet
        checklistItem.isSelected = formats.isChecklist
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
        mentionItem.menu = UIMenu(children: actions.isEmpty ? [UIAction(title: status, attributes: .disabled) { _ in }] : actions)
        mentionItem.accessibilityHint = largeText && query != nil ? "Shows matching household members" : nil

        // Prefer the system menu when large labels cannot fit in a one-line keyboard bar.
        let showsSuggestions = query != nil && !largeText
        toolbar.isHidden = showsSuggestions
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
        suggestions.setContentOffset(.zero, animated: false)
    }
}

private extension NSString {
    func utf16Equals(_ text: String) -> Bool { (self as String).utf16.elementsEqual(text.utf16) }
}
