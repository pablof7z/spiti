import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Shared visual constants exposed by Spiti+ to compiled UI plugins.
public enum SpitiPluginTheme {
    #if canImport(UIKit)
    /// Single source of truth for Spiti+'s Hearth Terracotta brand accent, harmonized with
    /// the Twin Hearth app icon and tuned for >= 4.5:1 WCAG AA contrast with white foreground
    /// text across Light, Dark, and High Contrast appearances.
    /// Reserve for deliberate primary actions (e.g. Save, Retry, prominent CTAs) and prose links —
    /// never for passive chrome, icons, labels, dropdowns, switches, or toolbar filter buttons.
    /// Global `AccentColor` stays neutral monochrome so native UIKit/SwiftUI controls never leak color.
    public static var primaryActionUIColor: UIColor {
        UIColor { traits in
            let highContrast = traits.accessibilityContrast == .high
            switch (traits.userInterfaceStyle == .dark, highContrast) {
            case (false, false):
                return UIColor(red: 0.659, green: 0.286, blue: 0.114, alpha: 1.0) // #A8491D (5.78:1 white-on-fill)
            case (false, true):
                return UIColor(red: 0.549, green: 0.231, blue: 0.078, alpha: 1.0) // #8C3B14 (7.63:1 white-on-fill)
            case (true, false):
                return UIColor(red: 0.737, green: 0.337, blue: 0.149, alpha: 1.0) // #BC5626 (4.67:1 white-on-fill)
            case (true, true):
                return UIColor(red: 0.620, green: 0.267, blue: 0.102, alpha: 1.0) // #9E441A (6.37:1 white-on-fill)
            }
        }
    }

    /// Hearth Terracotta primary action tint matching Spiti+'s `Color.spitiAccent`.
    public static var primaryActionTint: Color {
        Color(uiColor: primaryActionUIColor)
    }
    #else
    /// Hearth Terracotta primary action tint matching Spiti+'s `Color.spitiAccent`.
    public static let primaryActionTint = Color(red: 0.659, green: 0.286, blue: 0.114)
    #endif
}

/// Visual tone for virtual node badges or mention status dots.
public enum PluginStatusTone: String, Hashable, Sendable, Codable {
    case neutral
    case active
    case warning
    case error
}

/// Materialized mount point owned by `NamespaceRouter`.
public struct PluginMountPoint: Identifiable, Hashable, Sendable {
    public var id: String { "\(mountID):\(logicalPath)" }
    public let mountID: String
    public let logicalPath: String
    public let parentLogicalPath: String
    public let title: String
    public let pluginID: String
    public let available: Bool

    public init(
        mountID: String,
        logicalPath: String,
        parentLogicalPath: String,
        title: String,
        pluginID: String,
        available: Bool
    ) {
        self.mountID = mountID
        self.logicalPath = logicalPath
        self.parentLogicalPath = parentLogicalPath
        self.title = title
        self.pluginID = pluginID
        self.available = available
    }
}

public struct PluginVirtualNode: Identifiable, Hashable, Sendable {
    public var id: String { logicalPath }
    public let logicalPath: String
    public let relPath: String
    public let title: String
    public let resourceKind: String
    public let isContainer: Bool
    public let icon: String?
    public let badgeText: String?
    public let statusTone: PluginStatusTone?

    public init(
        logicalPath: String,
        relPath: String,
        title: String,
        resourceKind: String,
        isContainer: Bool,
        icon: String? = nil,
        badgeText: String? = nil,
        statusTone: PluginStatusTone? = nil
    ) {
        self.logicalPath = logicalPath
        self.relPath = relPath
        self.title = title
        self.resourceKind = resourceKind
        self.isContainer = isContainer
        self.icon = icon
        self.badgeText = badgeText
        self.statusTone = statusTone
    }
}

public struct PluginVirtualPage: Hashable, Sendable {
    public let nodes: [PluginVirtualNode]
    public let nextCursor: String?

    public init(nodes: [PluginVirtualNode], nextCursor: String? = nil) {
        self.nodes = nodes
        self.nextCursor = nextCursor
    }
}

public struct PluginArtifactPayload: Hashable, Sendable {
    public let resourceKind: String
    public let contentType: String
    public let bytes: Data
    public let cursor: String?
    public let readable: Bool
    public let streamable: Bool
    public let writable: Bool

    public init(
        resourceKind: String,
        contentType: String,
        bytes: Data,
        cursor: String? = nil,
        readable: Bool = true,
        streamable: Bool = false,
        writable: Bool = false
    ) {
        self.resourceKind = resourceKind
        self.contentType = contentType
        self.bytes = bytes
        self.cursor = cursor
        self.readable = readable
        self.streamable = streamable
        self.writable = writable
    }
}

public struct PluginActionResult: Hashable, Sendable {
    public let ok: Bool
    public let message: String?
    public let updatedPayload: PluginArtifactPayload?

    public init(ok: Bool, message: String? = nil, updatedPayload: PluginArtifactPayload? = nil) {
        self.ok = ok
        self.message = message
        self.updatedPayload = updatedPayload
    }
}

public struct PluginProviderDelta: Hashable, Sendable {
    public let cursor: String
    public let payload: PluginArtifactPayload?

    public init(cursor: String, payload: PluginArtifactPayload? = nil) {
        self.cursor = cursor
        self.payload = payload
    }
}

public enum MentionSection: String, Hashable, Sendable, CaseIterable {
    case activeEphemeral
    case permanent
    case people

    public var title: String {
        switch self {
        case .activeEphemeral: return "Active Agents"
        case .permanent: return "Permanent Agents"
        case .people: return "People"
        }
    }
}

/// Entity contributed by an enabled plugin to `@`-mention autocomplete without touching `.household.json`.
public struct MentionEntity: Identifiable, Hashable, Sendable {
    public var id: String { "\(pluginID):\(entityID)" }
    public let pluginID: String
    public let entityID: String
    public let handle: String
    public let displayName: String
    public let section: MentionSection
    public let statusText: String?
    public let statusTone: PluginStatusTone?

    public var referenceURI: String {
        "spiti-entity:\(pluginID):\(entityID)"
    }

    public init(
        pluginID: String,
        entityID: String,
        handle: String,
        displayName: String,
        section: MentionSection,
        statusText: String? = nil,
        statusTone: PluginStatusTone? = nil
    ) {
        self.pluginID = pluginID
        self.entityID = entityID
        self.handle = handle
        self.displayName = displayName
        self.section = section
        self.statusText = statusText
        self.statusTone = statusTone
    }
}

/// Synced mount binding owned by `.settings.json` (`plugins.mounts`).
public struct PluginMountBinding: Identifiable, Hashable, Sendable {
    public let id: String
    public let pluginID: String
    public let mountPath: String?
    public let pattern: String?
    public let optionsJSON: String

    public init(
        id: String,
        pluginID: String,
        mountPath: String?,
        pattern: String? = nil,
        optionsJSON: String = "{}"
    ) {
        self.id = id
        self.pluginID = pluginID
        self.mountPath = mountPath
        self.pattern = pattern
        self.optionsJSON = optionsJSON
    }
}

/// Pure launcher prompt returned by a plugin command that requires a target path/input.
public struct PluginLauncherPrompt: Equatable, Sendable {
    public let scopePath: String?
    public let query: String
    public let selectQuery: Bool
    public let verb: String

    public init(
        scopePath: String?,
        query: String,
        selectQuery: Bool = true,
        verb: String
    ) {
        self.scopePath = scopePath
        self.query = query
        self.selectQuery = selectQuery
        self.verb = verb
    }
}

/// Pure outcome returned by `PluginLauncherCommand.perform`.
public enum PluginCommandOutcome: Equatable, Sendable {
    case handled
    case promptLauncher(PluginLauncherPrompt)
}

/// Command contributed by an enabled plugin to the unified `⌘P` launcher.
public struct PluginLauncherCommand: Identifiable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let systemImage: String
    public let acceptsPathInput: Bool
    public let perform: @MainActor (_ input: String?) -> PluginCommandOutcome

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        systemImage: String,
        acceptsPathInput: Bool = false,
        perform: @escaping @MainActor (_ input: String?) -> PluginCommandOutcome
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.acceptsPathInput = acceptsPathInput
        self.perform = perform
    }
}

/// Native inspector tab rendered inside NavigationSplitView's `.inspector(isPresented:)`.
public struct PluginInspectorTab: Identifiable {
    public let id: String
    public let title: String
    public let systemImage: String
    public let content: AnyView

    public init(id: String, title: String, systemImage: String, content: AnyView) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.content = content
    }
}

/// Overflow menu action contributed by an enabled plugin into the host path `...` menu.
public struct PluginPathOverflowAction: Identifiable {
    public let id: String
    public let title: String
    public let systemImage: String
    public let isSelected: Bool
    public let perform: @MainActor () -> Void

    public init(
        id: String,
        title: String,
        systemImage: String,
        isSelected: Bool = false,
        perform: @escaping @MainActor () -> Void
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.perform = perform
    }
}

/// Settings section contributed by an enabled plugin into the unified Path Property Sheet.
public struct PluginPathSettingsSection: Identifiable {
    public let id: String
    public let title: String
    public let systemImage: String
    public let badgeText: String?
    public let content: AnyView

    public init(
        id: String,
        title: String,
        systemImage: String,
        badgeText: String? = nil,
        content: AnyView
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.badgeText = badgeText
        self.content = content
    }
}

/// Stable group member identity exposed to plugins for assignment & roster integration.
public struct PluginGroupMember: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let detail: String?
    public let active: Bool
    public let hidden: Bool

    public init(
        id: String,
        name: String,
        detail: String? = nil,
        active: Bool = true,
        hidden: Bool = false
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.active = active
        self.hidden = hidden
    }
}

/// Top-level App Settings entry contributed by a compiled plugin (e.g. Settings → Mosaico).
public struct PluginAppSettingsEntry: Identifiable {
    public let id: String
    public let title: String
    public let systemImage: String
    public let badgeTint: Color
    public let content: AnyView

    public init(
        id: String,
        title: String,
        systemImage: String,
        badgeTint: Color = .secondary,
        content: AnyView
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.badgeTint = badgeTint
        self.content = content
    }
}

/// Generic host capabilities exposed to compiled UI plugins (zero plugin-specific methods).
@MainActor
public protocol PluginHostContext: AnyObject {
    var selectedLogicalPath: String? { get }
    var groupMembers: [PluginGroupMember] { get }
    func isPluginEnabled(_ pluginID: String) -> Bool
    func setPluginEnabled(_ pluginID: String, enabled: Bool) throws
    func setPluginLocalConfig(pluginID: String, configJSON: String) throws
    func queryPlugin(pluginID: String, queryID: String, paramsJSON: String) async throws -> Data
    func pathExists(_ logicalPath: String) -> Bool
    func mountPoints(for pluginID: String) -> [PluginMountPoint]
    func mountBindings(for pluginID: String) -> [PluginMountBinding]
    func upsertMount(_ binding: PluginMountBinding) throws
    func removeMount(id: String) throws
    func upsertGroupMember(stableKey: String, name: String, detail: String?) throws -> PluginGroupMember
    func removeGroupMember(id: String) throws
    func presentSheet(_ view: AnyView)
    func dismissSheet()
    func noteProperties(for logicalPath: String) -> [String: String]
    func listVirtualChildren(at logicalPath: String, cursor: String?, limit: UInt32) async throws -> PluginVirtualPage
    func readVirtualResource(at logicalPath: String) async throws -> PluginArtifactPayload
    func invokeVirtualAction(at logicalPath: String, actionID: String, payloadJSON: String) async throws -> PluginActionResult
    func pollVirtualDelta(at logicalPath: String, sinceCursor: String?, timeoutMs: UInt32) async throws -> PluginProviderDelta?
    func openPath(_ logicalPath: String)
}

public extension PluginHostContext {
    var selectedLogicalPath: String? { nil }
    var groupMembers: [PluginGroupMember] { [] }
    func isPluginEnabled(_ pluginID: String) -> Bool { false }
    func setPluginEnabled(_ pluginID: String, enabled: Bool) throws {}
    func setPluginLocalConfig(pluginID: String, configJSON: String) throws {}
    func queryPlugin(pluginID: String, queryID: String, paramsJSON: String) async throws -> Data {
        Data()
    }
    func pathExists(_ logicalPath: String) -> Bool { false }
    func mountBindings(for pluginID: String) -> [PluginMountBinding] { [] }
    func upsertMount(_ binding: PluginMountBinding) throws {}
    func removeMount(id: String) throws {}
    func upsertGroupMember(stableKey: String, name: String, detail: String?) throws -> PluginGroupMember {
        PluginGroupMember(id: stableKey, name: name, detail: detail)
    }
    func removeGroupMember(id: String) throws {}
    func presentSheet(_ view: AnyView) {}
    func dismissSheet() {}
}

/// Root UI protocol implemented by every compiled Swift plugin package.
@MainActor
public protocol SpitiUIPlugin: AnyObject {
    var pluginID: String { get }
    var displayName: String { get }
    var registeredFenceLanguages: Set<String> { get }

    func onHostAttached(context: any PluginHostContext)

    func appSettingsEntry(context: any PluginHostContext) -> PluginAppSettingsEntry?

    func makeResourceView(
        for resourceKind: String,
        logicalPath: String,
        context: any PluginHostContext
    ) -> AnyView?

    func makeFencedBlockView(
        language: String,
        source: String,
        noteLogicalPath: String,
        context: any PluginHostContext
    ) -> AnyView?

    func makeMountEditorView(
        binding: PluginMountBinding?,
        suggestedMountPath: String?,
        context: any PluginHostContext,
        onSave: @escaping @MainActor (PluginMountBinding) throws -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) -> AnyView?

    func inspectorTab(
        for logicalPath: String,
        context: any PluginHostContext
    ) -> PluginInspectorTab?

    func mentionEntities(query: String, context: any PluginHostContext) -> [MentionEntity]

    func launcherCommands(context: any PluginHostContext) -> [PluginLauncherCommand]

    func pathOverflowActions(
        for resourceKind: String,
        logicalPath: String,
        context: any PluginHostContext
    ) -> [PluginPathOverflowAction]

    func pathSettingsSections(
        for resourceKind: String,
        logicalPath: String,
        context: any PluginHostContext
    ) -> [PluginPathSettingsSection]
}

public extension SpitiUIPlugin {
    var displayName: String { pluginID.capitalized }
    var registeredFenceLanguages: Set<String> { [] }

    func onHostAttached(context: any PluginHostContext) {}

    func appSettingsEntry(context: any PluginHostContext) -> PluginAppSettingsEntry? { nil }

    func makeResourceView(
        for resourceKind: String,
        logicalPath: String,
        context: any PluginHostContext
    ) -> AnyView? { nil }

    func makeFencedBlockView(
        language: String,
        source: String,
        noteLogicalPath: String,
        context: any PluginHostContext
    ) -> AnyView? { nil }

    func makeMountEditorView(
        binding: PluginMountBinding?,
        suggestedMountPath: String?,
        context: any PluginHostContext,
        onSave: @escaping @MainActor (PluginMountBinding) throws -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) -> AnyView? { nil }

    func inspectorTab(
        for logicalPath: String,
        context: any PluginHostContext
    ) -> PluginInspectorTab? { nil }

    func mentionEntities(query: String, context: any PluginHostContext) -> [MentionEntity] { [] }

    func launcherCommands(context: any PluginHostContext) -> [PluginLauncherCommand] { [] }

    func pathOverflowActions(
        for resourceKind: String,
        logicalPath: String,
        context: any PluginHostContext
    ) -> [PluginPathOverflowAction] { [] }

    func pathSettingsSections(
        for resourceKind: String,
        logicalPath: String,
        context: any PluginHostContext
    ) -> [PluginPathSettingsSection] { [] }
}
