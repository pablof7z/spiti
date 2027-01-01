import UIKit
import SpitiDesignSystem
import SpitiCore

enum SegmentedAutocompleteTrigger: Equatable {
    case mention(query: String, range: NSRange)
    case hashtag(query: String, range: NSRange)

    var range: NSRange {
        switch self {
        case .mention(_, let r), .hashtag(_, let r): return r
        }
    }

    /// Detects an active `@query` or `#query` token immediately preceding `caretLocation` in `text`.
    static func detect(in text: String, caretLocation: Int) -> SegmentedAutocompleteTrigger? {
        let ns = text as NSString
        guard caretLocation > 0, caretLocation <= ns.length else { return nil }
        let lastNL = ns.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: caretLocation))
        let lineStart = lastNL.location == NSNotFound ? 0 : NSMaxRange(lastNL)
        let currentLineNS = ns.substring(with: NSRange(location: lineStart, length: caretLocation - lineStart)) as NSString
        guard currentLineNS.length > 0 else { return nil }

        // Walk backwards until whitespace or start of line
        var tokenStart = currentLineNS.length
        while tokenStart > 0 {
            let ch = currentLineNS.character(at: tokenStart - 1)
            if ch == 32 || ch == 9 || ch == 0x2028 || ch == 0xFFFC { break }
            tokenStart -= 1
        }
        let tokenLen = currentLineNS.length - tokenStart
        guard tokenLen >= 1 else { return nil }
        let token = currentLineNS.substring(with: NSRange(location: tokenStart, length: tokenLen))
        let fullRange = NSRange(location: lineStart + tokenStart, length: tokenLen)

        if token.hasPrefix("@") {
            let query = String(token.dropFirst())
            // Ignore emails (when preceded immediately by non-whitespace is already filtered above)
            guard !query.contains("@") else { return nil }
            return .mention(query: query, range: fullRange)
        }
        if token.hasPrefix("#") {
            // Do not trigger hashtag autocomplete on heading syntax like "##" or "###"
            let query = String(token.dropFirst())
            guard !query.hasPrefix("#") else { return nil }
            return .hashtag(query: query, range: fullRange)
        }
        return nil
    }
}

struct SegmentedAutocompleteItem: Equatable {
    enum Kind: Equatable {
        case member(name: String, reference: String)
        case page(title: String, relativeLink: String, icon: String?)
        case tag(String)
    }

    let id: String
    let displayText: String
    let subtitle: String?
    let emoji: String?
    let systemImage: String?
    let textColor: UIColor?
    let kind: Kind

    @MainActor
    static func items(
        for trigger: SegmentedAutocompleteTrigger,
        store: WorkspaceStore,
        currentPath: String
    ) -> [SegmentedAutocompleteItem] {
        switch trigger {
        case .hashtag(let query, _):
            let lowered = query.lowercased()
            let matching = store.index.allTags
                .filter { lowered.isEmpty || $0.tag.lowercased().contains(lowered) }
                .prefix(10)
            return matching.map { summary in
                SegmentedAutocompleteItem(
                    id: "tag:\(summary.tag)",
                    displayText: "#\(summary.tag)",
                    subtitle: nil,
                    emoji: nil,
                    systemImage: nil,
                    textColor: HashtagColor.foreground(for: summary.tag),
                    kind: .tag(summary.tag)
                )
            }

        case .mention(let query, _):
            let lowered = query.lowercased()
            var results: [SegmentedAutocompleteItem] = []

            // 1. Household members
            if let roster = store.roster {
                for member in roster.choices where lowered.isEmpty || member.name.lowercased().contains(lowered) {
                    results.append(SegmentedAutocompleteItem(
                        id: "member:\(member.id.uuidString)",
                        displayText: member.name,
                        subtitle: "Member",
                        emoji: nil,
                        systemImage: "person.circle.fill",
                        textColor: nil,
                        kind: .member(name: member.name, reference: member.reference(in: roster))
                    ))
                }
            }

            // 1b. Enabled plugin entities (ephemeral & permanent agents — never written to .household.json)
            for entity in store.pluginHost.mentionEntities(query: query) {
                results.append(SegmentedAutocompleteItem(
                    id: "plugin-entity:\(entity.id)",
                    displayText: entity.displayName,
                    subtitle: entity.statusText ?? entity.section.title,
                    emoji: nil,
                    systemImage: entity.section == .activeEphemeral ? "bolt.circle.fill" : "sparkles",
                    textColor: nil,
                    kind: .member(
                        name: entity.displayName,
                        reference: "[\(entity.displayName)](\(entity.referenceURI))"
                    )
                ))
            }

            // 2. Workspace pages
            let pages = store.index.entries.filter { entry in
                guard entry.isDiscoveryAdmitted else { return false }
                guard store.showHiddenPaths || !entry.isHidden else { return false }
                guard entry.path.caseInsensitiveCompare(currentPath) != .orderedSame else { return false }
                if lowered.isEmpty { return true }
                return entry.title.lowercased().contains(lowered)
                    || entry.path.lowercased().contains(lowered)
            }.prefix(10)

            for entry in pages {
                let relLink = WorkspacePath.relativeLink(from: currentPath, to: entry.path)
                results.append(SegmentedAutocompleteItem(
                    id: "page:\(entry.path)",
                    displayText: entry.title,
                    subtitle: entry.directoryLabel,
                    emoji: entry.icon,
                    systemImage: entry.icon == nil ? "doc.text" : nil,
                    textColor: nil,
                    kind: .page(title: entry.title, relativeLink: relLink, icon: entry.icon)
                ))
            }

            return Array(results.prefix(12))
        }
    }
}

/// Floating Apple Notes-style autocomplete popover anchored right below the caret.
@MainActor
final class SegmentedAutocompletePopover: UIView, UITableViewDataSource, UITableViewDelegate {
    private let tableView = UITableView(frame: .zero, style: .plain)
    private var items: [SegmentedAutocompleteItem] = []
    private(set) var selectedIndex: Int = 0
    var onSelect: ((SegmentedAutocompleteItem) -> Void)?

    var isVisible: Bool {
        superview != nil && !isHidden && !items.isEmpty
    }

    override var canBecomeFocused: Bool { false }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        focusGroupIdentifier = nil
        backgroundColor = .secondarySystemGroupedBackground
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = UIColor.separator.cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 14
        layer.shadowOffset = CGSize(width: 0, height: 6)

        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = true
        tableView.allowsFocus = false
        tableView.focusGroupIdentifier = nil
        tableView.layer.cornerRadius = 14
        tableView.clipsToBounds = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 36
        tableView.contentInset = UIEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tableView)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: topAnchor),
            tableView.leadingAnchor.constraint(equalTo: leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        layer.borderColor = UIColor.separator.cgColor
    }

    func update(items: [SegmentedAutocompleteItem], anchoredTo caretRect: CGRect, in textView: UITextView) {
        guard !items.isEmpty, let window = textView.window else {
            dismiss()
            return
        }
        let itemsChanged = self.items != items
        self.items = items
        self.selectedIndex = min(selectedIndex, max(0, items.count - 1))
        if itemsChanged {
            tableView.reloadData()
        }

        let rowHeight: CGFloat = 36
        let maxVisible = min(items.count, 7)
        let height = CGFloat(maxVisible) * rowHeight + 12
        let width: CGFloat = 250

        let caretInWindow = textView.convert(caretRect, to: window)
        var x = caretInWindow.minX
        let maxX = window.bounds.width - width - 12
        x = max(12, min(x, maxX))

        var y = caretInWindow.maxY + 6
        if y + height > window.bounds.height - 20 {
            y = max(12, caretInWindow.minY - height - 6)
        }

        let newFrame = CGRect(x: x, y: y, width: width, height: height)
        if frame != newFrame {
            frame = newFrame
        }
        if superview !== window {
            window.addSubview(self)
        }
        if isHidden {
            isHidden = false
        }
        if itemsChanged || tableView.indexPathForSelectedRow?.row != selectedIndex {
            selectRow(selectedIndex)
        }
    }

    func dismiss() {
        guard !isHidden || !items.isEmpty else { return }
        items = []
        selectedIndex = 0
        isHidden = true
        tableView.reloadData()
    }

    func detach() {
        dismiss()
        removeFromSuperview()
    }

    func moveSelection(by delta: Int) {
        guard !items.isEmpty else { return }
        selectedIndex = (selectedIndex + delta + items.count) % items.count
        selectRow(selectedIndex)
    }

    func acceptCurrentSelection() -> Bool {
        guard isVisible, items.indices.contains(selectedIndex) else { return false }
        let chosen = items[selectedIndex]
        dismiss()
        onSelect?(chosen)
        return true
    }

    private func selectRow(_ index: Int) {
        guard items.indices.contains(index) else { return }
        let indexPath = IndexPath(row: index, section: 0)
        tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
        tableView.scrollToRow(at: indexPath, at: .none, animated: false)
    }

    // MARK: - UITableViewDataSource & Delegate

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        items.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell")
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: "cell")
        // UIKit can request a previously scheduled row after suggestions have changed.
        guard items.indices.contains(indexPath.row) else {
            cell.contentConfiguration = nil
            return cell
        }
        let item = items[indexPath.row]
        var config = cell.defaultContentConfiguration()
        if let emoji = item.emoji {
            config.text = "\(emoji) \(item.displayText)"
        } else {
            config.text = item.displayText
        }
        config.textProperties.font = .preferredFont(forTextStyle: .subheadline)
        config.textProperties.lineBreakMode = .byTruncatingMiddle
        config.textProperties.color = item.textColor ?? .label
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            config.secondaryText = subtitle
            config.secondaryTextProperties.font = .preferredFont(forTextStyle: .caption2)
            config.secondaryTextProperties.color = .secondaryLabel
        }
        if let symbol = item.systemImage {
            config.image = UIImage(systemName: symbol)
            config.imageProperties.tintColor = .secondaryLabel
            config.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        }
        config.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12)
        cell.contentConfiguration = config
        cell.backgroundColor = .clear
        let bg = UIView()
        bg.backgroundColor = UIColor.label.withAlphaComponent(0.1)
        bg.layer.cornerRadius = 8
        cell.selectedBackgroundView = bg
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard items.indices.contains(indexPath.row) else { return }
        let chosen = items[indexPath.row]
        dismiss()
        onSelect?(chosen)
    }
}
