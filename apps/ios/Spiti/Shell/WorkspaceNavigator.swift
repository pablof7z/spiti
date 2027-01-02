import CoreGraphics
import Foundation
import SpitiExtensionPoints
import SwiftUI
import UIKit
import SpitiCore

enum SplitPlacement: String, Codable, Equatable, Hashable, Sendable {
    case before
    case after
}

extension SplitDirection {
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

extension DispositionKind {
    /// Configurable modifier-to-disposition actions for opening navigation targets on Mac.
    static let configurableModifierDispositions: [DispositionKind] = [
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

/// Bijective table mapping navigation modifier chords directly to `DispositionKind`s.
/// Enforces non-empty chords and 1:1 uniqueness across disposition kinds.
struct NavigationModifierMap: Equatable, Hashable, Sendable {
    private var bindings: [DispositionKind: NavigationModifiers]

    init(bindings: [DispositionKind: NavigationModifiers] = [:]) {
        self.bindings = [:]
        for disposition in DispositionKind.configurableModifierDispositions {
            if let mods = bindings[disposition] {
                set(mods, for: disposition)
            }
        }
    }

    static let defaults: NavigationModifierMap = {
        var map = NavigationModifierMap()
        for disposition in DispositionKind.configurableModifierDispositions {
            if let mods = disposition.defaultNavigationModifiers {
                map.set(mods, for: disposition)
            }
        }
        return map
    }()

    func modifiers(for disposition: DispositionKind) -> NavigationModifiers? {
        bindings[disposition]
    }

    func disposition(for modifiers: NavigationModifiers) -> DispositionKind? {
        guard !modifiers.isEmpty else { return nil }
        return DispositionKind.configurableModifierDispositions.first { bindings[$0] == modifiers }
    }

    mutating func set(_ modifiers: NavigationModifiers?, for disposition: DispositionKind) {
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
        for disposition in DispositionKind.configurableModifierDispositions {
            if let mods = raw[disposition.wireValue] {
                map.set(mods, for: disposition)
            }
        }
        self = map
    }

    func encode(to encoder: Encoder) throws {
        var raw: [String: NavigationModifiers] = [:]
        for disposition in DispositionKind.configurableModifierDispositions {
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
        defaultDisposition: DispositionKind? = nil
    ) -> OpenTargetCapabilities {
        let defaultDisp: DispositionKind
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
/// Precedence: explicit disposition > configured modifier map (if supported) > web-link Option flip > target default.
enum WorkspaceNavigationPolicy {
    static func resolve(
        capabilities: OpenTargetCapabilities?,
        surface: NavigationSurface,
        modifiers: NavigationModifiers = [],
        modifierMap: NavigationModifierMap = .defaults,
        explicitDisposition: Disposition? = nil
    ) -> Disposition {
        if let explicitDisposition { return explicitDisposition }
        if let override = modifierDisposition(
            for: capabilities,
            surface: surface,
            modifiers: modifiers,
            modifierMap: modifierMap
        ) {
            return override.defaultDisposition
        }
        return (capabilities?.defaultDisposition ?? .currentPane).defaultDisposition
    }

    static func modifierDisposition(
        for capabilities: OpenTargetCapabilities?,
        surface: NavigationSurface,
        modifiers: NavigationModifiers,
        modifierMap: NavigationModifierMap = .defaults
    ) -> DispositionKind? {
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
        explicitDisposition: Disposition? = nil,
        defaultDisposition: DispositionKind? = nil
    ) -> Disposition {
        resolve(
            capabilities: .allPaneTargets(default: defaultDisposition ?? .currentPane),
            surface: surface,
            modifiers: modifiers,
            modifierMap: modifierMap,
            explicitDisposition: explicitDisposition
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
    ) -> Disposition {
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
        if target.visibility == .modifiersOnly && (modifiers.isEmpty || resolved.kind == capabilities.defaultDisposition) {
            return nil
        }
        return NavigationHoverPreview(
            presentation: resolved.presentation(surface: target.surface, capabilities: capabilities),
            destinationLabel: target.destinationLabel,
            disposition: resolved.kind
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
        defaultDisposition: DispositionKind = .currentPane,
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
            let label = pane.hoverLabel ?? (pane.descriptor.title.isEmpty ? url.absoluteString : pane.descriptor.title)
            let caps = (surface != .launcher && surface != .webPane)
                ? (pane.noteLinkCapabilities ?? pane.capabilities)
                : pane.capabilities
            return NavigationHoverTarget(
                id: id,
                destinationLabel: label,
                capabilities: caps,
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
        case .pendingSubNote(let path, let draft):
            return NavigationHoverTarget(
                id: id,
                destinationLabel: draft.title.isEmpty ? WorkspacePath.displayName(for: path) : draft.title,
                capabilities: .allPaneTargets(),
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
    let disposition: DispositionKind
}

struct ResolvedPluginURLPane: Equatable, Hashable, Sendable {
    let descriptor: PaneDescriptor
    let actionTitle: String
    let capabilities: OpenTargetCapabilities
    let noteLinkCapabilities: OpenTargetCapabilities?
    let hoverLabel: String?

    init(
        descriptor: PaneDescriptor,
        actionTitle: String,
        capabilities: OpenTargetCapabilities,
        noteLinkCapabilities: OpenTargetCapabilities? = nil,
        hoverLabel: String? = nil
    ) {
        self.descriptor = descriptor
        self.actionTitle = actionTitle
        self.capabilities = capabilities
        self.noteLinkCapabilities = noteLinkCapabilities
        self.hoverLabel = hoverLabel
    }

    var navigationTarget: ExtensionNavigationTarget {
        ExtensionNavigationTarget(descriptor: descriptor, capabilities: capabilities)
    }
}

/// Pure classification result shared by `WorkspaceNavigator.openWorkspaceLink`,
/// `WorkspaceNavigator.openTargetCapabilities`, and `NavigationHoverTarget.workspaceLink`.
enum WorkspaceClassifiedLink: Equatable, Sendable {
    case webURL(URL)
    case pluginPane(ResolvedPluginURLPane, URL)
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
            if surface != .launcher && surface != .webPane, let noteCaps = pane.noteLinkCapabilities {
                return noteCaps
            }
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

/// Stable reference-type `NavigationService` box updated in place so SwiftUI views
/// never reallocate environment objects on `store.revisionTick`.
@MainActor
final class PluginNavigationBox: NavigationService {
    var onOpenPath: ((String, Disposition?) -> Void)?
    var onOpenURL: ((URL) -> Void)?
    var onOpenSystemURL: ((URL) -> Void)?
    var onOpenPluginTarget: ((ExtensionNavigationTarget, Disposition?, Bool) -> String?)?
    var onPresentSheet: ((AnyView, (@MainActor () -> Void)?) -> Void)?
    var onDismissSheet: (() -> Void)?

    func openPath(_ logicalPath: String, disposition: Disposition?) {
        onOpenPath?(logicalPath, disposition ?? ActiveCommandDisposition.current)
    }

    func openURL(_ url: URL) {
        onOpenURL?(url)
    }

    func openSystemURL(_ url: URL) {
        (onOpenSystemURL ?? onOpenURL)?(url)
    }

    @discardableResult
    func openPane(
        _ descriptor: PaneDescriptor,
        capabilities: OpenTargetCapabilities,
        disposition: Disposition?,
        revealIfOpen: Bool
    ) -> String? {
        openPluginTarget(
            ExtensionNavigationTarget(descriptor: descriptor, capabilities: capabilities),
            disposition: disposition,
            revealIfOpen: revealIfOpen
        )
    }

    @discardableResult
    func openPluginTarget(
        _ target: ExtensionNavigationTarget,
        disposition: Disposition?,
        revealIfOpen: Bool
    ) -> String? {
        onOpenPluginTarget?(target, disposition ?? ActiveCommandDisposition.current, revealIfOpen)
    }

    func presentSheet(_ view: AnyView, onDismiss: (@MainActor () -> Void)?) {
        if let onPresentSheet {
            onPresentSheet(view, onDismiss)
        } else {
            onDismiss?()
        }
    }

    func dismissSheet() {
        onDismissSheet?()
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
        case plugin(ResolvedPluginURLPane)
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
    static let browserDefaultDisposition: DispositionKind = .newTab

    static func pluginDisposition(
        for target: ExtensionNavigationTarget,
        requested: Disposition?,
        surface: NavigationSurface,
        modifiers: NavigationModifiers = []
    ) -> Disposition {
        WorkspaceNavigationPolicy.resolve(
            capabilities: target.capabilities,
            surface: surface,
            modifiers: modifiers,
            modifierMap: KeymapStore.shared.navigationModifiers,
            explicitDisposition: requested
        )
    }

    nonisolated static func resolveURL(
        _ address: String,
        inferring browserAddress: WorkspaceWebAddress? = nil,
        pluginResolution: (URL) -> URLResolution = { _ in .unhandled }
    ) -> ResolvedWorkspaceURL? {
        resolveAddress(OpenableWorkspaceAddress.parse(address), inferring: browserAddress, pluginResolution: pluginResolution)
    }

    private nonisolated static func resolveInferredBrowserAddress(
        _ browserAddress: WorkspaceWebAddress?,
        pluginResolution: (URL) -> URLResolution
    ) -> ResolvedWorkspaceURL? {
        guard let browserAddress else { return nil }
        switch pluginResolution(browserAddress.url) {
        case .pane(let descriptor, let actionTitle, let capabilities, let noteLinkCapabilities, let hoverLabel):
            return ResolvedWorkspaceURL(
                url: browserAddress.url,
                destination: .plugin(ResolvedPluginURLPane(
                    descriptor: descriptor,
                    actionTitle: actionTitle,
                    capabilities: capabilities,
                    noteLinkCapabilities: noteLinkCapabilities,
                    hoverLabel: hoverLabel
                )),
                isInferred: true
            )
        case .system:
            return ResolvedWorkspaceURL(
                url: browserAddress.url,
                destination: .system,
                isInferred: true,
                hasExplicitSystemHandler: true
            )
        case .invalid:
            return nil
        case .unhandled:
            return ResolvedWorkspaceURL(url: browserAddress.url, destination: .system, isInferred: true)
        }
    }

    private nonisolated static func resolveAddress(
        _ address: OpenableWorkspaceAddress?,
        inferring browserAddress: WorkspaceWebAddress? = nil,
        pluginResolution: (URL) -> URLResolution
    ) -> ResolvedWorkspaceURL? {
        switch address {
        case .web(let web):
            switch pluginResolution(web.url) {
            case .pane(let descriptor, let actionTitle, let capabilities, let noteLinkCapabilities, let hoverLabel):
                return ResolvedWorkspaceURL(
                    url: web.url,
                    destination: .plugin(ResolvedPluginURLPane(
                        descriptor: descriptor,
                        actionTitle: actionTitle,
                        capabilities: capabilities,
                        noteLinkCapabilities: noteLinkCapabilities,
                        hoverLabel: hoverLabel
                    ))
                )
            case .system:
                return ResolvedWorkspaceURL(url: web.url, destination: .system, hasExplicitSystemHandler: true)
            case .invalid:
                return nil
            case .unhandled:
                return ResolvedWorkspaceURL(url: web.url, destination: .system)
            }
        case .external(let url):
            switch pluginResolution(url) {
            case .pane(let descriptor, let actionTitle, let capabilities, let noteLinkCapabilities, let hoverLabel):
                return ResolvedWorkspaceURL(
                    url: url,
                    destination: .plugin(ResolvedPluginURLPane(
                        descriptor: descriptor,
                        actionTitle: actionTitle,
                        capabilities: capabilities,
                        noteLinkCapabilities: noteLinkCapabilities,
                        hoverLabel: hoverLabel
                    ))
                )
            case .system: return ResolvedWorkspaceURL(url: url, destination: .system, hasExplicitSystemHandler: true)
            case .invalid: return nil
            case .unhandled:
                if let browserAddress,
                   url.scheme.map({ !OpenableWorkspaceAddress.isRegisteredAppScheme($0) }) ?? true {
                    return resolveInferredBrowserAddress(browserAddress, pluginResolution: pluginResolution)
                }
                return ResolvedWorkspaceURL(url: url, destination: .system)
            }
        case nil:
            return resolveInferredBrowserAddress(browserAddress, pluginResolution: pluginResolution)
        }
    }

    static func resolveURL(
        _ address: String,
        inferring browserAddress: WorkspaceWebAddress? = nil,
        pluginHost: SpitiExtensionHost
    ) -> ResolvedWorkspaceURL? {
        resolveAddress(OpenableWorkspaceAddress.parse(address), inferring: browserAddress) {
            pluginHost.resolvePluginURL($0)
        }
    }

    static func resolveURIURL(_ address: WorkspaceURIAddress, pluginHost: SpitiExtensionHost?) -> ResolvedWorkspaceURL? {
        guard case .url(let url) = address.destination else { return nil }
        return resolveAddress(url) { url in
            pluginHost?.resolvePluginURL(url) ?? .unhandled
        }
    }

    static func dispatchResolvedURL<Outcome>(
        _ target: ResolvedWorkspaceURL,
        externally: Bool,
        openPluginPane: (ResolvedPluginURLPane) -> Outcome?,
        openSystem: () -> Outcome
    ) -> Outcome {
        if !externally {
            switch target.destination {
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
        openPluginPane: ((ResolvedPluginURLPane) -> Void)? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        dispatchResolvedURL(
            target,
            externally: externally,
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
            return classifyExternalURL(webURL, pluginHost: store.pluginHost)
        }
        if WorkspacePath.isExternalURL(target), let url = URL(string: target) {
            return classifyExternalURL(url, pluginHost: store.pluginHost)
        }
        guard let link = store.pathCatalog.resolveWorkspaceLink(target, from: sourcePath) else { return nil }
        switch link {
        case .external(let rawURL):
            guard let url = URL(string: rawURL) else { return nil }
            return classifyExternalURL(url, pluginHost: store.pluginHost)
        case .note(let resolved):
            return .note(storagePath: resolved)
        case .attachment(let assetPath, _):
            let displayName = URL(fileURLWithPath: assetPath).lastPathComponent
            return .attachment(assetPath: assetPath, displayName: displayName.isEmpty ? assetPath : displayName)
        }
    }

    private static func classifyExternalURL(_ url: URL, pluginHost: SpitiExtensionHost) -> WorkspaceClassifiedLink? {
        guard let resolved = resolveURL(url.absoluteString, pluginHost: pluginHost) else { return nil }
        switch resolved.destination {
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
        disposition: Disposition? = nil,
        pluginHost: SpitiExtensionHost? = nil,
        pluginNavigation: (any NavigationService)? = nil,
        openURL: OpenURLAction,
        openWebLink: ((URL, Disposition) -> Void)? = nil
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
            openPluginPane: { pane in
                let nav = pluginNavigation ?? pluginHost?.navigation
                nav?.openPane(
                    pane.descriptor,
                    capabilities: pane.capabilities,
                    disposition: disposition,
                    revealIfOpen: false
                )
            }
        )
    }

    static func openWorkspaceLink(
        _ target: String,
        from sourcePath: String,
        store: WorkspaceStore,
        surface: NavigationSurface = .note,
        disposition: Disposition? = nil,
        pluginNavigation: (any NavigationService)? = nil,
        openURL: OpenURLAction,
        openWebLink: ((URL, Disposition) -> Void)? = nil,
        onOpenWebURL: ((URL) -> Bool)? = nil,
        onOpenNote: (String, Disposition) -> Void,
        onOpenAttachment: ((URL) -> Void)? = nil,
        onMissingAttachment: (() -> Void)? = nil
    ) {
        guard let classified = classifyWorkspaceLink(target, from: sourcePath, store: store) else { return }
        let resolvedDisposition = disposition ?? WorkspaceNavigationPolicy.resolveCurrentMacClick(
            capabilities: classified.capabilities(for: surface),
            surface: surface
        )
        switch classified {
        case .webURL(let webURL):
            if resolvedDisposition != .externalApp, onOpenWebURL?(webURL) == true {
                return
            }
            if resolvedDisposition != .externalApp, let openWebLink {
                openWebLink(webURL, resolvedDisposition)
                return
            }
            openURL(webURL)
        case .pluginPane(let pane, let url):
            if resolvedDisposition != .externalApp,
               WorkspacePath.webURL(from: url.absoluteString) != nil,
               onOpenWebURL?(url) == true {
                return
            }
            openResolvedURL(
                ResolvedWorkspaceURL(url: url, destination: .plugin(pane)),
                externally: resolvedDisposition == .externalApp,
                openURL: openURL,
                openPluginPane: { resolvedPane in
                    let nav = pluginNavigation ?? store.pluginHost.navigation
                    nav.openPane(
                        resolvedPane.descriptor,
                        capabilities: resolvedPane.capabilities,
                        disposition: resolvedDisposition,
                        revealIfOpen: false
                    )
                }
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

    /// Opens a Kanban card or nested child note using an explicitly resolved `Disposition`
    /// on Mac Catalyst and degrading cleanly to native `onOpenPage` on iOS/iPadOS.
    static func openKanbanCardNote(
        path: String,
        disposition: Disposition,
        openLinkInSplit: ((_ target: String, _ disposition: Disposition) -> Void)? = nil,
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
        dispositions: [DispositionKind],
        surface: NavigationSurface = .note,
        capabilities: OpenTargetCapabilities = .allPaneTargets(),
        handler: @escaping (Disposition) -> Void
    ) -> [UIMenuElement] {
        dispositions.map { kind in
            let presentation = kind.presentation(surface: surface, capabilities: capabilities)
            return UIAction(
                title: presentation.actionTitle,
                image: UIImage(systemName: presentation.systemImage)
            ) { _ in
                handler(kind.defaultDisposition)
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
        disposition: Disposition,
        sourcePaneID: UUID?,
        controller: WorkspaceLayoutController,
        availableSize: CGSize?,
        openExternalURL: (URL) -> Void,
        openInNewWindow: ((WorkspaceSidebarSelection, Bool) -> Void)? = nil
    ) -> NavigationPlacement {
        switch disposition {
        case .newWindow:
            if let openInNewWindow { openInNewWindow(selection, autoFocus); return .openedWithoutPane }
            controller.createTab(opening: selection, autoFocus: autoFocus)
            return .placed(paneID: controller.activePaneID)
        case .externalApp:
            return .failed
        default:
            return controller.placeInWorkspace(
                selection, autoFocus: autoFocus, disposition: disposition,
                sourcePaneID: sourcePaneID, availableSize: availableSize
            ).map { .placed(paneID: $0) } ?? .failed
        }
    }

    /// Single Mac Catalyst execution path for `ExtensionNavigationTarget` (shared by
    /// `WorkspaceSplitView` pane boxes and `WorkspaceViews` scene router).
    @discardableResult
    static func openPluginTarget(
        _ target: ExtensionNavigationTarget,
        disposition: Disposition?,
        revealIfOpen: Bool,
        surface: NavigationSurface = .note,
        sourcePaneID: UUID?,
        controller: WorkspaceLayoutController,
        availableSize: CGSize?,
        openExternalURL: (URL) -> Void,
        openInNewWindow: ((WorkspaceSidebarSelection, Bool) -> Void)? = nil
    ) -> NavigationPlacement {
        let selection = WorkspaceSidebarSelection.pluginPane(target.descriptor)
        let modifiers = disposition == nil ? MacKeyModifiers.consumeCurrent() : []
        if revealIfOpen, disposition == nil, modifiers.isEmpty, controller.revealSelectionIfOpen(selection) {
            return .placed(paneID: controller.activePaneID)
        }
        let resolvedDisposition = pluginDisposition(
            for: target,
            requested: disposition,
            surface: surface,
            modifiers: modifiers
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
        openLinkInSplit: @escaping (Target, Disposition) -> Void
    ) -> [UIMenuElement] {
        openDispositionContextActions(
            dispositions: [.splitRight, .splitDown, .newTab, .newWindow],
            surface: .note,
            capabilities: .allPaneTargets()
        ) { disposition in
            openLinkInSplit(target, disposition)
        }
    }
}

extension EnvironmentValues {
    @Entry var workspaceOpenLinkInSplit: ((_ target: String, _ disposition: Disposition) -> Void)? = nil
    @Entry var workspaceOpenResolvedNote: ((WorkspaceResolvedNoteTarget, Disposition) -> Void)? = nil
    @Entry var workspaceOpenWebLink: ((_ url: URL, _ disposition: Disposition) -> Void)? = nil
    @Entry var workspaceOpenInNewWindow: ((_ selection: WorkspaceSidebarSelection) -> Void)? = nil
}
#endif
