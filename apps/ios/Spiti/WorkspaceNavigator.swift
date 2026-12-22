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

typealias NavigationModifiers = HotkeyModifiers

extension HotkeyModifiers {
    init(uiKeyModifierFlags flags: UIKeyModifierFlags) {
        self.init(uiFlags: flags)
    }
}

/// Configurable modifier-to-disposition actions for opening navigation targets on Mac.
enum NavigationModifierAction: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case backgroundTab
    case newTab
    case splitRight
    case splitBelow
    case newWindow

    var id: String { rawValue }

    var title: String {
        switch self {
        case .backgroundTab: return "Background Tab"
        case .newTab: return "New Tab"
        case .splitRight: return "Split Right"
        case .splitBelow: return "Split Below"
        case .newWindow: return "New Window"
        }
    }

    var feedforwardSuffix: String {
        switch self {
        case .backgroundTab: return "in Background Tab"
        case .newTab: return "in New Tab"
        case .splitRight: return "in Split Right"
        case .splitBelow: return "in Split Below"
        case .newWindow: return "in New Window"
        }
    }

    var defaultModifiers: NavigationModifiers? {
        switch self {
        case .backgroundTab: return [.command]
        case .newTab: return [.command, .shift]
        case .splitRight: return [.shift]
        case .splitBelow: return nil
        case .newWindow: return [.command, .option]
        }
    }

    var disposition: OpenDisposition {
        switch self {
        case .backgroundTab: return .backgroundTab
        case .newTab: return .newTab
        case .splitRight: return .split(.right)
        case .splitBelow: return .split(.down)
        case .newWindow: return .newWindow
        }
    }
}

/// Bijective table mapping navigation modifier chords to `NavigationModifierAction`s.
/// Enforces non-empty chords and 1:1 uniqueness across actions.
struct NavigationModifierMap: Equatable, Hashable, Sendable {
    private var bindings: [NavigationModifierAction: NavigationModifiers]

    init(bindings: [NavigationModifierAction: NavigationModifiers] = [:]) {
        self.bindings = [:]
        for action in NavigationModifierAction.allCases {
            if let mods = bindings[action] {
                set(mods, for: action)
            }
        }
    }

    static let defaults: NavigationModifierMap = {
        var map = NavigationModifierMap()
        for action in NavigationModifierAction.allCases {
            if let mods = action.defaultModifiers {
                map.set(mods, for: action)
            }
        }
        return map
    }()

    func modifiers(for action: NavigationModifierAction) -> NavigationModifiers? {
        bindings[action]
    }

    func action(for modifiers: NavigationModifiers) -> NavigationModifierAction? {
        guard !modifiers.isEmpty else { return nil }
        return NavigationModifierAction.allCases.first { bindings[$0] == modifiers }
    }

    func disposition(for modifiers: NavigationModifiers) -> OpenDisposition? {
        action(for: modifiers)?.disposition
    }

    mutating func set(_ modifiers: NavigationModifiers?, for action: NavigationModifierAction) {
        guard let modifiers, !modifiers.isEmpty else {
            bindings.removeValue(forKey: action)
            return
        }
        for (existingAction, existingModifiers) in bindings where existingAction != action && existingModifiers == modifiers {
            bindings.removeValue(forKey: existingAction)
        }
        bindings[action] = modifiers
    }
}

extension NavigationModifierMap: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode([String: NavigationModifiers].self)
        var map = NavigationModifierMap()
        for action in NavigationModifierAction.allCases {
            if let mods = raw[action.rawValue] {
                map.set(mods, for: action)
            }
        }
        self = map
    }

    func encode(to encoder: Encoder) throws {
        var raw: [String: NavigationModifiers] = [:]
        for action in NavigationModifierAction.allCases {
            if let mods = bindings[action], !mods.isEmpty {
                raw[action.rawValue] = mods
            }
        }
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }
}

/// Declares which open dispositions a navigation target or launcher command supports.
enum DispositionSupport: Equatable, Hashable, Sendable {
    case none
    case navigable(defaultDisposition: OpenDisposition, supported: Set<OpenDisposition>)

    static func navigable(
        default defaultDisposition: OpenDisposition,
        supported: Set<OpenDisposition>
    ) -> DispositionSupport {
        .navigable(defaultDisposition: defaultDisposition, supported: supported.union([defaultDisposition]))
    }

    static func allPaneTargets(default defaultDisposition: OpenDisposition = .currentPane) -> DispositionSupport {
        .navigable(
            default: defaultDisposition,
            supported: [.currentPane, .backgroundTab, .newTab, .split(.right), .split(.down), .newWindow]
        )
    }

    static let windowOnly: DispositionSupport = .navigable(
        default: .currentPane,
        supported: [.currentPane, .newWindow]
    )

    static func webLink(surface: NavigationSurface, defaultDisposition: OpenDisposition? = nil) -> DispositionSupport {
        let defaultDisp: OpenDisposition
        switch surface {
        case .webPane: defaultDisp = .currentPane
        case .launcher: defaultDisp = .newTab
        default: defaultDisp = .externalApp
        }
        return .navigable(
            default: defaultDisposition ?? defaultDisp,
            supported: [.currentPane, .backgroundTab, .newTab, .split(.right), .split(.down), .newWindow, .externalApp]
        )
    }
}

/// Pure, deterministic navigation policy shared across platforms and surfaces.
/// Precedence: explicit disposition > configured modifier map (if supported) > web-link Option flip > target default.
enum WorkspaceNavigationPolicy {
    static func resolve(
        support: DispositionSupport,
        surface: NavigationSurface,
        modifiers: NavigationModifiers = [],
        modifierMap: NavigationModifierMap = .defaults,
        explicitDisposition: OpenDisposition? = nil
    ) -> OpenDisposition {
        switch support {
        case .none:
            return explicitDisposition ?? .currentPane
        case .navigable(let defaultDisposition, let supported):
            if let explicitDisposition {
                return explicitDisposition
            }
            if let mapped = modifierMap.disposition(for: modifiers), supported.contains(mapped) {
                return mapped
            }
            if supported.contains(.externalApp),
               modifiers == .option,
               modifierMap.action(for: .option) == nil {
                return surface == .webPane ? .externalApp : .currentPane
            }
            return defaultDisposition
        }
    }

    static func resolve(
        selection: WorkspaceSidebarSelection,
        surface: NavigationSurface,
        modifiers: NavigationModifiers = [],
        modifierMap: NavigationModifierMap = .defaults,
        explicitDisposition: OpenDisposition? = nil,
        defaultDisposition: OpenDisposition? = nil
    ) -> OpenDisposition {
        let support: DispositionSupport = selection.externalWebURL != nil
            ? .webLink(surface: surface, defaultDisposition: defaultDisposition)
            : .allPaneTargets(default: defaultDisposition ?? .currentPane)
        return resolve(
            support: support,
            surface: surface,
            modifiers: modifiers,
            modifierMap: modifierMap,
            explicitDisposition: explicitDisposition
        )
    }

    static func feedforwardSuffix(
        for support: DispositionSupport,
        surface: NavigationSurface = .launcher,
        modifiers: NavigationModifiers,
        modifierMap: NavigationModifierMap = .defaults
    ) -> String? {
        guard !modifiers.isEmpty else { return nil }
        guard case .navigable(_, let supported) = support else { return nil }
        if let action = modifierMap.action(for: modifiers) {
            return supported.contains(action.disposition) ? action.feedforwardSuffix : nil
        }
        if supported.contains(.externalApp),
           modifiers == .option,
           modifierMap.action(for: .option) == nil {
            return surface == .webPane ? "in Browser" : "in App"
        }
        return nil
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

extension OpenDisposition {
    var pluginOpenDisposition: PluginOpenDisposition? {
        switch self {
        case .currentPane: return .currentPane
        case .split(.right): return .splitRight
        case .split(.down): return .splitBelow
        case .split(.left), .split(.up): return nil
        case .newTab: return .newTab
        case .backgroundTab: return .backgroundTab
        case .newWindow: return .newWindow
        case .externalApp: return nil
        }
    }
}

extension PluginDispositionSupport {
    var dispositionSupport: DispositionSupport {
        .navigable(
            default: defaultDisposition.openDisposition,
            supported: Set(supported.map(\.openDisposition))
        )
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

struct ResolvedWorkspaceURL: Equatable {
    enum Destination: Equatable {
        case browser
        case plugin(PluginURLPane)
        case system
    }

    let url: URL
    let destination: Destination
    let isInferred: Bool

    fileprivate init(url: URL, destination: Destination, isInferred: Bool = false) {
        self.url = url
        self.destination = destination
        self.isInferred = isInferred
    }
}

/// Single execution entry point for opening workspace links across iOS and Mac Catalyst.
@MainActor
enum WorkspaceNavigator {
    nonisolated private static let registeredAppSchemes: Set<String> = {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        return Set(types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.map { $0.lowercased() })
    }()

    nonisolated static func isRegisteredAppScheme(_ scheme: String) -> Bool {
        registeredAppSchemes.contains(scheme.lowercased())
    }

    nonisolated static func resolveURL(
        _ address: String,
        inferring browserAddress: WorkspaceWebAddress? = nil,
        pluginResolution: (URL) -> PluginURLResolution = { _ in .unhandled }
    ) -> ResolvedWorkspaceURL? {
        switch OpenableWorkspaceAddress.parse(address) {
        case .web(let web):
            return ResolvedWorkspaceURL(url: web.url, destination: .browser)
        case .external(let url):
            switch pluginResolution(url) {
            case .pane(let pane): return ResolvedWorkspaceURL(url: url, destination: .plugin(pane))
            case .system: return ResolvedWorkspaceURL(url: url, destination: .system)
            case .invalid: return nil
            case .unhandled:
                if let browserAddress {
                    return ResolvedWorkspaceURL(url: browserAddress.url, destination: .browser, isInferred: true)
                }
                return ResolvedWorkspaceURL(url: url, destination: .system)
            }
        case nil:
            return browserAddress.map { ResolvedWorkspaceURL(url: $0.url, destination: .browser, isInferred: true) }
        }
    }

    static func resolveURL(
        _ address: String,
        inferring browserAddress: WorkspaceWebAddress? = nil,
        pluginHost: SpitiPluginHost
    ) -> ResolvedWorkspaceURL? {
        resolveURL(address, inferring: browserAddress) { url in
            if let scheme = url.scheme, isRegisteredAppScheme(scheme) {
                return .system
            }
            return pluginHost.resolvePluginURL(url)
        }
    }

    static func openResolvedURL(
        _ target: ResolvedWorkspaceURL,
        externally: Bool = false,
        openURL: OpenURLAction,
        openBrowser: ((URL) -> Bool)? = nil,
        openPluginPane: ((PluginURLPane) -> Void)? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        if !externally {
            switch target.destination {
            case .browser where openBrowser?(target.url) == true:
                completion?(true)
                return
            case .plugin(let pane):
                if let openPluginPane {
                    openPluginPane(pane)
                    completion?(true)
                    return
                }
            default:
                break
            }
        }
        if let completion {
            openURL(target.url, completion: completion)
        } else {
            openURL(target.url)
        }
    }

    static func openExternalURL(
        _ url: URL,
        surface: NavigationSurface = .note,
        openURL: OpenURLAction,
        openWebLink: ((URL, OpenDisposition) -> Void)? = nil
    ) {
        guard let resolved = resolveURL(url.absoluteString) else { return }
        openResolvedURL(resolved, openURL: openURL, openBrowser: { webURL in
            openBrowserLink(webURL, surface: surface, openWebLink: openWebLink)
        })
    }

    private static func openBrowserLink(
        _ url: URL,
        surface: NavigationSurface,
        openWebLink: ((URL, OpenDisposition) -> Void)?,
        override: ((URL) -> Bool)? = nil
    ) -> Bool {
        if override?(url) == true { return true }
        #if targetEnvironment(macCatalyst)
        return handleModifiedWebURLClick(url, surface: surface, openWebLink: openWebLink)
        #else
        return false
        #endif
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
        guard let link = store.pathCatalog.resolveWorkspaceLink(target, from: sourcePath) else { return }
        switch link {
        case .external(let rawURL):
            guard let resolved = resolveURL(rawURL, pluginHost: store.pluginHost) else { return }
            openResolvedURL(resolved, openURL: openURL, openBrowser: { webURL in
                openBrowserLink(webURL, surface: surface, openWebLink: openWebLink, override: onOpenWebURL)
            }, openPluginPane: { pane in
                store.pluginHost.navigation.openPluginPane(pane.descriptor, disposition: pane.disposition)
            })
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
                modifierMap: KeymapStore.shared.navigationModifiers,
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
            modifiers: modifiers,
            modifierMap: KeymapStore.shared.navigationModifiers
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
