import CoreGraphics
import Foundation
import SpitiPluginKit
import SwiftUI
import UIKit

enum SplitPlacement: String, Codable, Equatable, Hashable, Sendable {
    case before
    case after
}

extension SplitDirection {
    var splitAxis: SplitAxis {
        switch self {
        case .left, .right:
            return .vertical
        case .up, .down:
            return .horizontal
        }
    }

    var splitPlacement: SplitPlacement {
        switch self {
        case .left, .up:
            return .before
        case .right, .down:
            return .after
        }
    }
}

/// Canonical disposition for opening any navigation target across Spiti+.
/// On iOS/iPadOS, callers degrade to native navigation (no splits, tabs, or modifiers).
enum OpenDisposition: Equatable, Hashable, Sendable {
    case currentPane
    case split(SplitDirection)
    case newTab
    case backgroundTab
    case newWindow
    case externalApp
}

extension KanbanNoteOpenTarget {
    var openDisposition: OpenDisposition {
        switch self {
        case .currentPane: return .currentPane
        case .splitRight: return .split(.right)
        case .splitBelow: return .split(.down)
        case .foregroundTab: return .newTab
        case .backgroundTab: return .backgroundTab
        case .newWindow: return .newWindow
        }
    }
}

extension QuickActionOpenMode {
    var openDisposition: OpenDisposition {
        switch self {
        case .splitRight:
            return .split(.right)
        case .splitBelow:
            return .split(.down)
        case .currentPane:
            return .currentPane
        case .newTab:
            return .newTab
        case .newWindow:
            return .newWindow
        }
    }
}

struct WorkspaceResolvedNoteTarget {
    let path: String

    var selection: WorkspaceSidebarSelection {
        WorkspacePath.isRoot(path) ? .home : .note(path: path)
    }
}

enum NavigationSurface: Equatable, Hashable, Sendable {
    case sidebar
    case pinned
    case note
    case webPane
    case kanban
    case view
    case search
    case launcher
    case breadcrumb
    case quickAction
}

extension PluginOpenDisposition {
    var openDisposition: OpenDisposition {
        switch self {
        case .currentPane: return .currentPane
        case .splitRight: return .split(.right)
        case .splitBelow: return .split(.down)
        case .newTab: return .newTab
        case .backgroundTab: return .backgroundTab
        case .newWindow: return .newWindow
        }
    }
}

/// Stable reference-type `PluginNavigationHost` box updated in place so SwiftUI views
/// never reallocate environment objects on `store.revisionTick`.
@MainActor
final class PluginNavigationBox: PluginNavigationHost {
    var onOpenPath: ((String, PluginOpenDisposition?) -> Void)?
    var onOpenURL: ((URL) -> Void)?
    var onOpenPluginPane: ((PluginPaneDescriptor, PluginOpenDisposition?) -> Void)?

    func openPath(_ logicalPath: String, disposition: PluginOpenDisposition?) {
        onOpenPath?(logicalPath, disposition)
    }

    func openURL(_ url: URL) {
        onOpenURL?(url)
    }

    func openPluginPane(_ descriptor: PluginPaneDescriptor, disposition: PluginOpenDisposition?) {
        onOpenPluginPane?(descriptor, disposition)
    }
}

/// Stable per-pane registry of `PluginNavigationBox` instances keyed by pane ID.
@MainActor
final class PluginNavigationPaneBoxRegistry {
    private var boxes: [UUID: PluginNavigationBox] = [:]

    func box(for paneID: UUID) -> PluginNavigationBox {
        if let existing = boxes[paneID] {
            return existing
        }
        let created = PluginNavigationBox()
        boxes[paneID] = created
        return created
    }

    func prune(keeping activeIDs: Set<UUID>) {
        boxes = boxes.filter { activeIDs.contains($0.key) }
    }
}

/// Single execution entry point for opening workspace links across iOS and Mac Catalyst.
@MainActor
enum WorkspaceNavigator {
    static func openExternalURL(
        _ url: URL,
        surface: NavigationSurface = .note,
        openURL: OpenURLAction,
        openWebLink: ((URL, OpenDisposition) -> Void)? = nil
    ) {
        #if targetEnvironment(macCatalyst)
        if let webURL = WorkspacePath.webURL(from: url.absoluteString),
           handleModifiedWebURLClick(webURL, surface: surface, openWebLink: openWebLink) {
            return
        }
        #endif
        openURL(url)
    }

    static func openWorkspaceLink(
        _ target: String,
        from sourcePath: String,
        store: WorkspaceStore,
        surface: NavigationSurface = .note,
        openURL: OpenURLAction,
        openWebLink: ((URL, OpenDisposition) -> Void)? = nil,
        onOpenWebURL: ((URL) -> Bool)? = nil,
        onOpenNote: (String) -> Void,
        onOpenAttachment: ((URL) -> Void)? = nil,
        onMissingAttachment: (() -> Void)? = nil
    ) {
        if let onOpenWebURL, let webURL = WorkspacePath.webURL(from: target), onOpenWebURL(webURL) {
            return
        }
        if WorkspacePath.isExternalURL(target), let url = URL(string: target) {
            openExternalURL(url, surface: surface, openURL: openURL, openWebLink: openWebLink)
            return
        }
        guard let link = store.pathCatalog.resolveWorkspaceLink(target, from: sourcePath) else { return }
        switch link {
        case .external(let rawURL):
            if let onOpenWebURL, let webURL = WorkspacePath.webURL(from: rawURL), onOpenWebURL(webURL) {
                return
            }
            if let url = URL(string: rawURL) {
                openExternalURL(url, surface: surface, openURL: openURL, openWebLink: openWebLink)
            }
        case .note(let resolved):
            onOpenNote(resolved)
        case .attachment(let assetPath, _):
            if let localURL = store.localAssetURL(for: assetPath) {
                if let onOpenAttachment {
                    onOpenAttachment(localURL)
                } else {
                    openURL(localURL)
                }
            } else {
                onMissingAttachment?()
            }
        }
    }

    /// Opens a Kanban card or nested child note using the board's configured `openTarget`
    /// while preserving keyboard modifier overrides (`⌘`, `⇧`, `⌘⇧`, `⌘⌥`) on Mac Catalyst
    /// and degrading cleanly to native `onOpenPage` on iOS/iPadOS.
    static func openKanbanCardNote(
        path: String,
        openTarget: KanbanNoteOpenTarget,
        openLinkInSplit: ((_ target: String, _ disposition: OpenDisposition) -> Void)? = nil,
        onOpenPage: (String) -> Void
    ) {
        #if targetEnvironment(macCatalyst)
        if let openLinkInSplit {
            let modifiers = MacKeyModifiers.consumeCurrent()
            let targetSelection: WorkspaceSidebarSelection =
                WorkspacePath.isRoot(path) ? .home : .note(path: path)
            let disposition = WorkspaceNavigationPolicy.resolve(
                selection: targetSelection,
                surface: .kanban,
                modifiers: modifiers,
                defaultDisposition: openTarget.openDisposition
            )
            if disposition != .currentPane {
                let rootTarget = path.hasPrefix("/") ? path : "/\(path)"
                openLinkInSplit(rootTarget, disposition)
                return
            }
        }
        #endif
        onOpenPage(path)
    }
}

#if targetEnvironment(macCatalyst)
struct NavigationModifiers: OptionSet, Equatable, Hashable, Sendable {
    let rawValue: UInt8

    static let shift = NavigationModifiers(rawValue: 1 << 0)
    static let command = NavigationModifiers(rawValue: 1 << 1)
    static let option = NavigationModifiers(rawValue: 1 << 2)
    static let control = NavigationModifiers(rawValue: 1 << 3)

    init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    init(uiKeyModifierFlags flags: UIKeyModifierFlags) {
        var result: NavigationModifiers = []
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.alternate) { result.insert(.option) }
        if flags.contains(.control) { result.insert(.control) }
        self = result
    }
}

/// Pure, deterministic navigation policy for Mac Catalyst.
/// Precedence: explicit disposition > global modifier grammar > surface/board default disposition > built-in target default.
enum WorkspaceNavigationPolicy {
    static func resolve(
        selection: WorkspaceSidebarSelection,
        surface: NavigationSurface,
        modifiers: NavigationModifiers = [],
        explicitDisposition: OpenDisposition? = nil,
        defaultDisposition: OpenDisposition? = nil
    ) -> OpenDisposition {
        if let explicitDisposition {
            return explicitDisposition
        }
        if modifiers.contains([.command, .option]) {
            return .newWindow
        }
        if modifiers.contains([.command, .shift]) {
            return .newTab
        }
        if modifiers.contains(.command) {
            return .backgroundTab
        }
        if modifiers.contains(.shift) {
            return .split(.right)
        }
        let isExternalWebLink = selection.externalWebURL != nil
        if modifiers.contains(.option), isExternalWebLink {
            return surface == .webPane ? .externalApp : .currentPane
        }
        if isExternalWebLink {
            return surface == .webPane ? .currentPane : .externalApp
        }
        if let defaultDisposition {
            return defaultDisposition
        }
        return .currentPane
    }
}

/// Mac Catalyst pane/tab/external navigation helpers.
/// Enforces one canonical fallback when a split cannot fit: open in a new tab.
extension WorkspaceNavigator {
    @discardableResult
    static func execute(
        selection: WorkspaceSidebarSelection,
        autoFocus: Bool = false,
        disposition: OpenDisposition,
        sourcePaneID: UUID?,
        controller: WorkspaceLayoutController,
        availableSize: CGSize?,
        openExternalURL: (URL) -> Void,
        openInNewWindow: ((WorkspaceSidebarSelection, Bool) -> Void)? = nil
    ) -> Bool {
        let paneID = sourcePaneID ?? controller.activePaneID
        let normalizedSize: CGSize? = {
            guard let availableSize, availableSize.width > 0 else { return nil }
            return availableSize
        }()

        switch disposition {
        case .currentPane:
            controller.navigatePane(id: paneID, to: selection)
            if autoFocus, let notePath = selection.activeNotePath {
                controller.updatePane(id: paneID) { $0.pendingAutoFocusPath = notePath }
            }
            return true
        case .split(let direction):
            if !controller.splitPane(
                id: paneID,
                direction: direction,
                opening: selection,
                autoFocus: autoFocus,
                availableSize: normalizedSize
            ) {
                controller.createTab(opening: selection, autoFocus: autoFocus)
            }
            return true
        case .newTab:
            controller.createTab(opening: selection, autoFocus: autoFocus)
            return true
        case .backgroundTab:
            controller.createBackgroundTab(opening: selection)
            return true
        case .newWindow:
            if let openInNewWindow {
                openInNewWindow(selection, autoFocus)
            } else {
                controller.createTab(opening: selection, autoFocus: autoFocus)
            }
            return true
        case .externalApp:
            if let url = selection.externalWebURL {
                openExternalURL(url)
                return true
            }
            return false
        }
    }

    /// Resolves current Mac modifiers for a web link opened from a non-web surface (notes, contacts, properties).
    /// Returns true if handled in-app, false if the caller should fall through to the external default browser.
    @discardableResult
    static func handleModifiedWebURLClick(
        _ url: URL,
        surface: NavigationSurface,
        openWebLink: ((URL, OpenDisposition) -> Void)?
    ) -> Bool {
        guard let openWebLink else { return false }
        let modifiers = MacKeyModifiers.consumeCurrent()
        let disposition = WorkspaceNavigationPolicy.resolve(
            selection: .web(url: url.absoluteString),
            surface: surface,
            modifiers: modifiers
        )
        guard disposition != .externalApp else { return false }
        openWebLink(url, disposition)
        return true
    }

    static func workspaceNoteContextActions<Target>(
        target: Target,
        openLinkInSplit: @escaping (Target, OpenDisposition) -> Void
    ) -> [UIMenuElement] {
        [
            UIAction(title: "Open in Split Right", image: UIImage(systemName: "rectangle.split.2x1")) { _ in
                openLinkInSplit(target, .split(.right))
            },
            UIAction(title: "Open in Split Below", image: UIImage(systemName: "rectangle.split.1x2")) { _ in
                openLinkInSplit(target, .split(.down))
            },
            UIAction(title: "Open in New Tab", image: UIImage(systemName: "plus.rectangle.on.rectangle")) { _ in
                openLinkInSplit(target, .newTab)
            },
            UIAction(title: "Open in New Window", image: UIImage(systemName: "macwindow.badge.plus")) { _ in
                openLinkInSplit(target, .newWindow)
            },
        ]
    }
}

extension EnvironmentValues {
    @Entry var workspaceOpenLinkInSplit: ((_ target: String, _ disposition: OpenDisposition) -> Void)? = nil
    @Entry var workspaceOpenResolvedNote: ((WorkspaceResolvedNoteTarget, OpenDisposition) -> Void)? = nil
    @Entry var workspaceOpenWebLink: ((_ url: URL, _ disposition: OpenDisposition) -> Void)? = nil
    @Entry var workspaceOpenInNewWindow: ((_ selection: WorkspaceSidebarSelection) -> Void)? = nil
}
#endif
