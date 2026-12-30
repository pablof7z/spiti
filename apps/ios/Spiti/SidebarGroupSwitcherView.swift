import SwiftUI
import UIKit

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
    let rootNotePath: String?
    let activeIcon: ResolvedLayoutIcon?

    var displayTitle: String {
        activeLayout.id.isDefault ? groupTitle : activeLayout.name
    }

    var fallbackSystemImage: String {
        activeLayout.id.isDefault ? "house" : "folder"
    }

    var showsSwitcherButton: Bool {
        allLayouts.count > 1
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

    static func makeSwitcherAccessory(
        state: SidebarLayoutHeaderState,
        fullTree: [WorkspaceSidebarNode],
        folderIconImage: ((String) -> UIImage?)?,
        noteIconImage: ((String, String?) -> UIImage?)?,
        onSelectLayout: ((WorkspaceLayoutID) -> Void)?,
        onDeleteLayout: ((WorkspaceLayoutID) -> Void)?
    ) -> UICellAccessory? {
        guard state.showsSwitcherButton, let onSelectLayout else { return nil }

        var layoutItems: [UIMenuElement] = state.allLayouts.map { layout in
            let isActive = (layout.id == state.activeLayout.id)
            let resolved: ResolvedLayoutIcon? = layout.id.isDefault
                ? SidebarSwitcherLayoutPresentation.resolvedDefaultIcon(
                    startPagePath: nil,
                    startPageIcon: nil,
                    folderIconImage: folderIconImage,
                    noteIconImage: noteIconImage
                )
                : SidebarSwitcherLayoutPresentation.resolvedIcon(
                    for: layout,
                    sidebarTree: fullTree,
                    folderIconImage: folderIconImage,
                    noteIconImage: noteIconImage
                )
            let baseTitle = layout.id.isDefault ? state.groupTitle : layout.name
            let actionTitle: String
            let actionImage: UIImage?
            switch resolved {
            case .emoji(let emoji):
                actionTitle = "\(emoji) \(baseTitle)"
                actionImage = nil
            case .image(let img):
                actionTitle = baseTitle
                actionImage = img
            case nil:
                actionTitle = baseTitle
                actionImage = UIImage(systemName: layout.id.isDefault ? "house" : "folder")
            }
            return UIAction(
                title: actionTitle,
                image: actionImage,
                state: isActive ? .on : .off
            ) { _ in
                onSelectLayout(layout.id)
            }
        }

        if !state.activeLayout.id.isDefault, let onDeleteLayout {
            let deleteAction = UIAction(
                title: "Delete \"\(state.activeLayout.name)\"",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { _ in
                onDeleteLayout(state.activeLayout.id)
            }
            layoutItems.append(UIMenu(options: .displayInline, children: [deleteAction]))
        }

        var buttonConfig = UIButton.Configuration.plain()
        buttonConfig.image = UIImage(
            systemName: "chevron.up.chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        )
        buttonConfig.baseForegroundColor = .secondaryLabel
        buttonConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)

        let button = UIButton(configuration: buttonConfig)
        button.menu = UIMenu(children: layoutItems)
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = "Switch Layout"
        button.accessibilityIdentifier = "sidebar-layout-switcher-button"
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
