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

@MainActor
final class MarkdownPresentation: NSObject, @preconcurrency NSLayoutManagerDelegate {
    private(set) var document = NoteMarkdown("")
    private var hidden = IndexSet()
    private var lastFont: UIFont?

    func update(_ textView: UITextView) {
        guard textView.markedTextRange == nil else { return }
        let text = textView.text ?? ""
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: textView.traitCollection)
        let changed = !document.source.utf16Equals(text)
        guard changed || lastFont != font else { return }
        if changed { document = NoteMarkdown(text) }
        lastFont = font

        var suppressed = IndexSet()
        for span in document.boldSpans + document.mentionSpans {
            let label = span.range(at: 1)
            suppressed.insert(integersIn: span.range.location..<label.location)
            suppressed.insert(integersIn: NSMaxRange(label)..<NSMaxRange(span.range))
        }
        let hiddenChanged = hidden != suppressed
        hidden = suppressed

        let storage = textView.textStorage
        let full = NSRange(location: 0, length: storage.length)
        if storage.length > 0 {
            let descriptor = font.fontDescriptor.withSymbolicTraits(.traitBold) ?? font.fontDescriptor
            let bold = UIFont(descriptor: descriptor, size: font.pointSize)
            let checklist = NSMutableParagraphStyle()
            checklist.minimumLineHeight = 44
            storage.beginEditing()
            storage.addAttributes([.font: font, .foregroundColor: UIColor.label], range: full)
            storage.removeAttribute(.kern, range: full)
            storage.removeAttribute(.paragraphStyle, range: full)
            for span in document.boldSpans { storage.addAttribute(.font, value: bold, range: span.range(at: 1)) }
            for span in document.mentionSpans {
                storage.addAttribute(.foregroundColor, value: UIColor.systemBlue, range: span.range(at: 1))
            }
            for item in document.listItems {
                storage.addAttribute(.foregroundColor, value: UIColor.clear, range: item.marker)
                if case .checklist = item.kind {
                    // Reserve a full button target in the text layout, before the editable item label.
                    storage.addAttribute(.paragraphStyle, value: checklist, range: item.line)
                    let marker = document.source.substring(with: item.marker) as NSString
                    let padding = 44 - marker.size(withAttributes: [.font: font]).width
                    if padding > 0 {
                        let glyph = NSRange(location: item.marker.location, length: 1)
                        storage.addAttribute(.kern, value: padding, range: glyph)
                    }
                }
            }
            storage.endEditing()
            if hiddenChanged {
                textView.layoutManager.invalidateGlyphs(forCharacterRange: full, changeInLength: 0, actualCharacterRange: nil)
            }
        }
        textView.typingAttributes = [.font: font, .foregroundColor: UIColor.label]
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
}

@MainActor
final class MarkdownGutter: UIView {
    var onToggle: ((Int) -> Void)?
    private var buttons: [Int: UIButton] = [:]
    private var dots: [CGPoint] = []
    private var dotRadius: CGFloat = 1.8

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
        dotRadius = max(1.8, font.pointSize * 0.09)
        if !items.isEmpty && !textView.bounds.isEmpty {
            let layout = textView.layoutManager
            let container = textView.textContainer
            let inset = textView.textContainerInset
            let bounds = textView.bounds.offsetBy(dx: -inset.left, dy: -inset.top)
            let glyphs = layout.glyphRange(forBoundingRect: bounds, in: container)
            let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            for item in items where NSIntersectionRange(item.marker, characters).length > 0 {
                let glyphRange = layout.glyphRange(forCharacterRange: item.marker, actualCharacterRange: nil)
                let containerRect = layout.boundingRect(forGlyphRange: glyphRange, in: container)
                switch item.kind {
                case .bullet:
                    let rect = textView.convert(containerRect.offsetBy(dx: inset.left, dy: inset.top), to: self)
                    if rect.intersects(self.bounds) { dots.append(CGPoint(x: rect.midX, y: rect.midY)) }
                case .checklist(let checked):
                    let line = layout.lineFragmentRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
                    let target = CGRect(x: containerRect.minX, y: line.minY, width: max(44, containerRect.width), height: line.height)
                    let rect = textView.convert(target.offsetBy(dx: inset.left, dy: inset.top), to: self)
                    guard rect.intersects(self.bounds) else { continue }
                    let location = item.marker.location
                    visible.insert(location)
                    updateButton(at: location, in: rect, checked: checked, label: item.label)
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
            UIBezierPath(ovalIn: CGRect(x: dot.x - dotRadius, y: dot.y - dotRadius, width: 2 * dotRadius, height: 2 * dotRadius)).fill()
        }
    }

    private func updateButton(at location: Int, in rect: CGRect, checked: Bool, label: String) {
        let button: UIButton
        if let existing = buttons[location] {
            button = existing
        } else {
            button = UIButton(type: .system)
            button.addAction(UIAction { [weak self] _ in self?.onToggle?(location) }, for: .touchUpInside)
            addSubview(button)
            buttons[location] = button
        }
        let configuration = UIImage.SymbolConfiguration(textStyle: .body)
        let image = UIImage(systemName: checked ? "checkmark.circle.fill" : "circle", withConfiguration: configuration)
        button.setImage(image, for: .normal)
        button.tintColor = checked ? .systemBlue : .secondaryLabel
        button.accessibilityLabel = label.isEmpty ? "Checklist item" : label
        button.accessibilityValue = checked ? "Completed" : "Incomplete"
        button.accessibilityHint = checked ? "Marks this item incomplete" : "Marks this item complete"
        button.accessibilityIdentifier = "Checklist item"
        button.frame = rect
    }
}

@MainActor
final class MarkdownKeyboard: UIInputView {
    var onBold: (() -> Void)?
    var onBullet: (() -> Void)?
    var onChecklist: (() -> Void)?
    var onMention: ((HouseholdMember) -> Void)?
    var onDismissSuggestions: (() -> Void)?

    private let toolbar = UIToolbar()
    private let suggestions = UIScrollView()
    private let choices = UIStackView()
    private let close = UIButton(type: .close)
    private var roster: HouseholdRoster?
    private var query: String?
    private var configured = false
    private var usesLargeText = false
    private lazy var mentionItem = UIBarButtonItem(image: UIImage(systemName: "at"), menu: nil)

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 44), inputViewStyle: .keyboard)
        translatesAutoresizingMaskIntoConstraints = true
        autoresizingMask = [.flexibleWidth]
        let bold = UIBarButtonItem(image: UIImage(systemName: "bold"), primaryAction:
            UIAction { [weak self] _ in self?.onBold?() }
        )
        bold.accessibilityLabel = "Bold"
        let bullets = UIBarButtonItem(image: UIImage(systemName: "list.bullet"), primaryAction:
            UIAction { [weak self] _ in self?.onBullet?() }
        )
        bullets.accessibilityLabel = "Bulleted List"
        let checklist = UIBarButtonItem(image: UIImage(systemName: "checklist"), primaryAction:
            UIAction { [weak self] _ in self?.onChecklist?() }
        )
        checklist.accessibilityLabel = "Checklist"
        mentionItem.accessibilityLabel = "Mention"
        toolbar.items = [bold, .flexibleSpace(), bullets, .flexibleSpace(), checklist, .flexibleSpace(), mentionItem]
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
