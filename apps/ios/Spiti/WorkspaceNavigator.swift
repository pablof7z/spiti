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

extension OpenDisposition {
    /// Configurable modifier-to-disposition actions for opening navigation targets on Mac.
    static let configurableModifierDispositions: [OpenDisposition] = [
        .backgroundTab,
        .newTab,
        .splitRight,
        .splitDown,
        .newWindow,
    ]

    var defaultNavigationModifiers: NavigationModifiers? {
        switch self {
        case .backgroundTab: return [.command]
        case .newTab: return [.command, .shift]
        case .splitRight: return [.shift]
        case .splitDown: return nil
        case .newWindow: return [.command, .option]
        default: return nil
        }
    }

    var modifierSettingsTitle: String {
        shortLabel()
    }
}

/// Bijective table mapping navigation modifier chords directly to `OpenDisposition`s.
/// Enforces non-empty chords and 1:1 uniqueness across dispositions.
struct NavigationModifierMap: Equatable, Hashable, Sendable {
    private var bindings: [OpenDisposition: NavigationModifiers]

    init(bindings: [OpenDisposition: NavigationModifiers] = [:]) {
        self.bindings = [:]
        for disposition in OpenDisposition.configurableModifierDispositions {
            if let mods = bindings[disposition] {
                set(mods, for: disposition)
            }
        }
    }

    static let defaults: NavigationModifierMap = {
        var map = NavigationModifierMap()
        for disposition in OpenDisposition.configurableModifierDispositions {
            if let mods = disposition.defaultNavigationModifiers {
                map.set(mods, for: disposition)
            }
        }
        return map
    }()

    func modifiers(for disposition: OpenDisposition) -> NavigationModifiers? {
        bindings[disposition]
    }

    func disposition(for modifiers: NavigationModifiers) -> OpenDisposition? {
        guard !modifiers.isEmpty else { return nil }
        return OpenDisposition.configurableModifierDispositions.first { bindings[$0] == modifiers }
    }

    mutating func set(_ modifiers: NavigationModifiers?, for disposition: OpenDisposition) {
        guard let modifiers, !modifiers.isEmpty else {
            bindings.removeValue(forKey: disposition)
            return
        }
        for (existingDisposition, existingModifiers) in bindings
            where existingDisposition != disposition && existingModifiers == modifiers {
            bindings.removeValue(forKey: existingDisposition)
        }
        bindings[disposition] = modifiers
    }
}

extension NavigationModifierMap: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode([String: NavigationModifiers].self)
        var map = NavigationModifierMap()
        for disposition in OpenDisposition.configurableModifierDispositions {
            if let mods = raw[disposition.wireValue] {
                map.set(mods, for: disposition)
            }
        }
        self = map
    }

    func encode(to encoder: Encoder) throws {
        var raw: [String: NavigationModifiers] = [:]
        for disposition in OpenDisposition.configurableModifierDispositions {
            if let mods = bindings[disposition], !mods.isEmpty {
                raw[disposition.wireValue] = mods
            }
        }
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }
}

extension OpenTargetCapabilities {
    static func webLink(
        surface: NavigationSurface,
        defaultDisposition: OpenDisposition? = nil
    ) -> OpenTargetCapabilities {
        let defaultDisp: OpenDisposition
        switch surface {
        case .webPane: defaultDisp = .currentPane
        case .launcher: defaultDisp = .newTab
        default: defaultDisp = .externalApp
        }
        return OpenTargetCapabilities(
            defaultDisposition: defaultDisposition ?? defaultDisp,
            supported: [.currentPane, .backgroundTab, .newTab, .splitRight, .splitDown, .newWindow, .externalApp]
        )
    }

    static let externalOnly = OpenTargetCapabilities(
        defaultDisposition: .externalApp,
        supported: [.externalApp]
    )
}

/// Pure, deterministic navigation policy shared across platforms and surfaces.
/// Precedence: explicit placement > configured modifier map (if supported) > web-link Option flip > target default.
enum WorkspaceNavigationPolicy {
    static func resolve(
        capabilities: OpenTargetCapabilities?,
        surface: NavigationSurface,
        modifiers: NavigationModifiers = [],
        modifierMap: NavigationModifierMap = .defaults,
        explicitPlacement: PanePlacement? = nil
    ) -> PanePlacement {
        if let explicitPlacement { return explicitPlacement }
        if let override = modifierDisposition(
            for: capabilities,
            surface: surface,
            modifiers: modifiers,
            modifierMap: modifierMap
        ) {
            return PanePlacement(disposition: override)
        }
        return PanePlacement(disposition: capabilities?.defaultDisposition ?? .currentPane)
    }

    static func modifierDisposition(
        for capabilities: OpenTargetCapabilities?,
        surface: NavigationSurface,
        modifiers: NavigationModifiers,
        modifierMap: NavigationModifierMap = .defaults
    ) -> OpenDisposition? {
        guard let capabilities, !modifiers.isEmpty else { return nil }
        if let mapped = modifierMap.disposition(for: modifiers) {
            return capabilities.supports(mapped) ? mapped : nil
        }
        if modifiers == .option, capabilities.supports(.externalApp) {
            return surface == .webPane ? .externalApp : .currentPane
        }
        return nil
    }

    static func resolve(
        selection: WorkspaceSidebarSelection,
        surface: NavigationSurface,
        modifiers: NavigationModifiers = [],
        modifierMap: NavigationModifierMap = .defaults,
        explicitPlacement: PanePlacement? = nil,
        defaultDisposition: OpenDisposition? = nil
    ) -> PanePlacement {
        let capabilities: OpenTargetCapabilities = selection.externalWebURL != nil
            ? .webLink(surface: surface, defaultDisposition: defaultDisposition)
            : .allPaneTargets(default: defaultDisposition ?? .currentPane)
        return resolve(
            capabilities: capabilities,
            surface: surface,
            modifiers: modifiers,
            modifierMap: modifierMap,
            explicitPlacement: explicitPlacement
        )
    }

    static func feedforwardSuffix(
        for capabilities: OpenTargetCapabilities?,
        surface: NavigationSurface = .launcher,
        modifiers: NavigationModifiers,
        modifierMap: NavigationModifierMap = .defaults
    ) -> String? {
        modifierDisposition(for: capabilities, surface: surface, modifiers: modifiers, modifierMap: modifierMap)?
            .presentation(surface: surface, capabilities: capabilities).feedforwardSuffix
    }

    @MainActor
    static func resolveCurrentMacClick(
        capabilities: OpenTargetCapabilities?,
        surface: NavigationSurface,
        trackedModifiers: NavigationModifiers = [],
        excludedModifiers: Set<NavigationModifiers> = [],
        hoverPreview: NavigationHoverPreviewController? = nil,
        modifierMap: NavigationModifierMap? = nil
    ) -> PanePlacement {
        let effectiveMap = modifierMap ?? KeymapStore.shared.navigationModifiers
        #if targetEnvironment(macCatalyst)
        hoverPreview?.clear()
        let modifiers = trackedModifiers
            .union(MacKeyModifiers.consumeCurrent())
        let effectiveModifiers = excludedModifiers.contains(modifiers) ? [] : modifiers
        return resolve(
            capabilities: capabilities,
            surface: surface,
            modifiers: effectiveModifiers,
            modifierMap: effectiveMap
        )
        #else
        return resolve(capabilities: capabilities, surface: surface, modifierMap: effectiveMap)
        #endif
    }

    static func hoverPreview(
        for target: NavigationHoverTarget,
        modifiers: NavigationModifiers,
        modifierMap: NavigationModifierMap = .defaults
    ) -> NavigationHoverPreview? {
        guard let capabilities = target.capabilities else { return nil }
        if !modifiers.isEmpty && target.excludedModifiers.contains(modifiers) {
            return nil
        }
        let resolved = resolve(
            capabilities: capabilities,
            surface: target.surface,
            modifiers: modifiers,
            modifierMap: modifierMap
        )
        if target.visibility == .modifiersOnly && (modifiers.isEmpty || resolved.disposition == capabilities.defaultDisposition) {
            return nil
        }
        return NavigationHoverPreview(
            presentation: resolved.presentation(surface: target.surface, capabilities: capabilities),
            destinationLabel: target.destinationLabel,
            disposition: resolved.disposition
        )
    }
}

/// Controls whether a hovered navigation target shows the preview pill on plain hover
/// or only when held modifiers resolve to a non-default disposition.
enum NavigationHoverVisibility: Equatable, Hashable, Sendable {
    case always
    case modifiersOnly
}

/// Immutable description of a hovered navigation target.
struct NavigationHoverTarget: Equatable, Hashable, Sendable {
    let id: String
    let destinationLabel: String
    let capabilities: OpenTargetCapabilities?
    let surface: NavigationSurface
    let visibility: NavigationHoverVisibility
    let excludedModifiers: Set<NavigationModifiers>

    fileprivate init(
        id: String,
        destinationLabel: String,
        capabilities: OpenTargetCapabilities?,
        surface: NavigationSurface,
        visibility: NavigationHoverVisibility,
        excludedModifiers: Set<NavigationModifiers> = []
    ) {
        self.id = id
        self.destinationLabel = destinationLabel
        self.capabilities = capabilities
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
            capabilities: .allPaneTargets(default: defaultDisposition),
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
            capabilities: .webLink(surface: surface),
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
            capabilities: .externalOnly,
            surface: surface,
            visibility: visibility,
            excludedModifiers: excludedModifiers
        )
    }

    static func pluginTarget(
        id: String,
        title: String,
        capabilities: OpenTargetCapabilities?,
        surface: NavigationSurface,
        visibility: NavigationHoverVisibility = .always,
        excludedModifiers: Set<NavigationModifiers> = []
    ) -> NavigationHoverTarget {
        NavigationHoverTarget(
            id: id,
            destinationLabel: title,
            capabilities: capabilities,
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
                capabilities: pane.capabilities,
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
                capabilities: .externalOnly,
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case nil:
            let trimmed = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
            return NavigationHoverTarget(
                id: id,
                destinationLabel: trimmed.isEmpty ? rawTarget : trimmed,
                capabilities: .allPaneTargets(),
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
                capabilities: .allPaneTargets(),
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
                capabilities: .allPaneTargets(),
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case .web(let urlString):
            return NavigationHoverTarget(
                id: id,
                destinationLabel: urlString,
                capabilities: .webLink(surface: surface),
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case .pluginPane(let descriptor):
            return NavigationHoverTarget(
                id: id,
                destinationLabel: descriptor.title,
                capabilities: .allPaneTargets(),
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case .whatsNew:
            return NavigationHoverTarget(
                id: id,
                destinationLabel: "What's New",
                capabilities: .allPaneTargets(),
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case .pendingUpdates:
            return NavigationHoverTarget(
                id: id,
                destinationLabel: "Pending Updates",
                capabilities: .allPaneTargets(),
                surface: surface,
                visibility: visibility,
                excludedModifiers: excludedModifiers
            )
        case .empty, .pendingURI:
            return NavigationHoverTarget(
                id: id,
                destinationLabel: "",
                capabilities: nil,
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
/// `WorkspaceNavigator.openTargetCapabilities`, and `NavigationHoverTarget.workspaceLink`.
enum WorkspaceClassifiedLink: Equatable, Sendable {
    case webURL(URL)
    case pluginPane(PluginURLPane, URL)
    case externalURL(URL)
    case note(storagePath: String)
    case attachment(assetPath: String, displayName: String)

    func capabilities(for surface: NavigationSurface) -> OpenTargetCapabilities {
        switch self {
        case .note:
            return .allPaneTargets()
        case .webURL:
            return .webLink(surface: surface)
        case .pluginPane(let pane, _):
            return pane.capabilities
        case .externalURL, .attachment:
            return .externalOnly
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
    case pinnedCommand
}

/// Stable reference-type `PluginNavigationHost` box updated in place so SwiftUI views
/// never reallocate environment objects on `store.revisionTick`.
@MainActor
final class PluginNavigationBox: PluginNavigationHost {
    var onOpenPath: ((String, PanePlacement?) -> Void)?
    var onOpenURL: ((URL) -> Void)?
    var onOpenPluginTarget: ((PluginNavigationTarget, PanePlacement?, Bool) -> String?)?

    func openPath(_ logicalPath: String, placement: PanePlacement?) {
        onOpenPath?(logicalPath, placement ?? ActiveCommandPlacement.current)
    }

    func openURL(_ url: URL) {
        onOpenURL?(url)
    }

    @discardableResult
    func openPluginTarget(
        _ target: PluginNavigationTarget,
        placement: PanePlacement?,
        revealIfOpen: Bool
    ) -> String? {
        onOpenPluginTarget?(target, placement ?? ActiveCommandPlacement.current, revealIfOpen)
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

struct ResolvedWorkspaceURL: Equatable, Sendable {
    enum Destination: Equatable, Sendable {
        case browser
        case plugin(PluginURLPane)
        case system
    }

    let url: URL
    let destination: Destination
    let isInferred: Bool
    let hasExplicitSystemHandler: Bool

    fileprivate init(
        url: URL, destination: Destination, isInferred: Bool = false, hasExplicitSystemHandler: Bool = false
    ) {
        self.url = url
        self.destination = destination
        self.isInferred = isInferred
        self.hasExplicitSystemHandler = hasExplicitSystemHandler
    }
}

/// Single execution entry point for opening workspace links across iOS and Mac Catalyst.
@MainActor
enum WorkspaceNavigator {
    static let browserDefaultDisposition: OpenDisposition = .newTab

    static func pluginPlacement(
        for target: PluginNavigationTarget,
        requested: PanePlacement?,
        surface: NavigationSurface,
        modifiers: NavigationModifiers = []
    ) -> PanePlacement {
        WorkspaceNavigationPolicy.resolve(
            capabilities: target.capabilities,
            surface: surface,
            modifiers: modifiers,
            modifierMap: KeymapStore.shared.navigationModifiers,
            explicitPlacement: requested
        )
    }

    nonisolated static func resolveURL(
        _ address: String,
        inferring browserAddress: WorkspaceWebAddress? = nil,
        pluginResolution: (URL) -> PluginURLResolution = { _ in .unhandled }
    ) -> ResolvedWorkspaceURL? {
        resolveAddress(OpenableWorkspaceAddress.parse(address), inferring: browserAddress, pluginResolution: pluginResolution)
    }

    private nonisolated static func resolveAddress(
        _ address: OpenableWorkspaceAddress?,
        inferring browserAddress: WorkspaceWebAddress? = nil,
        pluginResolution: (URL) -> PluginURLResolution
    ) -> ResolvedWorkspaceURL? {
        switch address {
        case .web(let web):
            return ResolvedWorkspaceURL(url: web.url, destination: .browser)
        case .external(let url):
            switch pluginResolution(url) {
            case .pane(let pane): return ResolvedWorkspaceURL(url: url, destination: .plugin(pane))
            case .system: return ResolvedWorkspaceURL(url: url, destination: .system, hasExplicitSystemHandler: true)
            case .invalid: return nil
            case .unhandled:
                if let browserAddress,
                   url.scheme.map({ !OpenableWorkspaceAddress.isRegisteredAppScheme($0) }) ?? true {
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
        resolveAddress(OpenableWorkspaceAddress.parse(address), inferring: browserAddress) {
            pluginHost.resolvePluginURL($0)
        }
    }

    static func resolveURIURL(_ address: WorkspaceURIAddress, pluginHost: SpitiPluginHost?) -> ResolvedWorkspaceURL? {
        guard case .url(let url) = address.destination else { return nil }
        return resolveAddress(url) { url in
            pluginHost?.resolvePluginURL(url) ?? .unhandled
        }
    }

    static func dispatchResolvedURL<Outcome>(
        _ target: ResolvedWorkspaceURL,
        externally: Bool,
        openBrowser: (URL) -> Outcome?,
        openPluginPane: (PluginURLPane) -> Outcome?,
        openSystem: () -> Outcome
    ) -> Outcome {
        if !externally {
            switch target.destination {
            case .browser:
                if let outcome = openBrowser(target.url) { return outcome }
            case .plugin(let pane):
                if let outcome = openPluginPane(pane) { return outcome }
            case .system:
                break
            }
        }
        return openSystem()
    }

    static func openResolvedURL(
        _ target: ResolvedWorkspaceURL,
        externally: Bool = false,
        openURL: OpenURLAction,
        openBrowser: ((URL) -> Bool)? = nil,
        openPluginPane: ((PluginURLPane) -> Void)? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        dispatchResolvedURL(
            target,
            externally: externally,
            openBrowser: { url -> Void? in
                guard openBrowser?(url) == true else { return nil }
                completion?(true)
                return ()
            },
            openPluginPane: { pane -> Void? in
                guard let openPluginPane else { return nil }
                openPluginPane(pane)
                completion?(true)
                return ()
            },
            openSystem: {
                guard canOpenInSystem(target) else {
                    completion?(false)
                    return
                }
                if let completion {
                    openURL(target.url, completion: completion)
                } else {
                    openURL(target.url)
                }
            }
        )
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

    static func openTargetCapabilities(
        forLinkTarget target: String,
        from sourcePath: String,
        store: WorkspaceStore,
        surface: NavigationSurface = .note
    ) -> OpenTargetCapabilities? {
        guard let classified = classifyWorkspaceLink(target, from: sourcePath, store: store) else {
            return nil
        }
        switch classified {
        case .note, .webURL, .pluginPane:
            return classified.capabilities(for: surface)
        case .externalURL, .attachment:
            return nil
        }
    }

    static func openExternalURL(
        _ url: URL,
        surface: NavigationSurface = .note,
        placement: PanePlacement? = nil,
        pluginHost: SpitiPluginHost? = nil,
        pluginNavigation: (any PluginNavigationHost)? = nil,
        openURL: OpenURLAction,
        openWebLink: ((URL, PanePlacement) -> Void)? = nil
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
            externally: placement?.disposition == .externalApp,
            openURL: openURL,
            openBrowser: { webURL in
                openBrowserLink(webURL, surface: surface, placement: placement, openWebLink: openWebLink)
            },
            openPluginPane: { pane in
                let nav = pluginNavigation ?? pluginHost?.navigation
                nav?.openPluginTarget(
                    pane.navigationTarget,
                    placement: placement,
                    revealIfOpen: false
                )
            }
        )
    }

    private static func openBrowserLink(
        _ url: URL,
        surface: NavigationSurface,
        placement: PanePlacement? = nil,
        openWebLink: ((URL, PanePlacement) -> Void)?,
        override: ((URL) -> Bool)? = nil
    ) -> Bool {
        if override?(url) == true { return true }
        #if targetEnvironment(macCatalyst)
        if let webURL = WorkspacePath.webURL(from: url.absoluteString), let openWebLink {
            let resolved = placement ?? WorkspaceNavigationPolicy.resolveCurrentMacClick(
                capabilities: .webLink(surface: surface),
                surface: surface
            )
            if resolved.disposition != .externalApp {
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
        placement: PanePlacement? = nil,
        pluginNavigation: (any PluginNavigationHost)? = nil,
        openURL: OpenURLAction,
        openWebLink: ((URL, PanePlacement) -> Void)? = nil,
        onOpenWebURL: ((URL) -> Bool)? = nil,
        onOpenNote: (String, PanePlacement) -> Void,
        onOpenAttachment: ((URL) -> Void)? = nil,
        onMissingAttachment: (() -> Void)? = nil
    ) {
        guard let classified = classifyWorkspaceLink(target, from: sourcePath, store: store) else { return }
        let resolvedPlacement = placement ?? WorkspaceNavigationPolicy.resolveCurrentMacClick(
            capabilities: classified.capabilities(for: surface),
            surface: surface
        )
        switch classified {
        case .webURL(let webURL):
            guard let resolved = resolveURL(webURL.absoluteString, pluginHost: store.pluginHost) else { return }
            openResolvedURL(resolved, externally: resolvedPlacement.disposition == .externalApp, openURL: openURL, openBrowser: { browserURL in
                openBrowserLink(
                    browserURL,
                    surface: surface,
                    placement: resolvedPlacement,
                    openWebLink: openWebLink,
                    override: onOpenWebURL
                )
            })
        case .pluginPane(let pane, let url):
            openResolvedURL(
                ResolvedWorkspaceURL(url: url, destination: .plugin(pane)),
                externally: resolvedPlacement.disposition == .externalApp,
                openURL: openURL,
                openPluginPane: { resolvedPane in
                    let nav = pluginNavigation ?? store.pluginHost.navigation
                    nav.openPluginTarget(
                        resolvedPane.navigationTarget,
                        placement: resolvedPlacement,
                        revealIfOpen: false
                    )
                }
            )
        case .externalURL(let url):
            openExternalURL(
                url,
                surface: surface,
                placement: resolvedPlacement,
                pluginHost: store.pluginHost,
                pluginNavigation: pluginNavigation,
                openURL: openURL,
                openWebLink: openWebLink
            )
        case .note(let resolved):
            onOpenNote(resolved, resolvedPlacement)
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
        openLinkInSplit: ((_ target: String, _ placement: PanePlacement) -> Void)? = nil,
        onOpenPage: (String) -> Void
    ) {
        #if targetEnvironment(macCatalyst)
        if let openLinkInSplit, disposition != .currentPane {
            let rootTarget = path.hasPrefix("/") ? path : "/\(path)"
            openLinkInSplit(rootTarget, PanePlacement(disposition: disposition))
            return
        }
        #endif
        onOpenPage(path)
    }

    static func openDispositionContextActions(
        dispositions: [OpenDisposition],
        surface: NavigationSurface = .note,
        capabilities: OpenTargetCapabilities = .allPaneTargets(),
        handler: @escaping (OpenDisposition) -> Void
    ) -> [UIMenuElement] {
        dispositions.map { disposition in
            let presentation = disposition.presentation(surface: surface, capabilities: capabilities)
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
        placement: PanePlacement,
        sourcePaneID: UUID?,
        controller: WorkspaceLayoutController,
        availableSize: CGSize?,
        openExternalURL: (URL) -> Void,
        openInNewWindow: ((WorkspaceSidebarSelection, Bool) -> Void)? = nil
    ) -> NavigationPlacement {
        switch placement.disposition {
        case .newWindow:
            if let openInNewWindow { openInNewWindow(selection, autoFocus); return .openedWithoutPane }
            controller.createTab(opening: selection, autoFocus: autoFocus)
            return .placed(paneID: controller.activePaneID)
        case .externalApp:
            guard let url = selection.externalWebURL else { return .failed }
            openExternalURL(url)
            return .openedWithoutPane
        default:
            return controller.placeInWorkspace(
                selection, autoFocus: autoFocus, placement: placement,
                sourcePaneID: sourcePaneID, availableSize: availableSize
            ).map { .placed(paneID: $0) } ?? .failed
        }
    }

    /// Single Mac Catalyst execution path for `PluginNavigationTarget` (shared by
    /// `WorkspaceSplitView` pane boxes and `WorkspaceViews` scene router).
    @discardableResult
    static func openPluginTarget(
        _ target: PluginNavigationTarget,
        placement: PanePlacement?,
        revealIfOpen: Bool,
        surface: NavigationSurface = .note,
        sourcePaneID: UUID?,
        controller: WorkspaceLayoutController,
        availableSize: CGSize?,
        openExternalURL: (URL) -> Void,
        openInNewWindow: ((WorkspaceSidebarSelection, Bool) -> Void)? = nil
    ) -> NavigationPlacement {
        let selection = WorkspaceSidebarSelection.pluginPane(target.descriptor)
        let modifiers = placement == nil ? MacKeyModifiers.consumeCurrent() : []
        if revealIfOpen, placement == nil, modifiers.isEmpty, controller.revealSelectionIfOpen(selection) {
            return .placed(paneID: controller.activePaneID)
        }
        let resolvedPlacement = pluginPlacement(
            for: target,
            requested: placement,
            surface: surface,
            modifiers: modifiers
        )
        return execute(
            selection: selection,
            placement: resolvedPlacement,
            sourcePaneID: sourcePaneID,
            controller: controller,
            availableSize: availableSize,
            openExternalURL: openExternalURL,
            openInNewWindow: openInNewWindow
        )
    }

    static func workspaceNoteContextActions<Target>(
        target: Target,
        openLinkInSplit: @escaping (Target, PanePlacement) -> Void
    ) -> [UIMenuElement] {
        openDispositionContextActions(
            dispositions: [.splitRight, .splitDown, .newTab, .newWindow],
            surface: .note,
            capabilities: .allPaneTargets()
        ) { disposition in
            openLinkInSplit(target, PanePlacement(disposition: disposition))
        }
    }
}

extension EnvironmentValues {
    @Entry var workspaceOpenLinkInSplit: ((_ target: String, _ placement: PanePlacement) -> Void)? = nil
    @Entry var workspaceOpenResolvedNote: ((WorkspaceResolvedNoteTarget, PanePlacement) -> Void)? = nil
    @Entry var workspaceOpenWebLink: ((_ url: URL, _ placement: PanePlacement) -> Void)? = nil
    @Entry var workspaceOpenInNewWindow: ((_ selection: WorkspaceSidebarSelection) -> Void)? = nil
}
#endif
