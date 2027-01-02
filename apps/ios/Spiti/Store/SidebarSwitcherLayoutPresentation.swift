import Foundation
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
