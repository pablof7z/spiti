#if targetEnvironment(macCatalyst)
import SpitiPluginKit
import SwiftUI
import UIKit

struct MacBreadcrumb {
    let title: String
    let icon: String?
    let iconImage: UIImage?
    let hoverTarget: NavigationHoverTarget?
    let open: ((OpenDisposition) -> Void)?

    init(
        title: String,
        icon: String? = nil,
        iconImage: UIImage? = nil,
        hoverTarget: NavigationHoverTarget? = nil,
        open: ((OpenDisposition) -> Void)? = nil
    ) {
        self.title = title
        self.icon = icon
        self.iconImage = iconImage
        self.hoverTarget = hoverTarget
        self.open = open
    }
}

@MainActor
enum MacBreadcrumbBar {
    /// Elides ancestors strictly above `hoistRootPath` or an active layout root when the document
    /// belongs to that rooted subtree.
    static func hoistAdjustedParents(
        parents: [WorkspaceHierarchyItem],
        currentPath: String?,
        hoistRootPath: String?,
        layoutRootPaths: [String] = [],
        pathCatalog: LogicalPathCatalog? = nil
    ) -> [WorkspaceHierarchyItem] {
        if let hoistRootPath, !hoistRootPath.isEmpty {
            if let currentPath, currentPath.caseInsensitiveCompare(hoistRootPath) == .orderedSame {
                return []
            }
            if let matchIndex = parents.firstIndex(where: { parent in
                if case .note(let parentPath) = parent.target {
                    return parentPath.caseInsensitiveCompare(hoistRootPath) == .orderedSame
                }
                return false
            }) {
                return Array(parents[matchIndex...])
            }
        }

        let normalizedLayoutRoots = Set(
            layoutRootPaths.compactMap { WorkspaceLayoutScope.rootScopePath(from: $0)?.lowercased() }
        )
        guard !normalizedLayoutRoots.isEmpty else {
            return parents
        }

        func matchesLayoutRoot(_ storagePath: String) -> Bool {
            let logical: String
            if let pathCatalog {
                logical = CanonicalLogicalPath(pathCatalog.logicalPath(forStorage: storagePath)).rawValue
            } else {
                logical = CanonicalLogicalPath(storagePath).rawValue
            }
            return normalizedLayoutRoots.contains(logical.lowercased())
        }

        if let currentPath, matchesLayoutRoot(currentPath) {
            return []
        }
        if let matchIndex = parents.firstIndex(where: { parent in
            if case .note(let parentPath) = parent.target {
                return matchesLayoutRoot(parentPath)
            }
            return false
        }) {
            return Array(parents[matchIndex...])
        }
        return parents
    }

    static func destination(for selection: WorkspaceSidebarSelection) -> WorkspaceDestination? {
        if case .newDraft(let draft) = selection { return .newDraft(draft) }
        guard let path = selection.activeNotePath else { return nil }
        return .file(path: path, autoFocus: false)
    }

    static func targetIdentity(
        for destination: WorkspaceDestination,
        showsSidebar: Bool,
        hoistState: WorkspaceSidebarHoistState,
        layoutScope: WorkspaceLayoutScope = .fullVault
    ) -> String {
        let hoistSuffix = showsSidebar ? (hoistState.hoistRootPath ?? "") : ""
        let layoutSuffix = layoutScope.rootPaths.joined(separator: ",")
        switch destination {
        case .file(let p, _, _): return "\(p)|\(hoistSuffix)|\(layoutSuffix)"
        case .newDraft(let d): return "\(d.directory)|\(hoistSuffix)|\(layoutSuffix)"
        case .search, .web: return ""
        }
    }

    static func build(
        for destination: WorkspaceDestination,
        store: WorkspaceStore,
        showsSidebar: Bool,
        hoistState: WorkspaceSidebarHoistState,
        layoutScope: WorkspaceLayoutScope = .fullVault,
        resolvedGroupTitle: String,
        contactsViewPath: String?,
        onOpenParent: @escaping (WorkspaceHierarchyTarget, OpenDisposition) -> Void,
        onOpenPath: @escaping (String, OpenDisposition) -> Void
    ) -> [MacBreadcrumb]? {
        let path: String?
        let draftDirectory: String?
        let draftTitle: String?
        switch destination {
        case .file(let destinationPath, _, let pending):
            path = destinationPath
            draftDirectory = nil
            draftTitle = store.exists(destinationPath) ? nil : pending?.title
        case .newDraft(let draft):
            path = nil
            draftDirectory = draft.directory
            draftTitle = draft.displayTitle
        case .search, .web:
            return nil
        }

        let _ = store.linkMetadataTick
        let _ = store.directoryTopologyRevision
        let _ = store.assetRevisionTick
        var crumbs: [MacBreadcrumb] = []

        let entry = path.flatMap { store.linkMetadataEntry(forPath: $0) }
        let hierarchy = WorkspaceSidebarTree.navigationHierarchy(
            forPath: path,
            draftDirectory: draftDirectory,
            isContact: entry?.isContact ?? false,
            contacts: store.linkMetadataContacts,
            pathCatalog: store.pathCatalog,
            entriesForFallback: store.linkMetadata.entries,
            sidebarTree: store.sidebarTree
        )
        let activeHoistRootPath = showsSidebar
            ? hoistState.activeContext(in: store.sidebarTree, groupTitle: resolvedGroupTitle)?.rootNode.notePath
            : nil
        let parents = hoistAdjustedParents(
            parents: hierarchy.parents,
            currentPath: path,
            hoistRootPath: activeHoistRootPath,
            layoutRootPaths: layoutScope.rootPaths,
            pathCatalog: store.pathCatalog
        )
        crumbs += parents.map { parent in
            let parentHoverTarget: NavigationHoverTarget? = {
                switch parent.target {
                case .note(let parentPath):
                    return .note(
                        id: "breadcrumb-parent-\(parentPath)",
                        storagePath: parentPath,
                        catalog: store.pathCatalog,
                        surface: .breadcrumb,
                        visibility: .modifiersOnly
                    )
                case .contactsRoot:
                    return contactsViewPath.map {
                        .note(
                            id: "breadcrumb-contacts-\($0)",
                            storagePath: $0,
                            catalog: store.pathCatalog,
                            surface: .breadcrumb,
                            visibility: .modifiersOnly
                        )
                    }
                }
            }()
            return MacBreadcrumb(
                title: parent.title,
                hoverTarget: parentHoverTarget
            ) { disposition in
                onOpenParent(parent.target, disposition)
            }
        }
        if let draftTitle {
            crumbs.append(MacBreadcrumb(title: draftTitle, open: nil))
        } else if let path {
            let currentSibling = hierarchy.siblings.first(where: \.isCurrent)
            let rawTitle = currentSibling?.title
                ?? entry?.title
                ?? WorkspacePath.displayName(for: path)
            let title = WorkspaceArchiveDisplay.titled(rawTitle, isArchived: entry?.isArchived ?? false)
            let icon = currentSibling?.icon ?? entry?.icon
            let iconImage = store.noteIconImage(forPath: path, frontmatterIcon: icon)
            crumbs.append(MacBreadcrumb(
                title: title,
                icon: icon,
                iconImage: iconImage,
                hoverTarget: .note(
                    id: "breadcrumb-current-\(path)",
                    storagePath: path,
                    catalog: store.pathCatalog,
                    surface: .breadcrumb,
                    visibility: .modifiersOnly
                )
            ) { disposition in
                onOpenPath(path, disposition)
            })
        }
        return crumbs.isEmpty ? nil : crumbs
    }

    static func measuredWidth(_ breadcrumbs: [MacBreadcrumb], maxWidth: CGFloat) -> CGFloat {
        guard let current = breadcrumbs.last else { return 64 }
        let ancestors = breadcrumbs.dropLast()
        let titleWidth = measuredSegmentWidth(current, isCurrent: true)
        var ancestorsWidth: CGFloat = 0
        for (index, crumb) in ancestors.enumerated() {
            if index > 0 {
                ancestorsWidth += 4 + 8 + 4 // spacing + chevron + spacing
            }
            ancestorsWidth += measuredSegmentWidth(crumb, isCurrent: false)
        }
        let total = 16 + max(titleWidth, ancestorsWidth) // 8pt horizontal padding + 8pt breathing room
        return min(max(total, 64), maxWidth)
    }

    private static func measuredSegmentWidth(_ crumb: MacBreadcrumb, isCurrent: Bool) -> CGFloat {
        let font = UIFont.systemFont(ofSize: isCurrent ? 13 : 11, weight: isCurrent ? .semibold : .regular)
        let emojiFont = UIFont.systemFont(ofSize: isCurrent ? 13 : 11)
        let iconSpacing: CGFloat = isCurrent ? 5 : 3
        let textWidth = ceil((crumb.title as NSString).size(withAttributes: [.font: font]).width)
        let iconWidth: CGFloat
        if crumb.iconImage != nil {
            iconWidth = (isCurrent ? 14 : 11) + iconSpacing
        } else if let icon = crumb.icon, !icon.isEmpty, WorkspacePath.attachmentKind(for: icon) != .image {
            let measuredIcon = ceil((icon as NSString).size(withAttributes: [.font: emojiFont]).width)
            iconWidth = max(isCurrent ? 18 : 15, measuredIcon) + iconSpacing
        } else {
            iconWidth = 0
        }
        return textWidth + iconWidth + (isCurrent ? 4 : 2)
    }

    @ViewBuilder
    private static func breadcrumbLabel(_ crumb: MacBreadcrumb, isCurrent: Bool) -> some View {
        HStack(spacing: isCurrent ? 5 : 3) {
            if let iconImage = crumb.iconImage {
                let size: CGFloat = isCurrent ? 14 : 11
                Image(uiImage: iconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .fixedSize()
            } else if let icon = crumb.icon, !icon.isEmpty, WorkspacePath.attachmentKind(for: icon) != .image {
                Text(icon)
                    .font(.system(size: isCurrent ? 13 : 11))
                    .fixedSize()
            }
            Text(crumb.title)
                .font(.system(size: isCurrent ? 13 : 11, weight: isCurrent ? .semibold : .regular))
                .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    @ViewBuilder
    static func row(_ breadcrumbs: [MacBreadcrumb]) -> some View {
        if let current = breadcrumbs.last {
            let ancestors = breadcrumbs.dropLast()
            VStack(alignment: .leading, spacing: 1) {
                breadcrumbLabel(current, isCurrent: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(current.title)
                    .accessibilityIdentifier("mac-breadcrumb-current-title")
                    .layoutPriority(1)
                if !ancestors.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(Array(ancestors.enumerated()), id: \.offset) { index, crumb in
                            if index > 0 {
                                Image(systemName: "chevron.forward")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                                    .fixedSize()
                                    .accessibilityHidden(true)
                            }
                            if let open = crumb.open {
                                Group {
                                    if let hoverTarget = crumb.hoverTarget {
                                        NavigationTargetButton(target: hoverTarget, action: open) {
                                            breadcrumbLabel(crumb, isCurrent: false)
                                        }
                                        .buttonStyle(.plain)
                                    } else {
                                        Button {
                                            open(.currentPane)
                                        } label: {
                                            breadcrumbLabel(crumb, isCurrent: false)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .help(crumb.title)
                                .accessibilityLabel(crumb.title)
                                .layoutPriority(index == ancestors.count - 1 ? 1 : 0)
                            } else {
                                breadcrumbLabel(crumb, isCurrent: false)
                                    .layoutPriority(index == ancestors.count - 1 ? 1 : 0)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 4)
            .lineLimit(1)
        }
    }

    @ViewBuilder
    static func titleView(
        _ breadcrumbs: [MacBreadcrumb],
        maxWidth: CGFloat? = nil
    ) -> some View {
        let content = row(breadcrumbs)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Current path")
            .accessibilityValue(breadcrumbs.map(\.title).joined(separator: ", "))
        if let maxWidth {
            let width = measuredWidth(breadcrumbs, maxWidth: maxWidth)
            content.frame(width: width, height: 34, alignment: .leading)
        } else {
            content.frame(maxWidth: .infinity, minHeight: 28, maxHeight: 34, alignment: .leading)
        }
    }

    static func toolbarContent(
        _ crumbs: [MacBreadcrumb],
        paneID: UUID?,
        targetIdentity: String,
        maxWidth: CGFloat,
        assetRevisionTick: Int
    ) -> EquatableToolbarContent {
        let paneScope = paneID?.uuidString ?? "single"
        let crumbSummary = crumbs.map { "\($0.title)|\($0.icon ?? "")" }.joined(separator: "/")
        let identity = "crumb|\(paneScope)|\(targetIdentity)|\(crumbSummary)|w=\(Int(maxWidth))|a=\(assetRevisionTick)"
        return EquatableToolbarContent(
            identity: identity,
            view: AnyView(titleView(crumbs, maxWidth: maxWidth))
        )
    }
}

/// Shared host-owned pane title row matching `MacBreadcrumbBar.row`'s typography and icon metrics,
/// used by both `macLeadingToolbarView` and split-pane `macPaneHeaderLeading`.
struct MacPaneTitleRow: View {
    let title: String
    let subtitle: String?
    let icon: PluginIcon
    var maxWidth: CGFloat? = nil

    var body: some View {
        let row = HStack(spacing: 6) {
            iconView
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            if let subtitle, !subtitle.isEmpty, subtitle != title {
                Text(subtitle)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(0)
            }
        }
        .padding(.horizontal, 4)

        if let maxWidth {
            row.frame(maxWidth: maxWidth, minHeight: 28, maxHeight: 32, alignment: .leading)
        } else {
            row.frame(maxWidth: .infinity, minHeight: 28, maxHeight: 32, alignment: .leading)
        }
    }

    @ViewBuilder
    private var iconView: some View {
        switch icon {
        case .image(_, let image):
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                .accessibilityHidden(true)
        case .text(let emoji):
            Text(emoji)
                .font(.system(size: 13))
                .accessibilityHidden(true)
        case .systemSymbol(let name):
            Image(systemName: name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
        }
    }
}
#endif
