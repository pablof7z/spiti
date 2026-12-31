import SpitiExtensionPoints
import SwiftUI
import UIKit
import SpitiCore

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
        isFirstRow: Bool,
        hasAnyIcon: Bool,
        isAccessibilitySize: Bool
    ) -> UIListSeparatorConfiguration {
        var config = base
        let iconSize = LinkListDisplayCell.iconPointSize(isAccessibilitySize: isAccessibilitySize)
        let leading: CGFloat = hasAnyIcon ? (20 + iconSize + LinkListDisplayCell.imageToTextPadding) : 20
        let insets = NSDirectionalEdgeInsets(top: 0, leading: leading, bottom: 0, trailing: 0)
        config.topSeparatorVisibility = isFirstRow ? .visible : .hidden
        config.topSeparatorInsets = insets
        config.bottomSeparatorVisibility = .visible
        config.bottomSeparatorInsets = insets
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

    func updateRows<Section: Hashable, ID: Hashable>(
        _ source: UICollectionViewDiffableDataSource<Section, ID>,
        section: Section,
        previous: [ID],
        next: [ID],
        reload: [ID] = [],
        reconfigure: [ID],
        layoutChanged: Bool
    ) {
        let dataChanged = previous != next || !reload.isEmpty || !reconfigure.isEmpty
        if dataChanged {
            var snapshot = NSDiffableDataSourceSnapshot<Section, ID>()
            snapshot.appendSections([section])
            snapshot.appendItems(next, toSection: section)
            snapshot.reloadItems(reload)
            snapshot.reconfigureItems(reconfigure)
            source.apply(snapshot, animatingDifferences: false)
        }
        if layoutChanged || dataChanged {
            resetMeasuredHeightTracking(clearCached: next.isEmpty)
            if layoutChanged {
                collectionViewLayout.invalidateLayout()
            }
            setNeedsLayout()
            if previous.count != next.count || !reload.isEmpty || !reconfigure.isEmpty {
                scheduleIntrinsicContentSizeInvalidation()
            }
        }
    }

    func fittingListSize(width: CGFloat?, rowCount: Int, isAccessibilitySize: Bool) -> CGSize? {
        guard let width, width > 0 else { return nil }
        guard rowCount > 0 else { return CGSize(width: width, height: 0) }
        // Do not lay out hosted editing cells from inside a SwiftUI layout pass.
        let contentHeight = ceil(collectionViewLayout.collectionViewContentSize.height)
        let measuredHeight = contentHeight > 0 ? contentHeight : lastMeasuredHeight
        if measuredHeight > 0, bounds.width > 0 {
            return CGSize(width: width, height: max(1, measuredHeight))
        }
        return CGSize(width: width, height: CGFloat(rowCount) * (isAccessibilitySize ? 120 : 68))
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

struct LinkListDisplayRow: Equatable {
    enum MissingIconBehavior {
        /// Reserve an empty transparent icon slot when other rows in the list have icons.
        case blankPlaceholder
        /// Show a fallback SF Symbol (`link` or `doc.text`) when other rows in the list have icons.
        case systemSymbol
    }

    let title: String
    let subtitle: String?
    let icon: ExtensionIcon?
    var fallbackSystemSymbol: String? = nil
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

    static func resolvedStatusBadge(for entry: WorkspaceEntrySummary?) -> String? {
        if entry?.isArchived == true {
            return "Archived"
        }
        guard let raw = entry?.frontmatterProperties["status"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    @MainActor
    static func forPresentation(
        _ presentation: LinkPresentation?,
        entry: WorkspaceEntrySummary?,
        title: String,
        isExternal: Bool,
        isDimmed: Bool = false,
        listHasAnyIcon: Bool,
        missingIconBehavior: MissingIconBehavior = .systemSymbol,
        accessibilityIdentifier: String
    ) -> LinkListDisplayRow {
        let subtitle = presentation?.subtitle ?? {
            let descriptions = SegmentedProseTextView.bulletLinkDescriptions(for: entry)
            return descriptions.short ?? descriptions.long
        }()
        let statusBadge = resolvedStatusBadge(for: entry)
        return LinkListDisplayRow(
            title: title,
            subtitle: subtitle,
            icon: presentation?.icon,
            fallbackSystemSymbol: isExternal ? nil : entry?.defaultSystemIcon,
            statusBadge: statusBadge,
            isExternal: isExternal,
            isArchived: entry?.isArchived == true,
            isDimmed: isDimmed,
            listHasAnyIcon: listHasAnyIcon,
            missingIconBehavior: missingIconBehavior,
            accessibilityIdentifier: accessibilityIdentifier
        )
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
        let icon: ExtensionIcon? = {
            if let iconImage {
                return .image(cacheKey: entry?.path ?? title, image: iconImage)
            }
            if let emoji = emojiIcon(from: entry?.icon) {
                return .text(emoji)
            }
            return entry?.documentKind.typeSpecificSystemIcon.map(ExtensionIcon.systemSymbol)
        }()
        let descriptions = SegmentedProseTextView.bulletLinkDescriptions(for: entry)
        let subtitle = descriptions.short ?? descriptions.long
        let statusBadge = entry?.isArchived == true ? "Archived" : nil
        return LinkListDisplayRow(
            title: title,
            subtitle: subtitle,
            icon: icon,
            fallbackSystemSymbol: isExternal ? nil : entry?.defaultSystemIcon,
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

extension SegmentedProseTextView {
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
}

/// Shared pure-UIKit cell powering both read-only (`NativeMarkdownLinkListView`)
/// and editable (`NativeEditableLinkListCollectionView`) non-editing link rows.
final class LinkListDisplayCell: UICollectionViewListCell, UIPointerInteractionDelegate {
    static let verticalRowPadding: CGFloat = 10
    static let imageToTextPadding: CGFloat = 16

    private let unreadDot = WorkspaceUnreadBadgeView()
    var minimumRowHeight: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        let dotDiameter = WorkspaceUnreadBadgeView.diameter
        unreadDot.accessibilityIdentifier = "notes-row-unread-badge"
        unreadDot.translatesAutoresizingMaskIntoConstraints = false
        unreadDot.isHidden = true
        addSubview(unreadDot)
        NSLayoutConstraint.activate([
            unreadDot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: (20 - dotDiameter) / 2),
            unreadDot.centerYAnchor.constraint(equalTo: centerYAnchor),
            unreadDot.widthAnchor.constraint(equalToConstant: dotDiameter),
            unreadDot.heightAnchor.constraint(equalToConstant: dotDiameter)
        ])
        #if targetEnvironment(macCatalyst)
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hover)
        #else
        addInteraction(UIPointerInteraction(delegate: self))
        #endif
    }

    #if targetEnvironment(macCatalyst)
    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
        let owner = ObjectIdentifier(self)
        switch gesture.state {
        case .began, .changed:
            MacLinkHoverCursor.enter(owner: owner)
        case .ended, .cancelled, .failed:
            MacLinkHoverCursor.exit(owner: owner, restore: .arrow)
        default:
            break
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            MacLinkHoverCursor.exit(owner: ObjectIdentifier(self), restore: .arrow)
        }
    }
    #endif

    func pointerInteraction(
        _ interaction: UIPointerInteraction,
        styleFor region: UIPointerRegion
    ) -> UIPointerStyle? {
        UIPointerStyle(effect: .hover(UITargetedPreview(view: self), preferredTintMode: .overlay, prefersShadow: false, prefersScaledContent: false))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        #if targetEnvironment(macCatalyst)
        MacLinkHoverCursor.exit(owner: ObjectIdentifier(self), restore: .arrow)
        #endif
        minimumRowHeight = 0
        contentView.alpha = 1.0
        unreadDot.isHidden = true
        unreadDot.alpha = 1.0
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
        switch row.icon {
        case .image(_, let iconImage):
            content.image = Self.scaledIcon(iconImage, pointSize: iconPointSize, cornerRadius: 6)
            content.imageProperties.maximumSize = iconSize
            content.imageProperties.reservedLayoutSize = iconSize
        case .text(let emojiIcon):
            content.image = Self.emojiImage(emojiIcon, pointSize: iconPointSize * 0.82)
            content.imageProperties.maximumSize = iconSize
            content.imageProperties.reservedLayoutSize = iconSize
        case .systemSymbol(let symbolName):
            content.image = Self.fallbackSymbolIcon(
                isExternal: false,
                customSymbol: symbolName,
                pointSize: iconPointSize
            )
            content.imageProperties.tintColor = .secondaryLabel
            content.imageProperties.maximumSize = iconSize
            content.imageProperties.reservedLayoutSize = iconSize
        case nil:
            if row.listHasAnyIcon {
                switch row.missingIconBehavior {
                case .blankPlaceholder:
                    content.image = Self.placeholderIcon(pointSize: iconPointSize)
                case .systemSymbol:
                    content.image = Self.fallbackSymbolIcon(
                        isExternal: row.isExternal,
                        customSymbol: row.fallbackSystemSymbol,
                        pointSize: iconPointSize
                    )
                    content.imageProperties.tintColor = .secondaryLabel
                }
                content.imageProperties.maximumSize = iconSize
                content.imageProperties.reservedLayoutSize = iconSize
            } else {
                content.image = nil
            }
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
        unreadDot.isHidden = !row.notesMetadata.showsUnread
        unreadDot.alpha = rowAlpha
        if row.notesMetadata.showsUnread {
            bringSubviewToFront(unreadDot)
        }

        var trailingAccessories: [UICellAccessory] = []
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

    static func fallbackSymbolIcon(
        isExternal: Bool,
        customSymbol: String? = nil,
        pointSize: CGFloat
    ) -> UIImage {
        let symbolName = isExternal ? "link" : (customSymbol ?? NoteDocument.DocumentKind.note.defaultSystemIcon)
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

/// Native display-only list. Callers own discovery, ordering, and navigation.
struct ReadOnlyLinkList: UIViewRepresentable {
    struct Row: Identifiable, Equatable {
        let path: String
        let display: LinkListDisplayRow
        var id: String { path.lowercased() }
    }

    let rows: [Row]
    let appearance: AppearanceSettings
    let hasAnyIcon: Bool
    let isAccessibilitySize: Bool
    let pathCatalog: LogicalPathCatalog
    var surface: NavigationSurface = .view
    let onOpen: (String, Disposition) -> Void
    let contextActions: (String) -> [UIMenuElement]

    @Environment(\.navigationHoverPreview) private var hoverPreview

    func makeCoordinator() -> Coordinator { Coordinator(list: self) }

    func makeUIView(context: Context) -> SelfSizingLinkListCollectionView {
        let coordinator = context.coordinator
        let layout = SelfSizingLinkListCollectionView.makePlainListLayout(itemSeparatorHandler: { [weak coordinator] indexPath, base in
            guard let list = coordinator?.list else { return base }
            return SelfSizingLinkListCollectionView.separatorConfiguration(
                base: base, isFirstRow: indexPath.item == 0,
                hasAnyIcon: list.hasAnyIcon,
                isAccessibilitySize: list.isAccessibilitySize
            )
        })
        let collection = SelfSizingLinkListCollectionView.makeConfigured(layout: layout)
        collection.delegate = coordinator
        coordinator.hoverPreview = hoverPreview
        coordinator.attach(to: collection)
        coordinator.update(self, collection: collection)
        SelfSizingLinkListCollectionView.recordMakeUIView()
        return collection
    }

    func updateUIView(_ collection: SelfSizingLinkListCollectionView, context: Context) {
        context.coordinator.hoverPreview = hoverPreview
        context.coordinator.update(self, collection: collection)
    }

    static func dismantleUIView(_ collection: SelfSizingLinkListCollectionView, coordinator: Coordinator) {
        #if targetEnvironment(macCatalyst)
        coordinator.detachHoverBridge()
        #endif
        SelfSizingLinkListCollectionView.recordDismantleUIView()
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize, uiView collection: SelfSizingLinkListCollectionView, context: Context
    ) -> CGSize? {
        collection.fittingListSize(width: proposal.width, rowCount: rows.count, isAccessibilitySize: isAccessibilitySize)
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate {
        var list: ReadOnlyLinkList
        weak var hoverPreview: NavigationHoverPreviewController?
        private var byID: [String: Row] = [:]
        private var source: UICollectionViewDiffableDataSource<Int, String>?
        #if targetEnvironment(macCatalyst)
        private var hoverBridge: CollectionViewHoverBridge?
        #endif

        init(list: ReadOnlyLinkList) { self.list = list }

        func attach(to collection: UICollectionView) {
            let registration = UICollectionView.CellRegistration<LinkListDisplayCell, String> { [weak self] cell, _, id in
                guard let self, let row = byID[id] else { return }
                cell.configure(row: row.display, appearance: list.appearance, isAccessibilitySize: list.isAccessibilitySize)
            }
            source = UICollectionViewDiffableDataSource(collectionView: collection) { collection, indexPath, id in
                collection.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
            }
            #if targetEnvironment(macCatalyst)
            let bridgeID = ObjectIdentifier(self)
            hoverBridge = CollectionViewHoverBridge(
                collectionView: collection,
                resolveTarget: { [weak self] indexPath in
                    guard let self,
                          let id = source?.itemIdentifier(for: indexPath),
                          let row = byID[id] else { return nil }
                    return NavigationHoverTarget.note(
                        id: "readonly-link-list-\(bridgeID)-\(row.id)",
                        storagePath: row.path,
                        catalog: list.pathCatalog,
                        surface: list.surface,
                        visibility: .modifiersOnly
                    )
                },
                onHoverTargetChange: { [weak self] target, previousID in
                    guard let self else { return }
                    if let target {
                        hoverPreview?.beginHover(target)
                    } else if let previousID {
                        hoverPreview?.endHover(id: previousID)
                    }
                }
            )
            #endif
        }

        #if targetEnvironment(macCatalyst)
        func detachHoverBridge() {
            hoverBridge?.detach()
            hoverBridge = nil
        }
        #endif

        func update(_ next: ReadOnlyLinkList, collection: SelfSizingLinkListCollectionView) {
            let presentationChanged = list.appearance != next.appearance
                || list.isAccessibilitySize != next.isAccessibilitySize
                || list.hasAnyIcon != next.hasAnyIcon
            list = next
            guard let source else { return }
            let rows = next.rows
            let ids = rows.map(\.id)
            let current = source.snapshot().itemIdentifiers
            let changed = rows.compactMap { row -> String? in
                guard let previous = byID[row.id], presentationChanged || previous != row else { return nil }
                return row.id
            }
            guard ids != current || !changed.isEmpty else { return }
            byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            collection.updateRows(
                source, section: 0, previous: current, next: ids,
                reconfigure: changed, layoutChanged: presentationChanged
            )
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            collectionView.deselectItem(at: indexPath, animated: true)
            guard let id = source?.itemIdentifier(for: indexPath), let row = byID[id] else { return }
            #if targetEnvironment(macCatalyst)
            hoverBridge?.clearHover()
            #endif
            let disposition = WorkspaceNavigationPolicy.resolveCurrentMacClick(
                capabilities: .allPaneTargets(),
                surface: list.surface,
                hoverPreview: hoverPreview
            )
            list.onOpen(row.path, disposition)
        }

        func collectionView(
            _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
        ) -> UIContextMenuConfiguration? {
            guard indexPaths.count == 1, let indexPath = indexPaths.first,
                  let id = source?.itemIdentifier(for: indexPath), let row = byID[id] else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                self.map { UIMenu(children: $0.list.contextActions(row.path)) }
            }
        }
    }
}
