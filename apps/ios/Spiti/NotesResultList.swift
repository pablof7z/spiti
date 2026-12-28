import SpitiPluginKit
import SwiftUI
import UIKit

/// Projects evaluated entries into shared native link-list display rows.
struct NotesResultList: View {
    let entries: [WorkspaceEntrySummary]
    @ObservedObject var store: WorkspaceStore
    var sync: WorkspaceSyncCoordinator?
    let view: WorkspaceView
    var hostPath = ""
    var dimmedTargets: Set<String> = []
    var rowAccessibilityIDPrefix = "view-note-"
    var surface: NavigationSurface = .view
    let onOpenPage: (String) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenResolvedNote) private var openResolvedNote
    #endif

    var body: some View {
        let selection = view.rowProperties ?? []
        let unread = selection.contains(.unread) ? store.activeUnseenPaths : []
        let hasAnyIcon = entries.contains {
            $0.documentKind.typeSpecificSystemIcon != nil || store.hasNoteIcon(forPath: $0.path, frontmatterIcon: $0.icon)
        }
        let rows = entries.map { entry in
            var row = LinkListDisplayRow.forEntry(
                entry, title: entry.title,
                iconImage: store.noteIconImage(forPath: entry.path, frontmatterIcon: entry.icon),
                isExternal: false, isDimmed: dimmedTargets.contains(entry.path.lowercased()),
                listHasAnyIcon: hasAnyIcon, accessibilityIdentifier: rowAccessibilityIDPrefix + entry.path
            )
            row.notesMetadata = store.notesRowMetadata(for: entry, selection: selection, isUnread: unread.contains(entry.path.lowercased()))
            return ReadOnlyLinkList.Row(path: entry.path, display: row)
        }
        ReadOnlyLinkList(
            rows: rows, appearance: store.resolvedAppearance(forNotePath: hostPath).effective,
            hasAnyIcon: hasAnyIcon, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
            pathCatalog: store.pathCatalog,
            surface: surface,
            onOpen: { path, disposition in
                #if targetEnvironment(macCatalyst)
                if disposition != .currentPane, let openResolvedNote {
                    openResolvedNote(WorkspaceResolvedNoteTarget(path: path), PanePlacement(disposition: disposition))
                    return
                }
                #endif
                onOpenPage(path)
            },
            contextActions: contextActions
        )
    }

    private func contextActions(for path: String) -> [UIMenuElement] {
        var openActions: [UIMenuElement] = [UIAction(title: "Open", image: UIImage(systemName: "doc.text")) { _ in
            onOpenPage(path)
        }]
        #if targetEnvironment(macCatalyst)
        if let openResolvedNote {
            openActions.append(contentsOf: WorkspaceNavigator.workspaceNoteContextActions(
                target: WorkspaceResolvedNoteTarget(path: path), openLinkInSplit: openResolvedNote
            ))
        }
        #endif
        var sections: [UIMenuElement] = [UIMenu(options: .displayInline, children: openActions)]
        if let sync, store.canArchive(path: path) {
            sections.append(UIMenu(options: .displayInline, children: [
                UIAction(title: "Archive", image: UIImage(systemName: "archivebox")) { _ in
                    try? store.setArchived(true, path: path)
                }
            ]))
        }
        return sections
    }
}
