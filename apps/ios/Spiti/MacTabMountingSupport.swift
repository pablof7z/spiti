import SwiftUI
import UIKit

// MARK: - Mounted Tab Lifecycle on WorkspaceLayoutController

extension WorkspaceLayoutController {
    static let maxMountedTabs = 8

    /// Bounded MRU subset of open tabs kept mounted in stable `tabs` order so switching
    /// between recently visited tabs preserves SwiftUI/UIKit subtrees without tearing them down.
    var mountedTabs: [WorkspaceTab] {
        let mountedSet = Set(mountedTabMRU)
        return tabs.filter { mountedSet.contains($0.id) }
    }

    var mountedTabIDs: [UUID] {
        mountedTabs.map(\.id)
    }

    var mountedLeafPaneIDs: Set<UUID> {
        Set(mountedTabs.flatMap(\.root.allLeaves).map(\.id))
    }

    func reconcileMountedTabs() {
        let validIDs = Set(tabs.map(\.id))
        var updated = mountedTabMRU.filter { validIDs.contains($0) }
        if validIDs.contains(activeTabID) {
            updated.removeAll { $0 == activeTabID }
            updated.insert(activeTabID, at: 0)
        }
        if updated.count > Self.maxMountedTabs {
            updated.removeLast(updated.count - Self.maxMountedTabs)
        }
        mountedTabMRU = updated
    }

    func pane(id paneID: UUID, inTab tabID: UUID) -> WorkspacePaneState? {
        tabs.first(where: { $0.id == tabID })?.root.pane(id: paneID)
    }

    func tabIndex(containingPane paneID: UUID, preferredTabID: UUID? = nil) -> Int? {
        if let preferredTabID,
           let explicitIdx = tabs.firstIndex(where: { $0.id == preferredTabID }),
           tabs[explicitIdx].root.containsPane(id: paneID) {
            return explicitIdx
        }
        if tabs[activeTabIndex].root.containsPane(id: paneID) {
            return activeTabIndex
        }
        return tabs.firstIndex(where: { $0.root.containsPane(id: paneID) })
    }
}

#if targetEnvironment(macCatalyst)
/// Resigns UIKit/WebKit/Terminal `firstResponder` inside an outgoing mounted tab subtree
/// when the tab becomes inactive so keystrokes never leak into hidden mounted tabs.
struct MacTabFirstResponderResigner: UIViewRepresentable {
    let isActive: Bool

    final class Coordinator {
        var wasActive: Bool
        init(isActive: Bool) { self.wasActive = isActive }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(isActive: isActive)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isHidden = true
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let wasActive = context.coordinator.wasActive
        context.coordinator.wasActive = isActive
        guard wasActive && !isActive else { return }
        if let container = uiView.superview {
            Self.resignFirstResponder(in: container)
        }
    }

    private static func resignFirstResponder(in view: UIView) {
        if view.isFirstResponder {
            _ = view.resignFirstResponder()
            return
        }
        for subview in view.subviews {
            resignFirstResponder(in: subview)
        }
    }
}

/// Attaches a Mac Catalyst toolbar search field only while the enclosing pane is active,
/// using a background sibling so toggling active state never alters the content's view identity.
struct MacActiveToolbarSearchModifier: ViewModifier {
    let isActive: Bool
    @Binding var text: String
    var isPresented: Binding<Bool>?
    let prompt: String
    var minimizeBehavior: Bool = false

    func body(content: Content) -> some View {
        content.background {
            if isActive {
                if let isPresented {
                    Color.clear
                        .searchable(
                            text: $text,
                            isPresented: isPresented,
                            placement: .toolbar,
                            prompt: prompt
                        )
                } else if minimizeBehavior {
                    Color.clear
                        .searchable(text: $text, placement: .toolbar, prompt: prompt)
                        .searchToolbarBehavior(.minimize)
                } else {
                    Color.clear
                        .searchable(text: $text, placement: .toolbar, prompt: prompt)
                }
            }
        }
    }
}

/// Emits `.toolbarRole(.editor)` only while the active editor pane shows the top bar,
/// avoiding `.toolbarRole(.automatic)` preference collisions across mounted tabs in a `ZStack`.
struct MacActiveEditorToolbarRoleModifier: ViewModifier {
    let showsEditorRole: Bool

    func body(content: Content) -> some View {
        content.background {
            if showsEditorRole {
                Color.clear.toolbarRole(.editor)
            }
        }
    }
}

struct MacWorkspaceTabStripBar: View {
    @ObservedObject var controller: WorkspaceLayoutController
    @ObservedObject var store: WorkspaceStore
    let faviconStore: WebFaviconStore
    let onOpenInNewWindow: ((WorkspaceSidebarSelection, Bool, String?) -> Void)?

    private func resolvedIcon(
        for selection: WorkspaceSidebarSelection,
        paneID: UUID
    ) -> (systemImage: String, emoji: String?, image: UIImage?, cacheKey: String?) {
        let _ = store.assetRevisionTick
        switch selection {
        case .search:
            return ("magnifyingglass", nil, nil, nil)
        case .note(let path):
            if let view = store.view(at: path) {
                return (view.systemIcon, view.emojiIcon, nil, view.icon)
            }
            let rawIcon = store.linkMetadataEntry(forPath: path)?.icon
            let img = store.noteIconImage(forPath: path, frontmatterIcon: rawIcon)
            let emoji = (img == nil && rawIcon.map { !$0.isEmpty && WorkspacePath.attachmentKind(for: $0) != .image } == true) ? rawIcon : nil
            return ("doc.text", emoji, img, rawIcon)
        case .newDraft:
            return ("doc.text", nil, nil, nil)
        case .web(let urlString):
            let _ = faviconStore.revision
            if let url = WorkspacePath.browserPaneURL(from: urlString),
               !WorkspacePath.isBlankBrowserURL(url),
               let favicon = faviconStore.favicon(for: url) {
                return ("globe", nil, favicon.image, favicon.cacheKey)
            }
            return ("globe", nil, nil, nil)
        case .pluginPane(let descriptor):
            let presentation = store.pluginHost.panePresentation(paneID: paneID, descriptor: descriptor)
            switch presentation.icon {
            case .systemSymbol(let name):
                return (name, nil, nil, presentation.icon.cacheKey)
            case .text(let emoji):
                return (descriptor.systemImage, emoji, nil, presentation.icon.cacheKey)
            case .image(_, let img):
                return (descriptor.systemImage, nil, img, presentation.icon.cacheKey)
            }
        case .empty:
            return ("doc.text", nil, nil, nil)
        case .pendingURI:
            return ("hourglass", nil, nil, nil)
        case .whatsNew:
            return ("sparkles", nil, nil, nil)
        case .pendingUpdates:
            return ("arrow.trianglehead.2.clockwise", nil, nil, nil)
        }
    }

    var body: some View {
        let tabs = controller.tabs
        let tabItems = tabs.enumerated().map { index, tab in
            let isActive = tab.id == controller.activeTabID
            let nextIsActive = (index + 1 < tabs.count) && (tabs[index + 1].id == controller.activeTabID)
            let isLast = index == tabs.count - 1
            let icon = resolvedIcon(for: tab.activePane.selection, paneID: tab.activePane.id)
            return WorkspaceTabStripItem(
                id: tab.id,
                title: tab.displayTitle(using: store),
                systemImage: icon.systemImage,
                emojiIcon: icon.emoji,
                iconImage: icon.image,
                iconCacheKey: icon.cacheKey,
                isActive: isActive,
                showsTrailingSeparator: !isActive && !nextIsActive && !isLast
            )
        }

        VStack(spacing: 0) {
            HStack(spacing: 0) {
                WorkspaceTabStripView(
                    items: tabItems,
                    onSelectTab: { controller.selectTab(id: $0) },
                    onCloseTab: { _ = controller.closeTab(id: $0) },
                    onCloseOtherTabs: { controller.closeOtherTabs(keeping: $0) },
                    onOpenTabInNewWindow: onOpenInNewWindow.map { handler in
                        { tabID in
                            guard let tab = controller.tabs.first(where: { $0.id == tabID }) else { return }
                            let pane = tab.activePane
                            handler(pane.selection, false, pane.webTitle)
                        }
                    }
                )
                .padding(.leading, 6)
                .padding(.vertical, 2)

                Divider()
                    .frame(height: 16)
                    .padding(.horizontal, 4)

                Button {
                    WorkspaceCommandRouter.shared.dispatchInteractive(.command(id: CommandID.newTab))
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 6)
                .help("New Tab (⌘T)")
                .accessibilityLabel("New Tab")
                .accessibilityIdentifier("workspace-new-tab-button")
            }
            Divider()
        }
    }
}
#endif
