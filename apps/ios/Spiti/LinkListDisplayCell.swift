import UIKit

/// Shared pure-UIKit self-sizing collection view for link lists (both read-only and editable).
final class SelfSizingLinkListCollectionView: UICollectionView {
    private(set) static var makeUIViewCount: Int = 0
    private(set) static var dismantleUIViewCount: Int = 0

    static func recordMakeUIView() {
        makeUIViewCount &+= 1
    }

    static func recordDismantleUIView() {
        dismantleUIViewCount &+= 1
    }

    static func separatorConfiguration(
        base: UIListSeparatorConfiguration,
        isLastRow: Bool,
        showsBottomSeparatorOnLastRow: Bool,
        hasAnyIcon: Bool,
        isAccessibilitySize: Bool
    ) -> UIListSeparatorConfiguration {
        var config = base
        let iconSize = LinkListDisplayCell.iconPointSize(isAccessibilitySize: isAccessibilitySize)
        let leading: CGFloat = hasAnyIcon ? (20 + iconSize + LinkListDisplayCell.imageToTextPadding) : 20
        config.topSeparatorVisibility = .hidden
        config.bottomSeparatorInsets = NSDirectionalEdgeInsets(top: 0, leading: leading, bottom: 0, trailing: 0)
        if isLastRow && !showsBottomSeparatorOnLastRow {
            config.bottomSeparatorVisibility = .hidden
        } else {
            config.bottomSeparatorVisibility = .visible
        }
        return config
    }

    static func makePlainListLayout(
        itemSeparatorHandler: @escaping (IndexPath, UIListSeparatorConfiguration) -> UIListSeparatorConfiguration,
        leadingSwipeActions: UICollectionLayoutListConfiguration.SwipeActionsConfigurationProvider? = nil,
        trailingSwipeActions: UICollectionLayoutListConfiguration.SwipeActionsConfigurationProvider? = nil
    ) -> UICollectionViewCompositionalLayout {
        var listConfig = UICollectionLayoutListConfiguration(appearance: .plain)
        listConfig.backgroundColor = .clear
        listConfig.showsSeparators = true
        listConfig.headerTopPadding = 0
        listConfig.leadingSwipeActionsConfigurationProvider = leadingSwipeActions
        listConfig.trailingSwipeActionsConfigurationProvider = trailingSwipeActions
        listConfig.itemSeparatorHandler = itemSeparatorHandler
        return UICollectionViewCompositionalLayout.list(using: listConfig)
    }

    static func makeConfigured(layout: UICollectionViewLayout) -> SelfSizingLinkListCollectionView {
        let collectionView = SelfSizingLinkListCollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.isScrollEnabled = false
        collectionView.alwaysBounceVertical = false
        collectionView.showsVerticalScrollIndicator = false
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.allowsSelection = true
        return collectionView
    }

    private var pendingIntrinsicInvalidation = false
    private(set) var lastMeasuredHeight: CGFloat = 0
    private var lastInvalidatedHeight: CGFloat?
    private var lastInvalidatedWidth: CGFloat?

    func resetMeasuredHeightTracking(clearCached: Bool = false) {
        lastInvalidatedHeight = nil
        lastInvalidatedWidth = nil
        if clearCached {
            lastMeasuredHeight = 0
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        let contentHeight = ceil(collectionViewLayout.collectionViewContentSize.height)
        guard contentHeight > 0 else { return }
        lastMeasuredHeight = contentHeight
        if abs(bounds.height - contentHeight) > 0.5,
           lastInvalidatedHeight != contentHeight || abs((lastInvalidatedWidth ?? -1) - bounds.width) > 0.5 {
            lastInvalidatedHeight = contentHeight
            lastInvalidatedWidth = bounds.width
            scheduleIntrinsicContentSizeInvalidation()
        }
    }

    func scheduleIntrinsicContentSizeInvalidation() {
        guard !pendingIntrinsicInvalidation else { return }
        pendingIntrinsicInvalidation = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingIntrinsicInvalidation = false
            self.invalidateIntrinsicContentSize()
        }
    }

    override var intrinsicContentSize: CGSize {
        let contentHeight = ceil(collectionViewLayout.collectionViewContentSize.height)
        let resolvedHeight = contentHeight > 0 ? contentHeight : lastMeasuredHeight
        return CGSize(width: UIView.noIntrinsicMetric, height: max(1, resolvedHeight))
    }
}

/// Capsule status badge rendered as a trailing cell accessory in link lists.
final class LinkListStatusPillView: UIView {
    private let label = UILabel()

    init(status: String) {
        super.init(frame: .zero)
        isAccessibilityElement = false
        backgroundColor = HashtagColor.solidUIColor(forSlot: HashtagColor.slot(for: status)).withAlphaComponent(0.13)
        clipsToBounds = true

        let baseFont = UIFont.preferredFont(forTextStyle: .caption2)
        let descriptor = baseFont.fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.medium]
        ])
        label.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: UIFont(descriptor: descriptor, size: baseFont.pointSize))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = HashtagColor.foreground(for: status)
        label.text = status
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            widthAnchor.constraint(lessThanOrEqualToConstant: 140)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}

/// View model for a single non-editing link-list display row.
final class WorkspaceUnreadBadgeView: UIView {
    #if targetEnvironment(macCatalyst)
    static let diameter: CGFloat = 8
    #else
    static let diameter: CGFloat = 9
    #endif

    init() {
        let diameter = Self.diameter
        super.init(frame: CGRect(x: 0, y: 0, width: diameter, height: diameter))
        backgroundColor = .spitiAccent
        layer.cornerRadius = diameter / 2
        isAccessibilityElement = false
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var intrinsicContentSize: CGSize {
        CGSize(width: Self.diameter, height: Self.diameter)
    }
}

struct NotesRowMetadata: Equatable {
    struct Field: Equatable {
        let label: String
        let text: String
        var isStatus = false
    }

    var showsUnread = false
    var fields: [Field] = []
}

@MainActor
enum NotesRowPropertyCatalog {
    struct Option: Identifiable {
        let key: RowPropertyKey
        let label: String
        var id: RowPropertyKey { key }
    }

    static func options(in store: WorkspaceStore) -> [Option] {
        let keys = Set(store.linkMetadataAllPropertyKeys + store.propertyRegistry.allRegisteredKeys)
        return [
            Option(key: .status, label: "Status"),
            Option(key: .updatedAt, label: "Updated"),
            Option(key: .unread, label: "Unread"),
        ] + keys.sorted().compactMap { key in
            let identity = RowPropertyKey.custom(key)
            guard identity.customName != "status" else { return nil }
            return Option(key: identity, label: key)
        }
    }

    static func project(
        _ entry: WorkspaceEntrySummary,
        selection: [RowPropertyKey],
        isUnread: Bool,
        store: WorkspaceStore
    ) -> NotesRowMetadata {
        let fields = selection.compactMap { key -> NotesRowMetadata.Field? in
            switch key {
            case .unread:
                return nil
            case .updatedAt:
                guard entry.updatedAt > .distantPast else { return nil }
                return .init(label: "Updated", text: PathMetadataValue.date(entry.updatedAt).displayText())
            case .status:
                guard let raw = entry.frontmatterProperties["status"],
                      let text = PropertySchema.parseYAMLScalar(raw), !text.isEmpty else { return nil }
                return .init(label: "Status", text: text, isStatus: true)
            default:
                guard let name = key.customName else { return nil }
                if let raw = entry.frontmatterProperties[name] {
                    let type = store.propertyRegistry.resolvedType(forKey: name, sampleRawValue: raw)
                    let text = PropertySchema.formattedSummaryValue(
                        PropertySchema.parseValue(raw, as: type),
                        raw: raw,
                        roster: store.roster
                    )
                    return text.isEmpty ? nil : .init(label: name, text: text)
                }
                guard let metadata = store.readOnlyMetadataFields(for: entry.path).first(where: { $0.key == name }) else {
                    return nil
                }
                return .init(label: metadata.label, text: metadata.value.displayText(roster: store.roster))
            }
        }
        return NotesRowMetadata(showsUnread: isUnread && selection.contains(.unread), fields: fields)
    }
}

struct LinkListDisplayRow {
    enum MissingIconBehavior {
        /// Reserve an empty transparent icon slot when other rows in the list have icons.
        case blankPlaceholder
        /// Show a fallback SF Symbol (`link` or `doc.text`) when other rows in the list have icons.
        case systemSymbol
    }

    let title: String
    let subtitle: String?
    let emojiIcon: String?
    let iconImage: UIImage?
    let statusBadge: String?
    let isExternal: Bool
    var isArchived: Bool = false
    var isDimmed: Bool = false
    let listHasAnyIcon: Bool
    let missingIconBehavior: MissingIconBehavior
    let accessibilityIdentifier: String
    var notesMetadata = NotesRowMetadata()

    static func emojiIcon(from rawIcon: String?) -> String? {
        guard let raw = rawIcon?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              WorkspacePath.attachmentKind(for: raw) != .image else {
            return nil
        }
        return raw
    }

    @MainActor
    static func forEntry(
        _ entry: WorkspaceEntrySummary?,
        title: String,
        iconImage: UIImage?,
        isExternal: Bool,
        isDimmed: Bool = false,
        listHasAnyIcon: Bool,
        missingIconBehavior: MissingIconBehavior = .systemSymbol,
        accessibilityIdentifier: String
    ) -> LinkListDisplayRow {
        let emoji = iconImage == nil ? emojiIcon(from: entry?.icon) : nil
        let descriptions = SegmentedProseTextView.bulletLinkDescriptions(for: entry)
        let subtitle = descriptions.short ?? descriptions.long
        let statusBadge = entry?.isArchived == true ? "Archived" : nil
        return LinkListDisplayRow(
            title: title,
            subtitle: subtitle,
            emojiIcon: emoji,
            iconImage: iconImage,
            statusBadge: statusBadge,
            isExternal: isExternal,
            isArchived: entry?.isArchived == true,
            isDimmed: isDimmed,
            listHasAnyIcon: listHasAnyIcon,
            missingIconBehavior: missingIconBehavior,
            accessibilityIdentifier: accessibilityIdentifier
        )
    }
}

/// Shared pure-UIKit cell powering both read-only (`NativeMarkdownLinkListView`)
/// and editable (`NativeEditableLinkListCollectionView`) non-editing link rows.
final class LinkListDisplayCell: UICollectionViewListCell {
    static let verticalRowPadding: CGFloat = 10
    static let imageToTextPadding: CGFloat = 16

    var minimumRowHeight: CGFloat = 0

    override func prepareForReuse() {
        super.prepareForReuse()
        minimumRowHeight = 0
        contentView.alpha = 1.0
    }

    override func preferredLayoutAttributesFitting(
        _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        let attributes = super.preferredLayoutAttributesFitting(layoutAttributes)
        if minimumRowHeight > 0, attributes.frame.size.height < minimumRowHeight {
            attributes.frame.size.height = minimumRowHeight
        }
        return attributes
    }

    func configure(
        row: LinkListDisplayRow,
        appearance: AppearanceSettings,
        isAccessibilitySize: Bool
    ) {
        var content = UIListContentConfiguration.subtitleCell()
        content.text = row.title
        content.textProperties.font = AppearanceTypography.uiFont(
            for: appearance.bodyFont,
            textStyle: .body,
            weight: .medium,
            fontSize: appearance.fontSize
        )
        content.textProperties.color = row.isArchived ? .secondaryLabel : .label
        content.textProperties.numberOfLines = isAccessibilitySize ? 0 : 2

        if let subtitle = row.subtitle, !subtitle.isEmpty {
            content.secondaryText = subtitle
            content.secondaryTextProperties.font = AppearanceTypography.uiFont(
                for: appearance.bodyFont,
                textStyle: .subheadline,
                fontSize: appearance.fontSize
            )
            content.secondaryTextProperties.color = .secondaryLabel
            content.secondaryTextProperties.numberOfLines = isAccessibilitySize ? 0 : 2
        }
        content.textToSecondaryTextVerticalPadding = 3
        content.imageToTextPadding = Self.imageToTextPadding

        let iconPointSize = Self.iconPointSize(isAccessibilitySize: isAccessibilitySize)
        let iconSize = CGSize(width: iconPointSize, height: iconPointSize)
        if let iconImage = row.iconImage {
            content.image = Self.scaledIcon(iconImage, pointSize: iconPointSize, cornerRadius: 6)
            content.imageProperties.maximumSize = iconSize
            content.imageProperties.reservedLayoutSize = iconSize
        } else if let emojiIcon = row.emojiIcon {
            content.image = Self.emojiImage(emojiIcon, pointSize: iconPointSize * 0.82)
            content.imageProperties.maximumSize = iconSize
            content.imageProperties.reservedLayoutSize = iconSize
        } else if row.listHasAnyIcon {
            switch row.missingIconBehavior {
            case .blankPlaceholder:
                content.image = Self.placeholderIcon(pointSize: iconPointSize)
            case .systemSymbol:
                content.image = Self.fallbackSymbolIcon(isExternal: row.isExternal, pointSize: iconPointSize)
                content.imageProperties.tintColor = .secondaryLabel
            }
            content.imageProperties.maximumSize = iconSize
            content.imageProperties.reservedLayoutSize = iconSize
        } else {
            content.image = nil
        }

        content.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: Self.verticalRowPadding,
            leading: 20,
            bottom: Self.verticalRowPadding,
            trailing: 20
        )
        self.contentConfiguration = content
        self.minimumRowHeight = Self.minimumRowHeight(isAccessibilitySize: isAccessibilitySize)

        let rowAlpha: CGFloat = row.isDimmed ? ViewStickyRetention.nonMatchingOpacity : 1.0
        self.contentView.alpha = rowAlpha

        var trailingAccessories: [UICellAccessory] = []
        if row.notesMetadata.showsUnread {
            let badge = WorkspaceUnreadBadgeView()
            badge.accessibilityIdentifier = "notes-row-unread-badge"
            trailingAccessories.append(.customView(configuration: .init(
                customView: badge, placement: .leading(displayed: .always), reservedLayoutWidth: .actual
            )))
        }
        if !row.notesMetadata.fields.isEmpty {
            let stack = UIStackView()
            stack.axis = .vertical
            stack.alignment = .trailing
            stack.spacing = 2
            stack.alpha = rowAlpha
            stack.isAccessibilityElement = false
            stack.accessibilityIdentifier = "notes-row-properties"
            for field in row.notesMetadata.fields {
                if field.isStatus {
                    stack.addArrangedSubview(LinkListStatusPillView(status: field.text))
                } else {
                    let label = UILabel()
                    label.text = field.text
                    label.font = .preferredFont(forTextStyle: .caption1)
                    label.adjustsFontForContentSizeCategory = true
                    label.textColor = .secondaryLabel
                    label.numberOfLines = 0
                    label.textAlignment = .right
                    label.isAccessibilityElement = false
                    stack.addArrangedSubview(label)
                }
            }
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: isAccessibilitySize ? 140 : 160).isActive = true
            trailingAccessories.append(.customView(configuration: .init(
                customView: stack, placement: .trailing(displayed: .always), reservedLayoutWidth: .actual
            )))
        }
        if let statusBadge = row.statusBadge, !statusBadge.isEmpty {
            let pillView = LinkListStatusPillView(status: statusBadge)
            pillView.alpha = rowAlpha
            trailingAccessories.append(.customView(configuration: .init(
                customView: pillView,
                placement: .trailing(displayed: .always),
                reservedLayoutWidth: .actual
            )))
        }

        if row.isExternal {
            let symbolConfig = UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium)
            let imageView = UIImageView(image: UIImage(systemName: "arrow.up.right", withConfiguration: symbolConfig))
            imageView.tintColor = .tertiaryLabel
            imageView.alpha = rowAlpha
            imageView.isAccessibilityElement = false
            trailingAccessories.append(.customView(configuration: .init(
                customView: imageView,
                placement: .trailing(displayed: .always),
                reservedLayoutWidth: .actual
            )))
        } else {
            trailingAccessories.append(.disclosureIndicator())
        }
        self.accessories = trailingAccessories

        self.configurationUpdateHandler = { listCell, state in
            var bg = UIBackgroundConfiguration.listCell().updated(for: state)
            if !state.isSelected && !state.isHighlighted {
                bg.backgroundColor = .clear
            }
            listCell.backgroundConfiguration = bg
        }

        self.accessibilityIdentifier = row.accessibilityIdentifier
        var accessibilityValues = [row.isDimmed ? "No longer matches filter" : nil, row.statusBadge].compactMap { $0 }
        if row.notesMetadata.showsUnread { accessibilityValues.append("Unread changes") }
        accessibilityValues.append(contentsOf: row.notesMetadata.fields.map { "\($0.label), \($0.text)" })
        self.accessibilityValue = accessibilityValues.isEmpty ? nil : accessibilityValues.joined(separator: ", ")
        self.accessibilityHint = row.isExternal ? "Opens external link" : "Opens page"
        self.accessibilityTraits = .button
    }

    static func iconPointSize(isAccessibilitySize: Bool) -> CGFloat {
        isAccessibilitySize ? 34 : 28
    }

    static func minimumRowHeight(isAccessibilitySize: Bool) -> CGFloat {
        iconPointSize(isAccessibilitySize: isAccessibilitySize) + verticalRowPadding * 2
    }

    static func placeholderIcon(pointSize: CGFloat) -> UIImage {
        let size = CGSize(width: pointSize, height: pointSize)
        return UIGraphicsImageRenderer(size: size).image { _ in }
            .withRenderingMode(.alwaysOriginal)
    }

    static func fallbackSymbolIcon(isExternal: Bool, pointSize: CGFloat) -> UIImage {
        let symbolName = isExternal ? "link" : "doc.text"
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: pointSize * 0.56, weight: .regular)
        let symbol = UIImage(systemName: symbolName, withConfiguration: symbolConfig)
        let canvas = CGSize(width: pointSize, height: pointSize)
        return UIGraphicsImageRenderer(size: canvas).image { _ in
            guard let symbol else { return }
            let drawSize = symbol.size
            let origin = CGPoint(
                x: (pointSize - drawSize.width) / 2,
                y: (pointSize - drawSize.height) / 2
            )
            symbol.draw(in: CGRect(origin: origin, size: drawSize))
        }.withRenderingMode(.alwaysTemplate)
    }

    static func emojiImage(_ icon: String, pointSize: CGFloat) -> UIImage {
        let text = icon as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: pointSize)]
        let measured = text.size(withAttributes: attributes)
        let side = max(ceil(measured.width), ceil(measured.height), pointSize)
        let canvas = CGSize(width: side, height: side)
        let origin = CGPoint(
            x: (side - measured.width) / 2,
            y: (side - measured.height) / 2
        )
        return UIGraphicsImageRenderer(size: canvas).image { _ in
            text.draw(at: origin, withAttributes: attributes)
        }.withRenderingMode(.alwaysOriginal)
    }

    static func scaledIcon(_ image: UIImage, pointSize: CGFloat, cornerRadius: CGFloat) -> UIImage {
        let targetSize = CGSize(width: pointSize, height: pointSize)
        let src = image.size
        guard src.width > 0, src.height > 0 else {
            return image.withRenderingMode(.alwaysOriginal)
        }
        let scale = min(targetSize.width / src.width, targetSize.height / src.height)
        let drawSize = CGSize(width: src.width * scale, height: src.height * scale)
        let origin = CGPoint(
            x: (targetSize.width - drawSize.width) / 2,
            y: (targetSize.height - drawSize.height) / 2
        )
        let drawRect = CGRect(origin: origin, size: drawSize)
        return UIGraphicsImageRenderer(size: targetSize).image { _ in
            UIBezierPath(roundedRect: drawRect, cornerRadius: cornerRadius).addClip()
            image.draw(in: drawRect)
        }.withRenderingMode(.alwaysOriginal)
    }
}
