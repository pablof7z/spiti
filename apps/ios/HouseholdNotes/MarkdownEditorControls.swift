import UIKit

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

        // Prefer the system menu when large labels cannot fit in a one-line keyboard bar.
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
