import SwiftUI
import SpitiDesignSystem
import UIKit
import SpitiCore

enum ResolvedLayoutIcon: Equatable {
    case emoji(String)
    case image(UIImage)
}

/// Shared icon and label helpers for layouts in commands, menus, and the sidebar header row.
enum SidebarSwitcherLayoutPresentation {
    static func resolvedIcon(
        explicitIcon: String?,
        rootPath: String?,
        sidebarTree: [WorkspaceSidebarNode] = [],
        folderIconImage: ((String) -> UIImage?)? = nil,
        noteIconImage: ((String, String?) -> UIImage?)? = nil
    ) -> ResolvedLayoutIcon? {
        if let explicit = explicitIcon?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty,
           WorkspacePath.attachmentKind(for: explicit) != .image {
            return .emoji(explicit)
        }
        guard let rootScope = rootPath.flatMap(WorkspaceLayoutScope.rootScopePath(from:)),
              let rootNode = WorkspaceSidebarTree.node(forLogicalPath: rootScope, in: sidebarTree) else {
            return nil
        }
        if let explicitImage = noteIconImage?(rootNode.notePath, rootNode.icon) {
            return .image(explicitImage)
        }
        if let inherited = rootNode.icon?.trimmingCharacters(in: .whitespacesAndNewlines),
           !inherited.isEmpty,
           WorkspacePath.attachmentKind(for: inherited) != .image {
            return .emoji(inherited)
        }
        if rootNode.icon == nil, rootNode.isDirectory,
           let folderImage = folderIconImage?(rootNode.childDirectory) {
            return .image(folderImage)
        }
        return nil
    }

    static func resolvedIcon(
        for layout: WorkspaceLayoutDefinition,
        sidebarTree: [WorkspaceSidebarNode] = [],
        folderIconImage: ((String) -> UIImage?)? = nil,
        noteIconImage: ((String, String?) -> UIImage?)? = nil
    ) -> ResolvedLayoutIcon? {
        resolvedIcon(
            explicitIcon: layout.icon,
            rootPath: layout.rootPath,
            sidebarTree: sidebarTree,
            folderIconImage: folderIconImage,
            noteIconImage: noteIconImage
        )
    }

    static func resolvedDefaultIcon(
        startPagePath: String?,
        startPageIcon: String?,
        folderIconImage: ((String) -> UIImage?)? = nil,
        noteIconImage: ((String, String?) -> UIImage?)? = nil
    ) -> ResolvedLayoutIcon? {
        if let folderImage = folderIconImage?("") {
            return .image(folderImage)
        }
        if let startPagePath, let explicitImage = noteIconImage?(startPagePath, startPageIcon) {
            return .image(explicitImage)
        }
        if let icon = startPageIcon?.trimmingCharacters(in: .whitespacesAndNewlines),
           !icon.isEmpty,
           WorkspacePath.attachmentKind(for: icon) != .image {
            return .emoji(icon)
        }
        return nil
    }

    static func displayLabel(
        for layout: WorkspaceLayoutDefinition,
        sidebarTree: [WorkspaceSidebarNode] = []
    ) -> String {
        if case .emoji(let icon) = resolvedIcon(for: layout, sidebarTree: sidebarTree) {
            return "\(icon) \(layout.name)"
        }
        return layout.name
    }
}

struct SidebarLayoutHeaderState: Equatable {
    let groupTitle: String
    let activeLayout: WorkspaceLayoutDefinition
    let allLayouts: [WorkspaceLayoutDefinition]
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation?
    let defaultIcon: ResolvedLayoutIcon?
    let activeIcon: ResolvedLayoutIcon?

    init(
        groupTitle: String,
        activeLayout: WorkspaceLayoutDefinition,
        allLayouts: [WorkspaceLayoutDefinition],
        joinedGroups: [JoinedGroupEntry] = [],
        activeGroupLocation: WorkspaceLocation? = nil,
        defaultIcon: ResolvedLayoutIcon? = nil,
        activeIcon: ResolvedLayoutIcon?
    ) {
        self.groupTitle = groupTitle
        self.activeLayout = activeLayout
        self.allLayouts = allLayouts
        self.joinedGroups = joinedGroups
        self.activeGroupLocation = activeGroupLocation
        self.defaultIcon = defaultIcon ?? (activeLayout.id.isDefault ? activeIcon : nil)
        self.activeIcon = activeIcon
    }

    var displayTitle: String {
        activeLayout.id.isDefault ? groupTitle : activeLayout.name
    }

    var fallbackSystemImage: String {
        activeLayout.id.isDefault ? "house" : "folder"
    }

    var showsSwitcherButton: Bool {
        true
    }
}

@MainActor
enum SidebarLayoutHeaderConfigurator {
    static func configureContent(
        _ content: inout UIListContentConfiguration,
        state: SidebarLayoutHeaderState,
        baseLeading: CGFloat,
        isAccessibility: Bool,
        scaledIcon: (UIImage, CGFloat) -> UIImage,
        emojiIcon: (String, CGFloat) -> UIImage?
    ) {
        content.text = state.displayTitle
        content.textProperties.numberOfLines = 1
        content.textProperties.lineBreakMode = .byTruncatingTail
        content.textProperties.color = .label

        let iconPointSize: CGFloat = isAccessibility ? 22 : 18
        switch state.activeIcon {
        case .image(let img):
            content.image = scaledIcon(img, iconPointSize)
        case .emoji(let emoji):
            content.image = emojiIcon(emoji, iconPointSize)
        case nil:
            content.image = UIImage(systemName: state.fallbackSystemImage)
            content.imageProperties.tintColor = .secondaryLabel
        }

        let baseFont = UIFont.systemFont(ofSize: 17, weight: .semibold)
        content.textProperties.font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: baseFont)
        content.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
            pointSize: isAccessibility ? 19 : 16,
            weight: .semibold
        )
        content.imageProperties.reservedLayoutSize = CGSize(
            width: isAccessibility ? 26 : 22,
            height: isAccessibility ? 26 : 22
        )
        content.imageToTextPadding = 8
        content.axesPreservingSuperviewLayoutMargins = []
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: isAccessibility ? 8 : 6,
            leading: baseLeading,
            bottom: isAccessibility ? 8 : 6,
            trailing: 4
        )
    }

    static func toggleDropdown(
        from anchorView: UIView,
        state: SidebarLayoutHeaderState,
        fullTree: [WorkspaceSidebarNode],
        folderIconImage: ((String) -> UIImage?)?,
        noteIconImage: ((String, String?) -> UIImage?)?,
        isCompactTouch: Bool,
        onSelectLayout: ((WorkspaceLayoutID) -> Void)?,
        onSelectGroup: ((JoinedGroupEntry) -> Void)?,
        onDeleteLayout: ((WorkspaceLayoutID) -> Void)?,
        onOpenSettings: (() -> Void)?
    ) {
        let card = SidebarLayoutDropdownCard(
            state: state,
            fullTree: fullTree,
            folderIconImage: folderIconImage,
            noteIconImage: noteIconImage,
            isCompactTouch: isCompactTouch,
            onSelectLayout: { layoutID in
                SidebarLayoutDropdownPresenter.shared.dismiss()
                onSelectLayout?(layoutID)
            },
            onSelectGroup: onSelectGroup.map { handler in
                { entry in
                    SidebarLayoutDropdownPresenter.shared.dismiss()
                    handler(entry)
                }
            },
            onDeleteLayout: onDeleteLayout.map { handler in
                { layoutID in
                    SidebarLayoutDropdownPresenter.shared.dismiss()
                    handler(layoutID)
                }
            },
            onOpenSettings: onOpenSettings.map { handler in
                {
                    SidebarLayoutDropdownPresenter.shared.dismiss()
                    handler()
                }
            }
        )
        SidebarLayoutDropdownPresenter.shared.toggle(from: anchorView, content: card)
    }

    static func makeSwitcherAccessory(
        state: SidebarLayoutHeaderState,
        anchorCell: UIView,
        fullTree: [WorkspaceSidebarNode],
        folderIconImage: ((String) -> UIImage?)?,
        noteIconImage: ((String, String?) -> UIImage?)?,
        isCompactTouch: Bool,
        onSelectLayout: ((WorkspaceLayoutID) -> Void)?,
        onSelectGroup: ((JoinedGroupEntry) -> Void)?,
        onDeleteLayout: ((WorkspaceLayoutID) -> Void)?,
        onOpenSettings: (() -> Void)?
    ) -> UICellAccessory? {
        guard state.showsSwitcherButton, (onSelectLayout != nil || onSelectGroup != nil || onOpenSettings != nil) else { return nil }

        var buttonConfig = UIButton.Configuration.plain()
        buttonConfig.image = UIImage(
            systemName: "chevron.up.chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        )
        buttonConfig.baseForegroundColor = .secondaryLabel
        buttonConfig.indicator = .none
        buttonConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)

        let button = UIButton(configuration: buttonConfig)
        button.showsMenuAsPrimaryAction = false
        button.accessibilityLabel = "Switch Layout or Group"
        button.accessibilityIdentifier = "sidebar-layout-switcher-button"
        button.addAction(
            UIAction { [weak anchorCell] _ in
                guard let anchor = anchorCell else { return }
                toggleDropdown(
                    from: anchor,
                    state: state,
                    fullTree: fullTree,
                    folderIconImage: folderIconImage,
                    noteIconImage: noteIconImage,
                    isCompactTouch: isCompactTouch,
                    onSelectLayout: onSelectLayout,
                    onSelectGroup: onSelectGroup,
                    onDeleteLayout: onDeleteLayout,
                    onOpenSettings: onOpenSettings
                )
            },
            for: .touchUpInside
        )
        button.sizeToFit()

        return .customView(
            configuration: UICellAccessory.CustomViewConfiguration(
                customView: button,
                placement: .trailing(displayed: .always),
                reservedLayoutWidth: .custom(28),
                maintainsFixedSize: true
            )
        )
    }
}

struct SidebarLayoutDropdownCard: View {
    let state: SidebarLayoutHeaderState
    let fullTree: [WorkspaceSidebarNode]
    let folderIconImage: ((String) -> UIImage?)?
    let noteIconImage: ((String, String?) -> UIImage?)?
    let isCompactTouch: Bool
    let onSelectLayout: (WorkspaceLayoutID) -> Void
    var onSelectGroup: ((JoinedGroupEntry) -> Void)? = nil
    let onDeleteLayout: ((WorkspaceLayoutID) -> Void)?
    let onOpenSettings: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var hoveredRowID: String?

    private static let cardFillColor = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.145, alpha: 1)
            : .systemBackground
    })

    var body: some View {
        let width: CGFloat = typeSize.isAccessibilitySize ? 300 : 256
        let rowMinHeight: CGFloat = isCompactTouch ? 44 : 34

        VStack(alignment: .leading, spacing: 2) {
            if state.allLayouts.count > 6 {
                ScrollView {
                    layoutRows(rowMinHeight: rowMinHeight)
                }
                .frame(maxHeight: typeSize.isAccessibilitySize ? 360 : 280)
            } else {
                layoutRows(rowMinHeight: rowMinHeight)
            }

            if state.joinedGroups.count > 1, let onSelectGroup {
                Divider()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                Text("Groups")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(.secondaryLabel))
                    .padding(.horizontal, 10)
                    .padding(.top, 2)
                    .padding(.bottom, 2)
                groupRows(rowMinHeight: rowMinHeight, onSelectGroup: onSelectGroup)
            }

            if !state.activeLayout.id.isDefault, let onDeleteLayout {
                Divider()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                actionRow(
                    id: "__delete_layout__",
                    title: "Delete \"\(state.activeLayout.name)\"",
                    systemImage: "trash",
                    isDestructive: true,
                    rowMinHeight: rowMinHeight,
                    accessibilityID: "sidebar-layout-delete-button"
                ) {
                    onDeleteLayout(state.activeLayout.id)
                }
            }

            if let onOpenSettings {
                Divider()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                actionRow(
                    id: "__settings__",
                    title: "Settings",
                    systemImage: "gearshape",
                    isDestructive: false,
                    rowMinHeight: rowMinHeight,
                    accessibilityID: "sidebar-settings-button",
                    action: onOpenSettings
                )
            }
        }
        .padding(6)
        .frame(width: width)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Self.cardFillColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark
                        ? Color.white.opacity(0.10)
                        : Color.black.opacity(0.08),
                    lineWidth: 1
                )
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.38 : 0.12),
            radius: 16,
            x: 0,
            y: 6
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar-layout-dropdown")
    }

    @ViewBuilder
    private func layoutRows(rowMinHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(state.allLayouts) { layout in
                layoutRow(for: layout, rowMinHeight: rowMinHeight)
            }
        }
    }

    @ViewBuilder
    private func groupRows(
        rowMinHeight: CGFloat,
        onSelectGroup: @escaping (JoinedGroupEntry) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(state.joinedGroups) { entry in
                groupRow(for: entry, rowMinHeight: rowMinHeight, onSelectGroup: onSelectGroup)
            }
        }
    }

    private func groupRow(
        for entry: JoinedGroupEntry,
        rowMinHeight: CGFloat,
        onSelectGroup: @escaping (JoinedGroupEntry) -> Void
    ) -> some View {
        let isActive = (entry.location == state.activeGroupLocation)
        let rowID = "group-\(entry.location.storageIdentifier)"
        let isHovered = (hoveredRowID == rowID)
        let trimmed = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? "Spiti+" : trimmed
        let symbol = entry.location.isLocalFolder ? "folder" : "person.2"

        return Button {
            onSelectGroup(entry)
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: symbol)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color(.secondaryLabel))
                    .frame(width: 20, height: 20, alignment: .center)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.body.weight(isActive ? .semibold : .regular))
                    .foregroundStyle(Color(.label))
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                if isActive {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(.label))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, isCompactTouch ? 10 : 7)
            .frame(maxWidth: .infinity, minHeight: rowMinHeight, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(LayoutDropdownRowButtonStyle(isHovered: isHovered, cornerRadius: 10))
        .onHover { hovering in
            if hovering {
                hoveredRowID = rowID
            } else if hoveredRowID == rowID {
                hoveredRowID = nil
            }
        }
        .accessibilityLabel(title)
        .accessibilityValue(isActive ? "Selected" : "")
        .accessibilityIdentifier("sidebar-group-option-\(entry.location.storageIdentifier)")
    }

    private func resolvedIcon(for layout: WorkspaceLayoutDefinition) -> ResolvedLayoutIcon? {
        if layout.id.isDefault {
            return state.defaultIcon
        }
        return SidebarSwitcherLayoutPresentation.resolvedIcon(
            for: layout,
            sidebarTree: fullTree,
            folderIconImage: folderIconImage,
            noteIconImage: noteIconImage
        )
    }

    private func layoutRow(for layout: WorkspaceLayoutDefinition, rowMinHeight: CGFloat) -> some View {
        let isActive = (layout.id == state.activeLayout.id)
        let rowID = "layout-\(layout.id.rawValue)"
        let isHovered = (hoveredRowID == rowID)
        let title = layout.id.isDefault ? state.groupTitle : layout.name
        let icon = resolvedIcon(for: layout)
        let fallbackSymbol = layout.id.isDefault ? "house" : "folder"

        return Button {
            onSelectLayout(layout.id)
        } label: {
            HStack(alignment: .center, spacing: 10) {
                rowIconView(icon: icon, fallbackSymbol: fallbackSymbol)
                Text(title)
                    .font(.body.weight(isActive ? .semibold : .regular))
                    .foregroundStyle(Color(.label))
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                if isActive {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(.label))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, isCompactTouch ? 10 : 7)
            .frame(maxWidth: .infinity, minHeight: rowMinHeight, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(LayoutDropdownRowButtonStyle(isHovered: isHovered, cornerRadius: 10))
        .onHover { hovering in
            if hovering {
                hoveredRowID = rowID
            } else if hoveredRowID == rowID {
                hoveredRowID = nil
            }
        }
        .accessibilityLabel(title)
        .accessibilityValue(isActive ? "Selected" : "")
        .accessibilityIdentifier("sidebar-layout-option-\(layout.id.rawValue)")
    }

    private func actionRow(
        id: String,
        title: String,
        systemImage: String,
        isDestructive: Bool,
        rowMinHeight: CGFloat,
        accessibilityID: String,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = (hoveredRowID == id)
        let foreground: Color = isDestructive
            ? Color(.systemRed)
            : (isHovered ? Color(.label) : Color(.secondaryLabel))

        return Button(action: action) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: systemImage)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(foreground)
                    .frame(width: 20, height: 20, alignment: .center)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(foreground)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, isCompactTouch ? 10 : 7)
            .frame(maxWidth: .infinity, minHeight: rowMinHeight, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(LayoutDropdownRowButtonStyle(isHovered: isHovered, cornerRadius: 10))
        .onHover { hovering in
            if hovering {
                hoveredRowID = id
            } else if hoveredRowID == id {
                hoveredRowID = nil
            }
        }
        .accessibilityLabel(title)
        .accessibilityIdentifier(accessibilityID)
    }

    @ViewBuilder
    private func rowIconView(icon: ResolvedLayoutIcon?, fallbackSymbol: String) -> some View {
        switch icon {
        case .image(let image):
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 18, height: 18)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .frame(width: 20, height: 20, alignment: .center)
                .accessibilityHidden(true)
        case .emoji(let emoji):
            Text(emoji)
                .font(.system(size: 16))
                .frame(width: 20, height: 20, alignment: .center)
                .accessibilityHidden(true)
        case nil:
            Image(systemName: fallbackSymbol)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color(.secondaryLabel))
                .frame(width: 20, height: 20, alignment: .center)
                .accessibilityHidden(true)
        }
    }
}

private struct LayoutDropdownRowButtonStyle: ButtonStyle {
    let isHovered: Bool
    let cornerRadius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        configuration.isPressed
                            ? Color(.secondarySystemFill)
                            : (isHovered ? Color(.tertiarySystemFill) : Color.clear)
                    )
            )
    }
}

@MainActor
final class SidebarLayoutDropdownPresenter {
    static let shared = SidebarLayoutDropdownPresenter()

    private weak var overlayView: LayoutDropdownOverlayContainerView?
    private weak var activeAnchorView: UIView?
    private var hostingController: UIViewController?

    var isPresented: Bool { overlayView != nil }

    func toggle<Content: View>(from anchorView: UIView, content: Content) {
        if let activeAnchorView, activeAnchorView === anchorView, overlayView != nil {
            dismiss()
            return
        }
        dismissImmediate()
        present(from: anchorView, content: content)
    }

    func present<Content: View>(from anchorView: UIView, content: Content) {
        guard let window = anchorView.window else { return }

        let overlay = LayoutDropdownOverlayContainerView(frame: window.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.onDismiss = { [weak self] in
            self?.dismiss()
        }

        let hosting = UIHostingController(rootView: content)
        hosting.view.backgroundColor = .clear
        hosting.safeAreaRegions = []

        overlay.addSubview(hosting.view)
        overlay.cardView = hosting.view
        window.addSubview(overlay)

        position(hostingController: hosting, relativeTo: anchorView, in: window)

        self.overlayView = overlay
        self.activeAnchorView = anchorView
        self.hostingController = hosting

        if UIAccessibility.isReduceMotionEnabled {
            hosting.view.alpha = 1
            hosting.view.transform = .identity
        } else {
            hosting.view.alpha = 0
            hosting.view.transform = CGAffineTransform(translationX: 0, y: -4).scaledBy(x: 0.98, y: 0.98)
            UIView.animate(withDuration: 0.10, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                hosting.view.alpha = 1
                hosting.view.transform = .identity
            }
        }

        overlay.becomeFirstResponder()
        UIAccessibility.post(notification: .layoutChanged, argument: hosting.view)
    }

    func dismiss() {
        guard let overlay = overlayView, let card = hostingController?.view else { return }
        self.overlayView = nil
        self.activeAnchorView = nil
        self.hostingController = nil

        if UIAccessibility.isReduceMotionEnabled {
            overlay.removeFromSuperview()
        } else {
            UIView.animate(withDuration: 0.08, delay: 0, options: [.curveEaseIn]) {
                card.alpha = 0
                card.transform = CGAffineTransform(translationX: 0, y: -3).scaledBy(x: 0.98, y: 0.98)
            } completion: { _ in
                overlay.removeFromSuperview()
            }
        }
    }

    func dismissImmediate() {
        overlayView?.removeFromSuperview()
        overlayView = nil
        activeAnchorView = nil
        hostingController = nil
    }

    private func position<Content: View>(
        hostingController: UIHostingController<Content>,
        relativeTo anchorView: UIView,
        in window: UIWindow
    ) {
        let anchorFrame = anchorView.convert(anchorView.bounds, to: window)
        let fitting = hostingController.sizeThatFits(
            in: CGSize(width: window.bounds.width - 16, height: window.bounds.height - 32)
        )
        let margin: CGFloat = 8
        let gap: CGFloat = 6
        let x = max(margin, min(anchorFrame.minX, window.bounds.width - fitting.width - margin))
        let belowY = anchorFrame.maxY + gap
        let maxY = window.bounds.height - fitting.height - margin
        let y = belowY <= maxY ? belowY : max(margin, anchorFrame.minY - fitting.height - gap)
        hostingController.view.frame = CGRect(x: x, y: y, width: fitting.width, height: fitting.height)
    }
}

private final class LayoutDropdownOverlayContainerView: UIView, UIGestureRecognizerDelegate {
    weak var cardView: UIView?
    var onDismiss: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleBackdropTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        addGestureRecognizer(tap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(
                input: UIKeyCommand.inputEscape,
                modifierFlags: [],
                action: #selector(handleEscapeKey)
            )
        ]
    }

    @objc private func handleEscapeKey() {
        onDismiss?()
    }

    @objc private func handleBackdropTap(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: self)
        if let cardView, cardView.frame.contains(point) {
            return
        }
        onDismiss?()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let cardView, cardView.frame.contains(touch.location(in: self)) {
            return false
        }
        return true
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let cardView, cardView.frame.contains(point) {
            return super.hitTest(point, with: event)
        }
        return self
    }
}
