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
        disposition.presentation(surface: .launcher, support: .allPaneTargets()).feedforwardSuffix ?? ""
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
            guard supported.contains(action.disposition) else { return nil }
            return action.disposition.presentation(surface: surface, support: support).feedforwardSuffix
        }
        if supported.contains(.externalApp),
           modifiers == .option,
           modifierMap.action(for: .option) == nil {
            let flipped: OpenDisposition = surface == .webPane ? .externalApp : .currentPane
            return flipped.presentation(surface: surface, support: support).feedforwardSuffix
        }
        return nil
    }

    @MainActor
    static func resolveCurrentMacClick(
        support: DispositionSupport,
        surface: NavigationSurface,
        trackedModifiers: NavigationModifiers = [],
        excludedModifiers: Set<NavigationModifiers> = [],
        hoverPreview: NavigationHoverPreviewController? = nil,
        modifierMap: NavigationModifierMap? = nil
    ) -> OpenDisposition {
        let effectiveMap = modifierMap ?? KeymapStore.shared.navigationModifiers
        #if targetEnvironment(macCatalyst)
        hoverPreview?.clear()
        let modifiers = trackedModifiers
            .union(MacKeyModifiers.consumeCurrent())
        let effectiveModifiers = excludedModifiers.contains(modifiers) ? [] : modifiers
        return resolve(
            support: support,
            surface: surface,
            modifiers: effectiveModifiers,
            modifierMap: effectiveMap
        )
        #else
        return resolve(support: support, surface: surface, modifierMap: effectiveMap)
        #endif
    }

    static func hoverPreview(
        for target: NavigationHoverTarget,
        modifiers: NavigationModifiers,
        modifierMap: NavigationModifierMap = .defaults
    ) -> NavigationHoverPreview? {
        guard case .navigable(let defaultDisposition, _) = target.support else { return nil }
        if !modifiers.isEmpty && target.excludedModifiers.contains(modifiers) {
            return nil
        }
        let resolved = resolve(
            support: target.support,
            surface: target.surface,
            modifiers: modifiers,
            modifierMap: modifierMap
        )
        if target.visibility == .modifiersOnly && (modifiers.isEmpty || resolved == defaultDisposition) {
            return nil
        }
        return NavigationHoverPreview(
            presentation: resolved.presentation(surface: target.surface, support: target.support),
            destinationLabel: target.destinationLabel,
            disposition: resolved
        )
    }
}

/// Shared pure presentation metadata for an `OpenDisposition`.
/// Single source of truth for hover previews, Launcher/switcher feedforward, and context menus.
struct OpenDispositionPresentation: Equatable, Hashable, Sendable {
    let actionTitle: String
    let feedforwardSuffix: String?
    let systemImage: String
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

    func presentation(surface: NavigationSurface, support: DispositionSupport) -> OpenDispositionPresentation {
        switch self {
        case .currentPane:
            if case .navigable(_, let supported) = support,
               supported.contains(.externalApp),
               surface != .webPane {
                return OpenDispositionPresentation(
                    actionTitle: "Open in App",
                    feedforwardSuffix: "in App",
                    systemImage: "macwindow"
                )
            }
            return OpenDispositionPresentation(
                actionTitle: "Open",
                feedforwardSuffix: nil,
                systemImage: "arrow.right.circle"
            )
        case .split(.right):
            return OpenDispositionPresentation(
                actionTitle: "Open in Split Right",
                feedforwardSuffix: "in Split Right",
                systemImage: "rectangle.split.2x1"
            )
        case .split(.left):
            return OpenDispositionPresentation(
                actionTitle: "Open in Split Left",
                feedforwardSuffix: "in Split Left",
                systemImage: "rectangle.split.2x1"
            )
        case .split(.down):
            return OpenDispositionPresentation(
                actionTitle: "Open in Split Below",
                feedforwardSuffix: "in Split Below",
                systemImage: "rectangle.split.1x2"
            )
        case .split(.up):
            return OpenDispositionPresentation(
                actionTitle: "Open in Split Above",
                feedforwardSuffix: "in Split Above",
                systemImage: "rectangle.split.1x2"
            )
        case .newTab:
            return OpenDispositionPresentation(
                actionTitle: "Open in New Tab",
                feedforwardSuffix: "in New Tab",
                systemImage: "plus.rectangle.on.rectangle"
            )
        case .backgroundTab:
            return OpenDispositionPresentation(
                actionTitle: "Open in Background Tab",
                feedforwardSuffix: "in Background Tab",
                systemImage: "rectangle.stack.badge.plus"
            )
        case .newWindow:
            return OpenDispositionPresentation(
                actionTitle: "Open in New Window",
                feedforwardSuffix: "in New Window",
                systemImage: "macwindow.badge.plus"
            )
        case .externalApp:
            return OpenDispositionPresentation(
                actionTitle: "Open in Browser",
                feedforwardSuffix: "in Browser",
                systemImage: "safari"
            )
        }
    }
}

/// Controls whether a hovered navigation target shows the preview pill on plain hover
/// or only when held modifiers resolve to a non-default disposition.
enum NavigationHoverVisibility: Equatable, Hashable, Sendable {
    case always
    case modifiersOnly
}

/// Immutable description of a hovered navigation target.
/// Construct exclusively via canonical boundary factories so path formatting and link
/// classification stay inside `WorkspaceNavigator` / `LogicalPathCatalog`.
struct NavigationHoverTarget: Equatable, Hashable, Sendable {
    let id: String
    let destinationLabel: String
    let support: DispositionSupport
    let surface: NavigationSurface
    let visibility: NavigationHoverVisibility
    let excludedModifiers: Set<NavigationModifiers>

    fileprivate init(
        id: String,
        destinationLabel: String,
        support: DispositionSupport,
        surface: NavigationSurface,
        visibility: NavigationHoverVisibility,
        excludedModifiers: Set<NavigationModifiers> = []
    ) {
        self.id = id
        self.destinationLabel = destinationLabel
        self.support = support
        self.surface = surface
        self.visibility = visibility
        self.excludedModifiers = excludedModifiers
    }

    static func note(
        id: String,
        storagePath: String,
        catalog: LogicalPathCatalog,
        surface: NavigationSurface,
        defaultDisposition: OpenDisposition = .currentPane,
        visibility: NavigationHoverVisibility,
        excludedModifiers: Set<NavigationModifiers> = []
    ) -> NavigationHoverTarget {
        let label = catalog.logicalPath(forStorage: storagePath)
        return NavigationHoverTarget(
            id: id,
            destinationLabel: label,
            support: .allPaneTargets(default: defaultDisposition),
            surface: surface,
            visibility: visibility,
            excludedModifiers: excludedModifiers
        )
    }

    static func webURL(
        id: String,
        url: URL,
        surface: NavigationSurface,
        visibility: NavigationHoverVisibility = .always,
        excludedModifiers: Set<NavigationModifiers> = []
    ) -> NavigationHoverTarget {
        NavigationHoverTarget(
            id: id,
            destinationLabel: url.absoluteString,
            support: .webLink(surface: surface),
            surface: surface,
            visibility: visibility,
            excludedModifiers: excludedModifiers
        )
    }

    static func externalURL(
        id: String,
        url: URL,
        surface: NavigationSurface,
        visibility: NavigationHoverVisibility = .always,
        excludedModifiers: Set<NavigationModifiers> = []
    ) -> NavigationHoverTarget {
        NavigationHoverTarget(
            id: id,
            destinationLabel: url.absoluteString,
            support: .navigable(default: .externalApp, supported: [.externalApp]),
            surface: surface,
            visibility: visibility,
            excludedModifiers: excludedModifiers
        )
    }

    static func pluginTarget(
        id: String,
        title: String,
        support: DispositionSupport,
        surface: NavigationSurface,
        visibility: NavigationHoverVisibility = .always,
        excludedModifiers: Set<NavigationModifiers> = []
    ) -> NavigationHoverTarget {
        NavigationHoverTarget(
            id: id,
            destinationLabel: title,
            support: support,
            surface: surface,
            visibility: visibility,
            excludedModifiers: excludedModifiers
        )
    }

    @MainActor
    static func workspaceLink(
        id: String,
        rawTarget: String,
        from sourcePath: String,
        store: WorkspaceStore,
        surface: NavigationSurface,
        visibility: NavigationHoverVisibility = .always,
        excludedModifiers: Set<NavigationModifiers> = []
    ) -> NavigationHoverTarget {
        switch WorkspaceNavigator.classifyWorkspaceLink(rawTarget, from: sourcePath, store: store) {
        case .note(let storagePath):
            return .note(
                id: id,
                storagePath: storagePath,
                catalog: store.pathCatalog,
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case .webURL(let url):
            return .webURL(
                id: id,
                url: url,
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case .pluginPane(let pane, let url):
            return NavigationHoverTarget(
                id: id,
                destinationLabel: pane.descriptor.title.isEmpty ? url.absoluteString : pane.descriptor.title,
                support: pane.dispositionSupport.dispositionSupport,
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case .externalURL(let url):
            return .externalURL(
                id: id,
                url: url,
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case .attachment(_, let displayName):
            return NavigationHoverTarget(
                id: id,
                destinationLabel: displayName,
                support: .navigable(default: .externalApp, supported: [.externalApp]),
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case nil:
            let trimmed = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
            return NavigationHoverTarget(
                id: id,
                destinationLabel: trimmed.isEmpty ? rawTarget : trimmed,
                support: .allPaneTargets(),
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        }
    }

    static func sidebarSelection(
        id: String,
        selection: WorkspaceSidebarSelection,
        catalog: LogicalPathCatalog,
        surface: NavigationSurface,
        visibility: NavigationHoverVisibility = .modifiersOnly,
        excludedModifiers: Set<NavigationModifiers> = []
    ) -> NavigationHoverTarget {
        switch selection {
        case .search:
            return NavigationHoverTarget(
                id: id,
                destinationLabel: "Search",
                support: .allPaneTargets(),
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case .note(let path):
            return .note(
                id: id,
                storagePath: path,
                catalog: catalog,
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case .newDraft(let draft):
            return NavigationHoverTarget(
                id: id,
                destinationLabel: draft.displayTitle,
                support: .allPaneTargets(),
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case .web(let urlString):
            return NavigationHoverTarget(
                id: id,
                destinationLabel: urlString,
                support: .webLink(surface: surface),
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case .pluginPane(let descriptor):
            return NavigationHoverTarget(
                id: id,
                destinationLabel: descriptor.title,
                support: .allPaneTargets(),
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case .whatsNew:
            return NavigationHoverTarget(
                id: id,
                destinationLabel: "What's New",
                support: .allPaneTargets(),
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case .pendingUpdates:
            return NavigationHoverTarget(
                id: id,
                destinationLabel: "Pending Updates",
                support: .allPaneTargets(),
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case .empty, .pendingURI:
            return NavigationHoverTarget(
                id: id,
                destinationLabel: "",
                support: .none,
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        }
    }
}

/// Pure presentation model produced by `WorkspaceNavigationPolicy.hoverPreview(...)`.
struct NavigationHoverPreview: Equatable, Hashable, Sendable {
    let presentation: OpenDispositionPresentation
    let destinationLabel: String
    let disposition: OpenDisposition
}

/// Pure classification result shared by `WorkspaceNavigator.openWorkspaceLink`,
/// `WorkspaceNavigator.dispositionSupport`, and `NavigationHoverTarget.workspaceLink`.
enum WorkspaceClassifiedLink: Equatable, Sendable {
    case webURL(URL)
    case pluginPane(PluginURLPane, URL)
    case externalURL(URL)
    case note(storagePath: String)
    case attachment(assetPath: String, displayName: String)

    func dispositionSupport(for surface: NavigationSurface) -> DispositionSupport {
        switch self {
        case .note:
            return .allPaneTargets()
        case .webURL:
            return .webLink(surface: surface)
        case .pluginPane(let pane, _):
            return pane.dispositionSupport.dispositionSupport
        case .externalURL, .attachment:
            return .navigable(default: .externalApp, supported: [.externalApp])
        }
    }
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
        .note(path: path)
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
    var onOpenPluginTarget: ((PluginNavigationTarget, PluginOpenDisposition?, Bool) -> Void)?

    func openPath(_ logicalPath: String, disposition: PluginOpenDisposition?) {
        onOpenPath?(logicalPath, disposition)
    }

    func openURL(_ url: URL) {
        onOpenURL?(url)
    }

    func openPluginTarget(
        _ target: PluginNavigationTarget,
        disposition: PluginOpenDisposition?,
        revealIfOpen: Bool
    ) {
        onOpenPluginTarget?(target, disposition, revealIfOpen)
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
            let resolution = pluginHost.resolvePluginURL(url)
            if case .unhandled = resolution,
               let scheme = url.scheme, OpenableWorkspaceAddress.isRegisteredAppScheme(scheme) {
                return .system
            }
            return resolution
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

    static func classifyWorkspaceLink(
        _ target: String,
        from sourcePath: String,
        store: WorkspaceStore
    ) -> WorkspaceClassifiedLink? {
        if let webURL = WorkspacePath.webURL(from: target) {
            return .webURL(webURL)
        }
        if WorkspacePath.isExternalURL(target), let url = URL(string: target) {
            return classifyExternalURL(url, pluginHost: store.pluginHost)
        }
        guard let link = store.pathCatalog.resolveWorkspaceLink(target, from: sourcePath) else { return nil }
        switch link {
        case .external(let rawURL):
            if let webURL = WorkspacePath.webURL(from: rawURL) {
                return .webURL(webURL)
            }
            guard let url = URL(string: rawURL) else { return nil }
            return classifyExternalURL(url, pluginHost: store.pluginHost)
        case .note(let resolved):
            return .note(storagePath: resolved)
        case .attachment(let assetPath, _):
            let displayName = URL(fileURLWithPath: assetPath).lastPathComponent
            return .attachment(assetPath: assetPath, displayName: displayName.isEmpty ? assetPath : displayName)
        }
    }

    private static func classifyExternalURL(_ url: URL, pluginHost: SpitiPluginHost) -> WorkspaceClassifiedLink? {
        guard let resolved = resolveURL(url.absoluteString, pluginHost: pluginHost) else { return nil }
        switch resolved.destination {
        case .browser:
            return .webURL(resolved.url)
        case .plugin(let pane):
            return .pluginPane(pane, resolved.url)
        case .system:
            return .externalURL(resolved.url)
        }
    }

    static func dispositionSupport(
        forLinkTarget target: String,
        from sourcePath: String,
        store: WorkspaceStore,
        surface: NavigationSurface = .note
    ) -> DispositionSupport? {
        guard let classified = classifyWorkspaceLink(target, from: sourcePath, store: store) else {
            return nil
        }
        switch classified {
        case .note, .webURL, .pluginPane:
            return classified.dispositionSupport(for: surface)
        case .externalURL, .attachment:
            return nil
        }
    }

    static func openExternalURL(
        _ url: URL,
        surface: NavigationSurface = .note,
        disposition: OpenDisposition? = nil,
        pluginHost: SpitiPluginHost? = nil,
        pluginNavigation: (any PluginNavigationHost)? = nil,
        openURL: OpenURLAction,
        openWebLink: ((URL, OpenDisposition) -> Void)? = nil
    ) {
        guard WorkspacePath.isExternalURL(url.absoluteString) else { return }
        let resolved: ResolvedWorkspaceURL? = if let pluginHost {
            resolveURL(url.absoluteString, pluginHost: pluginHost)
        } else {
            resolveURL(url.absoluteString)
        }
        guard let resolved else { return }
        openResolvedURL(
            resolved,
            externally: disposition == .externalApp,
            openURL: openURL,
            openBrowser: { webURL in
                openBrowserLink(webURL, surface: surface, disposition: disposition, openWebLink: openWebLink)
            },
            openPluginPane: { pane in
                let nav = pluginNavigation ?? pluginHost?.navigation
                nav?.openPluginTarget(
                    pane.navigationTarget,
                    disposition: disposition?.pluginOpenDisposition,
                    revealIfOpen: false
                )
            }
        )
    }

    private static func openBrowserLink(
        _ url: URL,
        surface: NavigationSurface,
        disposition: OpenDisposition? = nil,
        openWebLink: ((URL, OpenDisposition) -> Void)?,
        override: ((URL) -> Bool)? = nil
    ) -> Bool {
        if override?(url) == true { return true }
        #if targetEnvironment(macCatalyst)
        if let webURL = WorkspacePath.webURL(from: url.absoluteString), let openWebLink {
            let resolved = disposition ?? WorkspaceNavigationPolicy.resolveCurrentMacClick(
                support: .webLink(surface: surface),
                surface: surface
            )
            if resolved != .externalApp {
                openWebLink(webURL, resolved)
                return true
            }
        }
        return false
        #else
        return false
        #endif
    }

    static func openWorkspaceLink(
        _ target: String,
        from sourcePath: String,
        store: WorkspaceStore,
        surface: NavigationSurface = .note,
        disposition: OpenDisposition? = nil,
        pluginNavigation: (any PluginNavigationHost)? = nil,
        openURL: OpenURLAction,
        openWebLink: ((URL, OpenDisposition) -> Void)? = nil,
        onOpenWebURL: ((URL) -> Bool)? = nil,
        onOpenNote: (String, OpenDisposition) -> Void,
        onOpenAttachment: ((URL) -> Void)? = nil,
        onMissingAttachment: (() -> Void)? = nil
    ) {
        guard let classified = classifyWorkspaceLink(target, from: sourcePath, store: store) else { return }
        let resolvedDisposition = disposition ?? WorkspaceNavigationPolicy.resolveCurrentMacClick(
            support: classified.dispositionSupport(for: surface),
            surface: surface
        )
        switch classified {
        case .webURL(let webURL):
            guard let resolved = resolveURL(webURL.absoluteString, pluginHost: store.pluginHost) else { return }
            openResolvedURL(resolved, externally: resolvedDisposition == .externalApp, openURL: openURL, openBrowser: { browserURL in
                openBrowserLink(
                    browserURL,
                    surface: surface,
                    disposition: resolvedDisposition,
                    openWebLink: openWebLink,
                    override: onOpenWebURL
                )
            })
        case .pluginPane(let pane, let url):
            if resolvedDisposition == .externalApp {
                openURL(url)
                return
            }
            let nav = pluginNavigation ?? store.pluginHost.navigation
            nav.openPluginTarget(
                pane.navigationTarget,
                disposition: resolvedDisposition.pluginOpenDisposition,
                revealIfOpen: false
            )
        case .externalURL(let url):
            openExternalURL(
                url,
                surface: surface,
                disposition: resolvedDisposition,
                pluginHost: store.pluginHost,
                pluginNavigation: pluginNavigation,
                openURL: openURL,
                openWebLink: openWebLink
            )
        case .note(let resolved):
            onOpenNote(resolved, resolvedDisposition)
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

    /// Opens a Kanban card or nested child note using an explicitly resolved `OpenDisposition`
    /// on Mac Catalyst and degrading cleanly to native `onOpenPage` on iOS/iPadOS.
    static func openKanbanCardNote(
        path: String,
        disposition: OpenDisposition,
        openLinkInSplit: ((_ target: String, _ disposition: OpenDisposition) -> Void)? = nil,
        onOpenPage: (String) -> Void
    ) {
        #if targetEnvironment(macCatalyst)
        if let openLinkInSplit, disposition != .currentPane {
            let rootTarget = path.hasPrefix("/") ? path : "/\(path)"
            openLinkInSplit(rootTarget, disposition)
            return
        }
        #endif
        onOpenPage(path)
    }

    static func openDispositionContextActions(
        dispositions: [OpenDisposition],
        surface: NavigationSurface = .note,
        support: DispositionSupport = .allPaneTargets(),
        handler: @escaping (OpenDisposition) -> Void
    ) -> [UIMenuElement] {
        dispositions.map { disposition in
            let presentation = disposition.presentation(surface: surface, support: support)
            return UIAction(
                title: presentation.actionTitle,
                image: UIImage(systemName: presentation.systemImage)
            ) { _ in
                handler(disposition)
            }
        }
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

    /// Single Mac Catalyst execution path for `PluginNavigationTarget` (shared by
    /// `WorkspaceSplitView` pane boxes and `WorkspaceViews` scene router).
    @discardableResult
    static func openPluginTarget(
        _ target: PluginNavigationTarget,
        disposition: PluginOpenDisposition?,
        revealIfOpen: Bool,
        surface: NavigationSurface = .note,
        sourcePaneID: UUID?,
        controller: WorkspaceLayoutController,
        availableSize: CGSize?,
        openExternalURL: (URL) -> Void,
        openInNewWindow: ((WorkspaceSidebarSelection, Bool) -> Void)? = nil
    ) -> Bool {
        let selection = WorkspaceSidebarSelection.pluginPane(target.descriptor)
        let modifiers = disposition == nil ? MacKeyModifiers.consumeCurrent() : []
        if revealIfOpen, disposition == nil, modifiers.isEmpty, controller.revealSelectionIfOpen(selection) {
            return true
        }
        let resolvedDisposition = WorkspaceNavigationPolicy.resolve(
            support: target.dispositionSupport.dispositionSupport,
            surface: surface,
            modifiers: modifiers,
            modifierMap: KeymapStore.shared.navigationModifiers,
            explicitDisposition: disposition?.openDisposition
        )
        return execute(
            selection: selection,
            disposition: resolvedDisposition,
            sourcePaneID: sourcePaneID,
            controller: controller,
            availableSize: availableSize,
            openExternalURL: openExternalURL,
            openInNewWindow: openInNewWindow
        )
    }

    static func workspaceNoteContextActions<Target>(
        target: Target,
        openLinkInSplit: @escaping (Target, OpenDisposition) -> Void
    ) -> [UIMenuElement] {
        openDispositionContextActions(
            dispositions: [.split(.right), .split(.down), .newTab, .newWindow],
            surface: .note,
            support: .allPaneTargets()
        ) { disposition in
            openLinkInSplit(target, disposition)
        }
    }
}

extension EnvironmentValues {
    @Entry var workspaceOpenLinkInSplit: ((_ target: String, _ disposition: OpenDisposition) -> Void)? = nil
    @Entry var workspaceOpenResolvedNote: ((WorkspaceResolvedNoteTarget, OpenDisposition) -> Void)? = nil
    @Entry var workspaceOpenWebLink: ((_ url: URL, _ disposition: OpenDisposition) -> Void)? = nil
    @Entry var workspaceOpenInNewWindow: ((_ selection: WorkspaceSidebarSelection) -> Void)? = nil
}
#endif
