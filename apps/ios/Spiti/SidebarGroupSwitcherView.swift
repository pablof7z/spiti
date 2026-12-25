import SwiftUI
import UIKit

enum ResolvedLayoutIcon: Equatable {
    case emoji(String)
    case image(UIImage)
}

/// Shared icon and label helpers for custom layouts in commands, menus, and the layout editor.
enum SidebarSwitcherLayoutPresentation {
    static func resolvedIcon(
        explicitIcon: String?,
        rootPaths: [String],
        sidebarTree: [WorkspaceSidebarNode] = [],
        folderIconImage: ((String) -> UIImage?)? = nil,
        noteIconImage: ((String, String?) -> UIImage?)? = nil
    ) -> ResolvedLayoutIcon? {
        if let explicit = explicitIcon?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty,
           WorkspacePath.attachmentKind(for: explicit) != .image {
            return .emoji(explicit)
        }
        let uniqueRoots = WorkspaceSidebarTree.deduplicatedRootScopes(from: rootPaths)
        guard uniqueRoots.count == 1,
              let rootNode = WorkspaceSidebarTree.node(forLogicalPath: uniqueRoots[0], in: sidebarTree) else {
            return nil
        }
        // Match WorkspaceStore.computeResolvedNoteIcon and WorkspaceSidebarOutlineController:
        // explicit frontmatter icon (image or emoji) takes precedence over companion folder icon.png.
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
            rootPaths: layout.rootPaths,
            sidebarTree: sidebarTree,
            folderIconImage: folderIconImage,
            noteIconImage: noteIconImage
        )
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

struct SidebarGroupSwitcherView: View {
    enum Style {
        case compactDrawer
        case macHeader
    }

    let groupTitle: String
    var style: Style = .compactDrawer
    let accessibilityID: String
    let onDeHoist: () -> Void

    @State private var isTriggerHovered = false

    var body: some View {
        Button(action: onDeHoist) {
            switcherLabel
        }
        .buttonStyle(.plain)
        .onHover { isTriggerHovered = $0 }
        .accessibilityLabel(groupTitle)
        .accessibilityHint("Show all top-level notes")
        .accessibilityIdentifier(accessibilityID)
    }

    @ViewBuilder
    private var switcherLabel: some View {
        let isHighlighted = isTriggerHovered
        switch style {
        case .compactDrawer:
            Text(groupTitle)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color(.label))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(minHeight: 44, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isHighlighted ? Color(.tertiarySystemFill) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

        case .macHeader:
            Text(groupTitle)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color(.label))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(minHeight: 44, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isHighlighted ? Color(.tertiarySystemFill) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}
