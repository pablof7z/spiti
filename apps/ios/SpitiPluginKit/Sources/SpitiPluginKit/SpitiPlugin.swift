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
    public let sourceToken: String?

    public init(
        id: String,
        pluginID: String,
        mountPath: String?,
        pattern: String? = nil,
        optionsJSON: String = "{}",
        sourceToken: String? = nil
    ) {
        self.id = id
        self.pluginID = pluginID
        self.mountPath = mountPath
        self.pattern = pattern
        self.optionsJSON = optionsJSON
        self.sourceToken = sourceToken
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

/// Stable CRDT text anchor (point or range) into a note's Markdown content.
public struct PluginTextAnchor: Hashable, Codable, Sendable {
    public let startCursor: Data
    public let endCursor: Data
    public let exact: String
    public let prefix: String
    public let suffix: String
    public let hintUTF16Start: UInt32

    public init(
        startCursor: Data,
        endCursor: Data,
        exact: String,
        prefix: String,
        suffix: String,
        hintUTF16Start: UInt32
    ) {
        self.startCursor = startCursor
        self.endCursor = endCursor
        self.exact = exact
        self.prefix = prefix
        self.suffix = suffix
        self.hintUTF16Start = hintUTF16Start
    }
}

public enum PluginResolvedAnchorStatus: String, Hashable, Codable, Sendable {
    case resolved
    case fallback
    case orphaned
}

public struct PluginResolvedTextAnchor: Hashable, Codable, Sendable {
    public let status: PluginResolvedAnchorStatus
    public let utf16Start: UInt32?
    public let utf16End: UInt32?
    public let exact: String

    public init(
        status: PluginResolvedAnchorStatus,
        utf16Start: UInt32?,
        utf16End: UInt32?,
        exact: String
    ) {
        self.status = status
        self.utf16Start = utf16Start
        self.utf16End = utf16End
        self.exact = exact
    }
}

public struct PluginNoteEntry: Hashable, Codable, Sendable {
    public let key: String
    public let valueJSON: String

    public init(key: String, valueJSON: String) {
        self.key = key
        self.valueJSON = valueJSON
    }
}

public struct PluginNoteActionResult: Hashable, Codable, Sendable {
    public let ok: Bool
    public let payloadJSON: String

    public init(ok: Bool, payloadJSON: String) {
        self.ok = ok
        self.payloadJSON = payloadJSON
    }
}

/// Visual style for a non-destructive inline editor decoration painted by
/// `SegmentedPillLayoutManager` without mutating `NSTextStorage` or triggering relayout.
public enum PluginEditorDecorationStyle: Equatable, Sendable {
    case highlight(Color)
    case caretMarker(Color)
}

public struct PluginEditorDecoration: Identifiable, Equatable, Sendable {
    public let id: String
    public let pluginID: String
    public let utf16SourceRange: Range<Int>
    public let style: PluginEditorDecorationStyle
    public let accessibilityLabel: String
    public let showsPreview: Bool

    public init(
        id: String,
        pluginID: String,
        utf16SourceRange: Range<Int>,
        style: PluginEditorDecorationStyle,
        accessibilityLabel: String,
        showsPreview: Bool = true
    ) {
        self.id = id
        self.pluginID = pluginID
        self.utf16SourceRange = utf16SourceRange
        self.style = style
        self.accessibilityLabel = accessibilityLabel
        self.showsPreview = showsPreview
    }
}

/// Snapshot of the focused editor's current selection or collapsed caret insertion point.
public struct PluginEditorSelection: Equatable, Sendable {
    public let logicalPath: String
    public let utf16SourceRange: Range<Int>
    public let selectedText: String

    public var isCollapsed: Bool { utf16SourceRange.isEmpty }

    public init(logicalPath: String, utf16SourceRange: Range<Int>, selectedText: String) {
        self.logicalPath = logicalPath
        self.utf16SourceRange = utf16SourceRange
        self.selectedText = selectedText
    }
}

public enum PluginComputedPropertyKind: String, Hashable, Codable, Sendable {
    case boolean
    case text
}

public struct PluginComputedPropertyDescriptor: Identifiable, Hashable, Codable, Sendable {
    public var id: String { key }
    public let key: String
    public let label: String
    public let kind: PluginComputedPropertyKind

    public init(key: String, label: String, kind: PluginComputedPropertyKind) {
        self.key = key
        self.label = label
        self.kind = kind
    }
}

public struct PluginNoteMetadataField: Hashable, Codable, Sendable {
    public let key: String
    public let label: String
    public let value: String

    public init(key: String, label: String, value: String) {
        self.key = key
        self.label = label
        self.value = value
    }
}

/// Host-scoped write sink bound to one plugin ID so a plugin can only update its own metadata slice.
public struct PluginMetadataSink: @unchecked Sendable {
    private let replaceHandler: @MainActor ([String: [PluginNoteMetadataField]]) -> Void

    public init(replaceHandler: @escaping @MainActor ([String: [PluginNoteMetadataField]]) -> Void) {
        self.replaceHandler = replaceHandler
    }

    @MainActor
    public func replaceMetadata(byLogicalPath: [String: [PluginNoteMetadataField]]) {
        replaceHandler(byLogicalPath)
    }
}

/// Contextual action contributed by a plugin to the native editor selection menu.
public struct PluginEditorSelectionAction: Identifiable {
    public let id: String
    public let title: String
    public let systemImage: String
    public let perform: @MainActor () -> Void

    public init(
        id: String,
        title: String,
        systemImage: String,
        perform: @escaping @MainActor () -> Void
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.perform = perform
    }
}

/// Canonical resource kind constants used across host and compiled UI plugins.
public enum PluginResourceKind {
    public static let note = "note"
}

/// Plugin-scoped identifier pairing a plugin ID with a plugin-local item ID.
public struct PluginScopedID: Hashable, Sendable {
    public let pluginID: String
    public let id: String

    public init(pluginID: String, id: String) {
        self.pluginID = pluginID
        self.id = id
    }
}

/// Anchored ephemeral overlay requested by a plugin inside an active note editor (e.g. new-comment composer).
public struct PluginEditorOverlay: Identifiable, Equatable, Sendable {
    public let id: String
    public let pluginID: String
    public let logicalPath: String
    public let anchorRange: Range<Int>

    public var scopedID: PluginScopedID {
        PluginScopedID(pluginID: pluginID, id: id)
    }

    public init(
        id: String,
        pluginID: String,
        logicalPath: String,
        anchorRange: Range<Int>
    ) {
        self.id = id
        self.pluginID = pluginID
        self.logicalPath = logicalPath
        self.anchorRange = anchorRange
    }
}

/// Focused sub-protocol for per-note plugin CRDT storage and Loro `TextAnchor`s.
@MainActor
public protocol PluginNoteDataHost: AnyObject {
    var dataRevision: Int { get }
    var documentRevision: Int { get }
    func readEntries(for logicalPath: String, pluginID: String) throws -> [PluginNoteEntry]
    func upsertEntry(for logicalPath: String, pluginID: String, key: String, valueJSON: String) throws
    func deleteEntry(for logicalPath: String, pluginID: String, key: String) throws -> Bool
    func createTextAnchor(for logicalPath: String, utf16Start: UInt32, utf16End: UInt32) throws -> PluginTextAnchor
    func resolveTextAnchors(for logicalPath: String, anchors: [PluginTextAnchor]) throws -> [PluginResolvedTextAnchor]
    func invokeNoteAction(
        for logicalPath: String,
        pluginID: String,
        actionID: String,
        payloadJSON: String,
        author: String,
        role: String
    ) async throws -> PluginNoteActionResult
}

/// Focused sub-protocol for window-scoped editor selection, decorations, and anchored overlays.
@MainActor
public protocol PluginEditorHost: AnyObject {
    var currentSelection: PluginEditorSelection? { get }
    var currentUserName: String { get }
    func scrollToSourceRange(logicalPath: String, range: Range<Int>, pulseHighlight: Bool)
    func invalidateDecorations(for logicalPath: String)
    func presentEditorOverlay(_ overlay: PluginEditorOverlay)
    func focusEditorDecoration(_ key: PluginScopedID, logicalPath: String)
}

/// No-op default implementations so test doubles and non-editor hosts stay lightweight.
@MainActor
public final class NoopPluginNoteDataHost: PluginNoteDataHost {
    public var dataRevision: Int { 0 }
    public var documentRevision: Int { 0 }
    public init() {}
    public func readEntries(for logicalPath: String, pluginID: String) throws -> [PluginNoteEntry] { [] }
    public func upsertEntry(for logicalPath: String, pluginID: String, key: String, valueJSON: String) throws {}
    public func deleteEntry(for logicalPath: String, pluginID: String, key: String) throws -> Bool { false }
    public func createTextAnchor(for logicalPath: String, utf16Start: UInt32, utf16End: UInt32) throws -> PluginTextAnchor {
        PluginTextAnchor(startCursor: Data(), endCursor: Data(), exact: "", prefix: "", suffix: "", hintUTF16Start: utf16Start)
    }
    public func resolveTextAnchors(for logicalPath: String, anchors: [PluginTextAnchor]) throws -> [PluginResolvedTextAnchor] { [] }
    public func invokeNoteAction(
        for logicalPath: String,
        pluginID: String,
        actionID: String,
        payloadJSON: String,
        author: String,
        role: String
    ) async throws -> PluginNoteActionResult {
        PluginNoteActionResult(ok: false, payloadJSON: "{}")
    }
}

@MainActor
public final class NoopPluginEditorHost: PluginEditorHost {
    public var currentSelection: PluginEditorSelection? { nil }
    public var currentUserName: String { "User" }
    public init() {}
    public func scrollToSourceRange(logicalPath: String, range: Range<Int>, pulseHighlight: Bool) {}
    public func invalidateDecorations(for logicalPath: String) {}
    public func presentEditorOverlay(_ overlay: PluginEditorOverlay) {}
    public func focusEditorDecoration(_ key: PluginScopedID, logicalPath: String) {}
}

/// Generic host capabilities exposed to compiled UI plugins (zero plugin-specific methods).
@MainActor
public protocol PluginHostContext: AnyObject {
    var activeGroupID: String? { get }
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
    func canonicalMountPath(_ path: String, relativeTo: String?) throws -> String
    func saveMountOptions(expectedGroupID: String, pluginID: String, original: PluginMountBinding?, path: String?, editsJSON: String) async throws -> PluginMountBinding
    func removeMount(id: String) throws
    func upsertGroupMember(stableKey: String, name: String, detail: String?) throws -> PluginGroupMember
    func removeGroupMember(id: String) throws
    func presentSheet(_ view: AnyView)
    func dismissSheet()
    func noteProperties(for logicalPath: String) -> [String: String]
    func noteBody(for logicalPath: String) -> String?
    func noteBindings(propertyKey: String) -> [(logicalPath: String, value: String)]
    func listVirtualChildren(at logicalPath: String, cursor: String?, limit: UInt32) async throws -> PluginVirtualPage
    func readVirtualResource(at logicalPath: String) async throws -> PluginArtifactPayload
    func invokeVirtualAction(at logicalPath: String, actionID: String, payloadJSON: String) async throws -> PluginActionResult
    func pollVirtualDelta(at logicalPath: String, sinceCursor: String?, timeoutMs: UInt32) async throws -> PluginProviderDelta?
    func openPath(_ logicalPath: String)
    func openPluginPane(_ descriptor: PluginPaneDescriptor, disposition: PluginPaneOpenDisposition)
    func updatePluginPane(paneID: UUID, title: String?, payloadJSON: String?)
    var noteData: any PluginNoteDataHost { get }
    var editor: any PluginEditorHost { get }
    var localStore: SpitiLocalStore { get }
}

public extension PluginHostContext {
    var activeGroupID: String? { nil }
    var selectedLogicalPath: String? { nil }
    var groupMembers: [PluginGroupMember] { [] }
    var noteData: any PluginNoteDataHost { NoopPluginNoteDataHost() }
    var editor: any PluginEditorHost { NoopPluginEditorHost() }
    var localStore: SpitiLocalStore { .shared }
    func isPluginEnabled(_ pluginID: String) -> Bool { false }
    func setPluginEnabled(_ pluginID: String, enabled: Bool) throws {}
    func setPluginLocalConfig(pluginID: String, configJSON: String) throws {}
    func queryPlugin(pluginID: String, queryID: String, paramsJSON: String) async throws -> Data {
        Data()
    }
    func pathExists(_ logicalPath: String) -> Bool { false }
    func mountBindings(for pluginID: String) -> [PluginMountBinding] { [] }
    func upsertMount(_ binding: PluginMountBinding) throws {}
    func canonicalMountPath(_ path: String) throws -> String { try canonicalMountPath(path, relativeTo: nil) }
    func canonicalMountPath(_ path: String, relativeTo: String?) throws -> String {
        throw CocoaError(.featureUnsupported)
    }
    func saveMountOptions(expectedGroupID: String, pluginID: String, original: PluginMountBinding?, path: String?, editsJSON: String) async throws -> PluginMountBinding {
        throw CocoaError(.featureUnsupported)
    }
    func removeMount(id: String) throws {}
    func upsertGroupMember(stableKey: String, name: String, detail: String?) throws -> PluginGroupMember {
        PluginGroupMember(id: stableKey, name: name, detail: detail)
    }
    func removeGroupMember(id: String) throws {}
    func presentSheet(_ view: AnyView) {}
    func dismissSheet() {}
    func noteBody(for logicalPath: String) -> String? { nil }
    func noteBindings(propertyKey: String) -> [(logicalPath: String, value: String)] { [] }
    func openPluginPane(_ descriptor: PluginPaneDescriptor, disposition: PluginPaneOpenDisposition) {}
    func updatePluginPane(paneID: UUID, title: String?, payloadJSON: String?) {}
}

/// Root UI protocol implemented by every compiled Swift plugin package.
///
/// Plugins conform to `SpitiUIPlugin` for identity, host attachment, and per-group
/// Settings, and opt into additional host surfaces by conforming to the capability
/// protocols below.
///
/// **Main-actor non-blocking contract:** Synchronous contribution hooks
/// (`editorDecorations`, `mentionEntities`, `launcherCommands`, `inspectorTab`,
/// `pathOverflowActions`, `pathSettingsSections`) execute on `@MainActor` and may be
/// called on typing or navigation hot paths. Implementations MUST stay bounded to
/// fast in-memory lookups — never perform blocking I/O, synchronous Rust FFI, or
/// heavy JSON decoding on `@MainActor`. Load/decode asynchronously off `@MainActor`,
/// discard stale results if path/group/revision changed, and publish/invalidate on
/// `@MainActor` once ready.
@MainActor
public protocol SpitiUIPlugin: AnyObject {
    var pluginID: String { get }
    var displayName: String { get }

    func onHostAttached(context: any PluginHostContext)
    func appSettingsEntry(context: any PluginHostContext) -> PluginAppSettingsEntry?
}

public extension SpitiUIPlugin {
    var displayName: String { pluginID.capitalized }

    func onHostAttached(context: any PluginHostContext) {}

    func appSettingsEntry(context: any PluginHostContext) -> PluginAppSettingsEntry? {
        PluginAppSettingsEntry(
            id: pluginID,
            title: displayName,
            systemImage: "puzzlepiece.extension",
            content: AnyView(
                PluginDefaultSettingsView(
                    pluginID: pluginID,
                    displayName: displayName,
                    context: context
                )
            )
        )
    }
}

/// Opt-in capability for rendering virtual resources owned by a plugin.
@MainActor
public protocol PluginResourceProviding: SpitiUIPlugin {
    func makeResourceView(
        for resourceKind: String,
        logicalPath: String,
        context: any PluginHostContext
    ) -> AnyView?
}

/// Opt-in capability for supplying a custom mount editor sheet for a plugin's mounts.
@MainActor
public protocol PluginMountEditorProviding: SpitiUIPlugin {
    func makeMountEditorView(
        binding: PluginMountBinding?,
        suggestedMountPath: String?,
        context: any PluginHostContext,
        onSave: @escaping @MainActor (PluginMountBinding) throws -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) -> AnyView?
}

/// Opt-in capability for registering and rendering fenced code blocks in notes.
@MainActor
public protocol PluginFencedBlockProviding: SpitiUIPlugin {
    var registeredFenceLanguages: Set<String> { get }

    func makeFencedBlockView(
        language: String,
        source: String,
        noteLogicalPath: String,
        context: any PluginHostContext
    ) -> AnyView?
}

/// Opt-in capability for contributing a tab to the native path Inspector.
@MainActor
public protocol PluginInspectorTabProviding: SpitiUIPlugin {
    func inspectorTab(
        for logicalPath: String,
        context: any PluginHostContext
    ) -> PluginInspectorTab?
}

/// Opt-in capability for contributing `@`-mention autocomplete entities.
@MainActor
public protocol PluginMentionProviding: SpitiUIPlugin {
    func mentionEntities(query: String, context: any PluginHostContext) -> [MentionEntity]
}

/// Opt-in capability for contributing commands to the unified `⌘P` launcher.
@MainActor
public protocol PluginLauncherCommandProviding: SpitiUIPlugin {
    func launcherCommands(context: any PluginHostContext) -> [PluginLauncherCommand]
}

/// Opt-in capability for contributing actions to the host path `...` overflow menu.
@MainActor
public protocol PluginPathOverflowActionProviding: SpitiUIPlugin {
    func pathOverflowActions(
        for resourceKind: String,
        logicalPath: String,
        context: any PluginHostContext
    ) -> [PluginPathOverflowAction]
}

/// Opt-in capability for contributing sections to the unified Path Property Sheet.
@MainActor
public protocol PluginPathSettingsSectionProviding: SpitiUIPlugin {
    func pathSettingsSections(
        for resourceKind: String,
        logicalPath: String,
        context: any PluginHostContext
    ) -> [PluginPathSettingsSection]
}

/// Opt-in capability for painting non-destructive inline editor decorations,
/// handling decoration taps, and rendering margin annotation cards.
@MainActor
public protocol PluginEditorDecorationProviding: SpitiUIPlugin {
    func editorDecorations(
        for logicalPath: String,
        context: any PluginHostContext
    ) -> [PluginEditorDecoration]

    func onEditorDecorationTapped(
        decorationID: String,
        logicalPath: String,
        context: any PluginHostContext
    )

    func editorAnnotationCard(
        for decorationID: String,
        logicalPath: String,
        isFocused: Bool,
        context: any PluginHostContext,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView?
}

public extension PluginEditorDecorationProviding {
    func onEditorDecorationTapped(
        decorationID: String,
        logicalPath: String,
        context: any PluginHostContext
    ) {}

    func editorAnnotationCard(
        for decorationID: String,
        logicalPath: String,
        isFocused: Bool,
        context: any PluginHostContext,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView? { nil }
}

/// Opt-in capability for rendering anchored editor overlays (for example, new-comment popovers).
@MainActor
public protocol PluginEditorOverlayProviding: SpitiUIPlugin {
    func editorOverlayView(
        for overlay: PluginEditorOverlay,
        context: any PluginHostContext,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView?
}

/// Opt-in capability for contributing contextual actions to the native editor selection menu.
@MainActor
public protocol PluginEditorSelectionActionProviding: SpitiUIPlugin {
    func editorSelectionActions(
        selection: PluginEditorSelection,
        context: any PluginHostContext
    ) -> [PluginEditorSelectionAction]
}

/// Opt-in capability for declaring read-only plugin-computed note properties and
/// pushing live values through `PluginMetadataSink`.
@MainActor
public protocol PluginComputedPropertyProviding: SpitiUIPlugin {
    var computedPropertyDescriptors: [PluginComputedPropertyDescriptor] { get }

    func onComputedMetadataLifecycleChanged(
        enabled: Bool,
        context: any PluginHostContext,
        sink: PluginMetadataSink
    )
}

/// Serializable descriptor for a plugin-owned workspace pane (tab or split leaf).
public struct PluginPaneDescriptor: Codable, Hashable, Sendable {
    public let pluginID: String
    public let paneKind: String
    public let payloadJSON: String
    public let title: String
    public let systemImage: String

    public init(
        pluginID: String,
        paneKind: String,
        payloadJSON: String = "{}",
        title: String,
        systemImage: String = "puzzlepiece.extension"
    ) {
        self.pluginID = pluginID
        self.paneKind = paneKind
        self.payloadJSON = payloadJSON
        self.title = title
        self.systemImage = systemImage
    }
}

/// How a plugin requests a new pane to be opened in the workspace layout.
public enum PluginPaneOpenDisposition: String, Hashable, Sendable {
    case newTab
    case splitRight
    case splitBelow
    case currentPane
}

/// Opt-in capability for plugins that contribute first-class workspace panes (tabs & splits).
@MainActor
public protocol PluginPaneProviding: SpitiUIPlugin {
    func makePaneView(
        paneID: UUID,
        descriptor: PluginPaneDescriptor,
        isActive: Bool,
        context: any PluginHostContext
    ) -> AnyView?

    func makePaneToolbar(
        paneID: UUID,
        descriptor: PluginPaneDescriptor,
        maxWidth: CGFloat,
        context: any PluginHostContext
    ) -> AnyView?

    func duplicateDescriptorForSplit(
        sourcePaneID: UUID,
        descriptor: PluginPaneDescriptor,
        context: any PluginHostContext
    ) -> PluginPaneDescriptor?

    func onPanesClosed(_ paneIDs: [UUID])
}

public extension PluginPaneProviding {
    func makePaneToolbar(
        paneID: UUID,
        descriptor: PluginPaneDescriptor,
        maxWidth: CGFloat,
        context: any PluginHostContext
    ) -> AnyView? { nil }

    func duplicateDescriptorForSplit(
        sourcePaneID: UUID,
        descriptor: PluginPaneDescriptor,
        context: any PluginHostContext
    ) -> PluginPaneDescriptor? { nil }

    func onPanesClosed(_ paneIDs: [UUID]) {}
}

/// Default per-group enable/disable Settings form automatically provided to any
/// `SpitiUIPlugin` that does not supply a custom Settings view.
private struct PluginDefaultSettingsView: View {
    let pluginID: String
    let displayName: String
    let context: any PluginHostContext

    @State private var enabledInGroup: Bool
    @State private var errorMessage: String?

    @MainActor
    init(pluginID: String, displayName: String, context: any PluginHostContext) {
        self.pluginID = pluginID
        self.displayName = displayName
        self.context = context
        self._enabledInGroup = State(initialValue: context.isPluginEnabled(pluginID))
    }

    var body: some View {
        Form {
            Section {
                Toggle("Enable \(displayName) in this Group", isOn: $enabledInGroup)
                    .accessibilityIdentifier("\(pluginID)-settings-enable-toggle")
                    .onChange(of: enabledInGroup) { _, next in
                        do {
                            try context.setPluginEnabled(pluginID, enabled: next)
                            errorMessage = nil
                        } catch {
                            errorMessage = error.localizedDescription
                            enabledInGroup = context.isPluginEnabled(pluginID)
                        }
                    }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(displayName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            enabledInGroup = context.isPluginEnabled(pluginID)
        }
    }
}
