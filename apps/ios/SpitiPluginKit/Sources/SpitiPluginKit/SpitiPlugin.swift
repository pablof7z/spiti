import Combine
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

/// Typed parameter slot declared by a composable `PluginLauncherCommand`.
public struct PluginCommandParameter: Identifiable, Equatable, Hashable, Codable, Sendable {
    public enum Kind: String, Equatable, Hashable, Codable, Sendable {
        /// Discrete choice completed live via `PluginLauncherCommandProviding.completeLauncherArgument`.
        case entity
        /// Workspace logical path input (resolved relative to the active scope).
        case path
        /// Free-text inline omnibar prompt (for example `{ask:...}` questions).
        case text
    }

    public let id: String
    public let placeholder: String
    public let kind: Kind

    public init(id: String, placeholder: String, kind: Kind) {
        self.id = id
        self.placeholder = placeholder
        self.kind = kind
    }
}

/// One live completion candidate returned for an `.entity` parameter slot in the omnibar.
public struct PluginCommandCompletion: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let systemImage: String?
    public let badge: String?
    public let section: String?

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        systemImage: String? = nil,
        badge: String? = nil,
        section: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.badge = badge
        self.section = section
    }
}

/// Runtime context and bound arguments passed to `PluginLauncherCommand.perform`.
public struct PluginCommandInvocation: Equatable, Sendable {
    public let logicalPath: String?
    public let selection: PluginEditorSelection?
    public let boundArguments: [String: String]

    public init(
        logicalPath: String? = nil,
        selection: PluginEditorSelection? = nil,
        boundArguments: [String: String] = [:]
    ) {
        self.logicalPath = logicalPath
        self.selection = selection
        self.boundArguments = boundArguments
    }
}

/// Declares which open dispositions a plugin launcher command supports.
public struct PluginDispositionSupport: Equatable, Hashable, Sendable {
    public let defaultDisposition: PluginOpenDisposition
    public let supported: Set<PluginOpenDisposition>

    public init(
        defaultDisposition: PluginOpenDisposition,
        supported: Set<PluginOpenDisposition>
    ) {
        self.defaultDisposition = defaultDisposition
        self.supported = supported.union([defaultDisposition])
    }

    public static func allPaneTargets(
        default defaultDisposition: PluginOpenDisposition = .currentPane
    ) -> PluginDispositionSupport {
        PluginDispositionSupport(
            defaultDisposition: defaultDisposition,
            supported: [.currentPane, .backgroundTab, .newTab, .splitRight, .splitBelow, .newWindow]
        )
    }

    public static let windowOnly = PluginDispositionSupport(
        defaultDisposition: .currentPane,
        supported: [.currentPane, .newWindow]
    )
}

/// Command contributed by an enabled plugin to the unified `⌘P` launcher.
public struct PluginLauncherCommand: Identifiable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let systemImage: String
    /// Natural-language summary template with `{param_id}` slots (e.g. `"Send {action} to {agent}"`).
    public let parameterSummary: String?
    public let parameters: [PluginCommandParameter]
    public let dispositionSupport: PluginDispositionSupport?
    public let perform: @MainActor (_ invocation: PluginCommandInvocation, _ disposition: PluginOpenDisposition?) -> Void

    public var acceptsPathParameter: Bool {
        parameters.contains { $0.kind == .path }
    }

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        systemImage: String,
        parameterSummary: String? = nil,
        parameters: [PluginCommandParameter] = [],
        dispositionSupport: PluginDispositionSupport? = nil,
        perform: @escaping @MainActor (_ invocation: PluginCommandInvocation, _ disposition: PluginOpenDisposition?) -> Void
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.parameterSummary = parameterSummary
        self.parameters = parameters
        self.dispositionSupport = dispositionSupport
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

/// Declarative item contributed by a plugin into the host-owned editor toolbar slot.
public struct PluginEditorToolbarItem: Identifiable {
    public enum Kind {
        case action(@MainActor () -> Void)
        case popover(@MainActor () -> AnyView)
    }

    public let id: String
    public let title: String
    public let systemImage: String
    public let isSelected: Bool
    public let isDisabled: Bool
    public let badgeText: String?
    public let kind: Kind

    public init(
        id: String,
        title: String,
        systemImage: String,
        isSelected: Bool = false,
        isDisabled: Bool = false,
        badgeText: String? = nil,
        kind: Kind
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.isDisabled = isDisabled
        self.badgeText = badgeText
        self.kind = kind
    }
}

/// Pure descriptor for an active plugin editor toolbar mode.
/// The host owns dismissal and notifies the plugin via `onEditorToolbarModeDismissed`.
public struct PluginEditorToolbarDescriptor {
    public let id: PluginScopedID
    public let title: String
    public let items: [PluginEditorToolbarItem]

    public init(
        id: PluginScopedID,
        title: String,
        items: [PluginEditorToolbarItem]
    ) {
        self.id = id
        self.title = title
        self.items = items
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

/// Focused sub-protocol for window-scoped editor selection, decorations, toolbar modes, and anchored overlays.
@MainActor
public protocol PluginEditorHost: AnyObject {
    var currentSelection: PluginEditorSelection? { get }
    var currentUserName: String { get }
    func editorToolbarMode(for logicalPath: String) -> PluginScopedID?
    func scrollToSourceRange(logicalPath: String, range: Range<Int>, pulseHighlight: Bool)
    func invalidateDecorations(for logicalPath: String)
    func presentEditorOverlay(_ overlay: PluginEditorOverlay)
    func focusEditorDecoration(_ key: PluginScopedID, logicalPath: String)
    func setEditorToolbarMode(_ mode: PluginScopedID?, logicalPath: String)
    func invalidateEditorToolbar()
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
    public func editorToolbarMode(for logicalPath: String) -> PluginScopedID? { nil }
    public func scrollToSourceRange(logicalPath: String, range: Range<Int>, pulseHighlight: Bool) {}
    public func invalidateDecorations(for logicalPath: String) {}
    public func presentEditorOverlay(_ overlay: PluginEditorOverlay) {}
    public func focusEditorDecoration(_ key: PluginScopedID, logicalPath: String) {}
    public func setEditorToolbarMode(_ mode: PluginScopedID?, logicalPath: String) {}
    public func invalidateEditorToolbar() {}
}

/// Unified open disposition for plugin navigation (`openPath`, `openPluginTarget`).
public enum PluginOpenDisposition: String, Hashable, Sendable {
    case currentPane
    case splitRight
    case splitBelow
    case newTab
    case backgroundTab
    case newWindow
}

/// Declarative plugin pane navigation target pairing a serializable pane descriptor
/// with the open dispositions it supports.
public struct PluginNavigationTarget: Equatable, Hashable, Sendable {
    public let descriptor: PluginPaneDescriptor
    public let dispositionSupport: PluginDispositionSupport

    public init(
        descriptor: PluginPaneDescriptor,
        dispositionSupport: PluginDispositionSupport = .allPaneTargets()
    ) {
        self.descriptor = descriptor
        self.dispositionSupport = dispositionSupport
    }
}

/// Single navigation protocol:
/// - SwiftUI plugin views (editor blocks, resource views, panes, inspector tabs, sheets) read `@Environment(\.pluginNavigation)`
///   (automatically pane-scoped inside panes via stable reference boxes, and scene-scoped at `WorkspaceRootView`).
/// - Non-view hooks (launcher commands, background callbacks) call `context.navigation`.
@MainActor
public protocol PluginNavigationHost: AnyObject {
    /// Passing `disposition: nil` honors live Mac modifier keys via `WorkspaceNavigationPolicy`.
    func openPath(_ logicalPath: String, disposition: PluginOpenDisposition?)
    /// Routes through `WorkspaceNavigator.openExternalURL` (plugin URL -> Mac modifier web-pane -> system openURL).
    func openURL(_ url: URL)
    func openPluginTarget(
        _ target: PluginNavigationTarget,
        disposition: PluginOpenDisposition?,
        revealIfOpen: Bool
    )
}

public extension PluginNavigationHost {
    func openPath(_ logicalPath: String) {
        openPath(logicalPath, disposition: nil)
    }

    func openPluginTarget(
        _ target: PluginNavigationTarget,
        disposition: PluginOpenDisposition? = nil,
        revealIfOpen: Bool = false
    ) {
        openPluginTarget(target, disposition: disposition, revealIfOpen: revealIfOpen)
    }
}

@MainActor
public final class NoopPluginNavigationHost: PluginNavigationHost {
    nonisolated public init() {}
    public func openPath(_ logicalPath: String, disposition: PluginOpenDisposition?) {}
    public func openURL(_ url: URL) {}
    public func openPluginTarget(
        _ target: PluginNavigationTarget,
        disposition: PluginOpenDisposition?,
        revealIfOpen: Bool
    ) {}
}

public extension EnvironmentValues {
    @Entry var pluginNavigation: any PluginNavigationHost = NoopPluginNavigationHost()
}

/// Unified icon representation across notes, links, plugin panes, and sidebar accessories.
public enum PluginIcon: Equatable, Hashable, Sendable {
    case text(String)
    case systemSymbol(String)
    #if canImport(UIKit)
    /// Decoded `UIImage` backed by an in-memory cache (never re-encodes image bytes).
    /// Equatable/Hashable compares `cacheKey`.
    case image(cacheKey: String, image: UIImage)
    #endif

    public var cacheKey: String {
        switch self {
        case let .text(value):
            return "text:\(value)"
        case let .systemSymbol(name):
            return "symbol:\(name)"
        #if canImport(UIKit)
        case let .image(cacheKey, _):
            return "image:\(cacheKey)"
        #endif
        }
    }

    public static func == (lhs: PluginIcon, rhs: PluginIcon) -> Bool {
        lhs.cacheKey == rhs.cacheKey
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(cacheKey)
    }
}

public struct PluginLinkPresentation: Equatable, Hashable, Sendable {
    public let title: String?
    public let subtitle: String?
    public let icon: PluginIcon?

    public init(title: String? = nil, subtitle: String? = nil, icon: PluginIcon? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
    }
}

public struct PluginNoteSummary: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { logicalPath }
    public let logicalPath: String
    public let title: String
    public let properties: [String: String]
    public let isArchived: Bool
    public let createdAt: Date?
    public let updatedAt: Date?

    public init(
        logicalPath: String,
        title: String,
        properties: [String: String] = [:],
        isArchived: Bool = false,
        createdAt: Date? = nil,
        updatedAt: Date? = nil
    ) {
        self.logicalPath = logicalPath
        self.title = title
        self.properties = properties
        self.isArchived = isArchived
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum PluginWorkspaceError: Error, Equatable, Sendable {
    case noteNotFound(String)
    case noteAlreadyExists(String)
    case invalidLogicalPath(String)
    case readOnlyPropertyKey(String)
    case propertiesNotEditable(String)
    case cannotArchive(String)
    case saveFailed(String)
}

@MainActor
public protocol PluginWorkspaceHost: AnyObject {
    /// Increments on note metadata, icon, computed-property, or topology changes (never on unsaved prose keystrokes;
    /// may increment on persisted saves or remote reloads).
    var metadataRevision: Int { get }
    /// Non-`@Published` publisher emitting updated `metadataRevision` values (does not fire `PluginHostContext.objectWillChange`).
    /// Plugin views that read workspace metadata subscribe directly to this publisher.
    var metadataRevisionPublisher: AnyPublisher<Int, Never> { get }

    func pathExists(_ logicalPath: String) -> Bool
    func noteSummary(for logicalPath: String) -> PluginNoteSummary?
    func noteBody(for logicalPath: String) -> String?
    func noteBindings(propertyKey: String) -> [(logicalPath: String, value: String)]
    func resolveNote(target: String, relativeTo sourceLogicalPath: String) -> PluginNoteSummary?
    func noteIcon(for logicalPath: String) -> PluginIcon?
    func searchNotes(query: String, limit: Int) -> [PluginNoteSummary]

    /// Throws `PluginWorkspaceError` on missing note, uneditable frontmatter, system/plugin-owned key, or save failure.
    func setNoteProperty(for logicalPath: String, key: String, value: String) throws
    func removeNoteProperty(for logicalPath: String, key: String) throws
    /// Creates a new note at `logicalPath` (throws `.noteAlreadyExists` on collision) and returns its canonical logical path.
    @discardableResult
    func createNote(at logicalPath: String, content: String) throws -> String
    func canArchive(_ logicalPath: String) -> Bool
    /// Throws `.cannotArchive` on root note or `.noteNotFound` on missing note.
    func setArchived(_ archived: Bool, for logicalPath: String) throws
}

@MainActor
public final class NoopPluginWorkspaceHost: PluginWorkspaceHost {
    public var metadataRevision: Int { 0 }
    public var metadataRevisionPublisher: AnyPublisher<Int, Never> {
        Empty(completeImmediately: false).eraseToAnyPublisher()
    }
    nonisolated public init() {}
    public func pathExists(_ logicalPath: String) -> Bool { false }
    public func noteSummary(for logicalPath: String) -> PluginNoteSummary? { nil }
    public func noteBody(for logicalPath: String) -> String? { nil }
    public func noteBindings(propertyKey: String) -> [(logicalPath: String, value: String)] { [] }
    public func resolveNote(target: String, relativeTo sourceLogicalPath: String) -> PluginNoteSummary? { nil }
    public func noteIcon(for logicalPath: String) -> PluginIcon? { nil }
    public func searchNotes(query: String, limit: Int) -> [PluginNoteSummary] { [] }
    public func setNoteProperty(for logicalPath: String, key: String, value: String) throws {
        throw PluginWorkspaceError.noteNotFound(logicalPath)
    }
    public func removeNoteProperty(for logicalPath: String, key: String) throws {
        throw PluginWorkspaceError.noteNotFound(logicalPath)
    }
    @discardableResult
    public func createNote(at logicalPath: String, content: String) throws -> String {
        throw PluginWorkspaceError.saveFailed("Workspace host unavailable")
    }
    public func canArchive(_ logicalPath: String) -> Bool { false }
    public func setArchived(_ archived: Bool, for logicalPath: String) throws {
        throw PluginWorkspaceError.noteNotFound(logicalPath)
    }
}

/// Generic host capabilities exposed to compiled UI plugins (zero plugin-specific methods).
@MainActor
public protocol PluginHostContext: AnyObject {
    var activeGroupID: String? { get }
    var selectedLogicalPath: String? { get }
    var groupMembers: [PluginGroupMember] { get }
    func pluginGroupSettingsJSON(for pluginID: String) -> String?
    func setPluginGroupSettingsJSON(_ settingsJSON: String, for pluginID: String) throws
    func setPluginLocalConfig(pluginID: String, configJSON: String) throws
    func queryPlugin(pluginID: String, queryID: String, paramsJSON: String) async throws -> Data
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
    func listVirtualChildren(at logicalPath: String, cursor: String?, limit: UInt32) async throws -> PluginVirtualPage
    func readVirtualResource(at logicalPath: String) async throws -> PluginArtifactPayload
    func invokeVirtualAction(at logicalPath: String, actionID: String, payloadJSON: String) async throws -> PluginActionResult
    func pollVirtualDelta(at logicalPath: String, sinceCursor: String?, timeoutMs: UInt32) async throws -> PluginProviderDelta?
    func updatePluginPane(paneID: UUID, title: String?, payloadJSON: String?)
    func invalidateLinkPresentations()
    var workspace: any PluginWorkspaceHost { get }
    var navigation: any PluginNavigationHost { get }
    var noteData: any PluginNoteDataHost { get }
    var editor: any PluginEditorHost { get }
    var localStore: SpitiLocalStore { get }
}

public extension PluginHostContext {
    var activeGroupID: String? { nil }
    var selectedLogicalPath: String? { nil }
    var groupMembers: [PluginGroupMember] { [] }
    var workspace: any PluginWorkspaceHost { NoopPluginWorkspaceHost() }
    var navigation: any PluginNavigationHost { NoopPluginNavigationHost() }
    var noteData: any PluginNoteDataHost { NoopPluginNoteDataHost() }
    var editor: any PluginEditorHost { NoopPluginEditorHost() }
    var localStore: SpitiLocalStore { .shared }
    func pluginGroupSettingsJSON(for pluginID: String) -> String? { nil }
    func setPluginGroupSettingsJSON(_ settingsJSON: String, for pluginID: String) throws {}
    func setPluginLocalConfig(pluginID: String, configJSON: String) throws {}
    func queryPlugin(pluginID: String, queryID: String, paramsJSON: String) async throws -> Data {
        Data()
    }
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
    func updatePluginPane(paneID: UUID, title: String?, payloadJSON: String?) {}
    func invalidateLinkPresentations() {}
}

/// Root UI protocol implemented by every compiled Swift plugin package.
///
/// Compiled plugins are available app-wide. Plugins conform to `SpitiUIPlugin` for
/// identity, host attachment, and optional Settings, and opt into additional host
/// surfaces by conforming to the capability protocols below.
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
        nil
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

public enum PluginBlockEdge: Equatable, Hashable, Sendable {
    case start
    case end
}

public enum PluginBlockVerticalDirection: Equatable, Hashable, Sendable {
    case up
    case down
}

public struct PluginBlockFocusRequest: Equatable, Hashable, Sendable {
    public let edge: PluginBlockEdge
    public let token: Int

    public init(edge: PluginBlockEdge, token: Int) {
        self.edge = edge
        self.token = token
    }
}

/// Equatable input for a mounted plugin block view.
/// Excludes live prose text of other blocks, workspace metadata ticks, and ephemeral parser UUIDs.
public struct PluginBlockInput: Equatable, Hashable, Sendable {
    public let language: String
    public let source: String
    public let noteLogicalPath: String
    public let isSelected: Bool
    public let isFocused: Bool
    public let allowsEditing: Bool
    public let focusRequest: PluginBlockFocusRequest?

    public init(
        language: String,
        source: String,
        noteLogicalPath: String,
        isSelected: Bool,
        isFocused: Bool,
        allowsEditing: Bool,
        focusRequest: PluginBlockFocusRequest?
    ) {
        self.language = language
        self.source = source
        self.noteLogicalPath = noteLogicalPath
        self.isSelected = isSelected
        self.isFocused = isFocused
        self.allowsEditing = allowsEditing
        self.focusRequest = focusRequest
    }
}

/// Editor-scoped callbacks backed by one stable forwarding `PluginBlockCallbackBox` per block ID.
/// Navigation inside block views uses `@Environment(\.pluginNavigation)`.
@MainActor
public struct PluginBlockActions {
    public let updateSource: (_ newSource: String, _ undoActionName: String?) -> Void
    public let claimFocus: () -> Void
    public let releaseFocus: () -> Void
    public let exitFocus: (_ direction: PluginBlockVerticalDirection) -> Void
    public let requestBlockSelection: () -> Void

    public init(
        updateSource: @escaping (_ newSource: String, _ undoActionName: String?) -> Void,
        claimFocus: @escaping () -> Void,
        releaseFocus: @escaping () -> Void,
        exitFocus: @escaping (_ direction: PluginBlockVerticalDirection) -> Void,
        requestBlockSelection: @escaping () -> Void
    ) {
        self.updateSource = updateSource
        self.claimFocus = claimFocus
        self.releaseFocus = releaseFocus
        self.exitFocus = exitFocus
        self.requestBlockSelection = requestBlockSelection
    }
}

/// Opt-in capability for registering and rendering interactive or read-only fenced blocks in notes.
@MainActor
public protocol PluginBlockProviding: SpitiUIPlugin {
    var registeredFenceLanguages: Set<String> { get }

    /// Return `true` if arrowing into this block (when `allowsEditing` is true) should
    /// immediately focus the block's first/last item without Enter-to-focus.
    /// Default `false` uses host-owned whole-block `NodeSelection`.
    func acceptsBlockFocus(language: String, source: String, allowsEditing: Bool) -> Bool

    func makeBlockView(
        input: PluginBlockInput,
        actions: PluginBlockActions,
        context: any PluginHostContext
    ) -> AnyView?
}

public extension PluginBlockProviding {
    func acceptsBlockFocus(language: String, source: String, allowsEditing: Bool) -> Bool {
        false
    }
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

    /// Async completion provider for `.entity` parameter slots in the omnibar.
    func completeLauncherArgument(
        commandID: String,
        parameterID: String,
        query: String,
        boundArguments: [String: String],
        context: any PluginHostContext
    ) async -> [PluginCommandCompletion]

    /// Dynamic trailing parameter slots appended once earlier arguments are bound
    /// (for example `{ask:...}` inline text prompts for a chosen action).
    func dynamicParameters(
        for commandID: String,
        boundArguments: [String: String],
        context: any PluginHostContext
    ) async -> [PluginCommandParameter]

    /// Synchronous display label resolver for persisted pins, recents, and hotkeys.
    func displayTitle(
        for commandID: String,
        parameterID: String,
        value: String,
        context: any PluginHostContext
    ) -> String?
}

public extension PluginLauncherCommandProviding {
    func completeLauncherArgument(
        commandID: String,
        parameterID: String,
        query: String,
        boundArguments: [String: String],
        context: any PluginHostContext
    ) async -> [PluginCommandCompletion] {
        []
    }

    func dynamicParameters(
        for commandID: String,
        boundArguments: [String: String],
        context: any PluginHostContext
    ) async -> [PluginCommandParameter] {
        []
    }

    func displayTitle(
        for commandID: String,
        parameterID: String,
        value: String,
        context: any PluginHostContext
    ) -> String? {
        nil
    }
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

/// Opt-in capability for substituting the host-owned editor toolbar with a modeless
/// plugin tool palette (e.g. Pad annotation toolbar).
@MainActor
public protocol PluginEditorToolbarProviding: SpitiUIPlugin {
    func editorToolbar(
        for modeID: String,
        logicalPath: String,
        hasSelection: Bool,
        context: any PluginHostContext
    ) -> PluginEditorToolbarDescriptor?

    func onEditorSelectionSettled(
        _ selection: PluginEditorSelection,
        modeID: String,
        context: any PluginHostContext
    )

    func onEditorToolbarModeDismissed(
        modeID: String,
        logicalPath: String,
        context: any PluginHostContext
    )
}

public extension PluginEditorToolbarProviding {
    func onEditorSelectionSettled(
        _ selection: PluginEditorSelection,
        modeID: String,
        context: any PluginHostContext
    ) {}

    func onEditorToolbarModeDismissed(
        modeID: String,
        logicalPath: String,
        context: any PluginHostContext
    ) {}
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

/// Host-rendered chrome metadata for a plugin-owned workspace pane.
/// `PluginPaneDescriptor.title` remains the single source of truth for pane titles;
/// `PluginPanePresentation` supplies the optional secondary subtitle and typed icon.
public struct PluginPanePresentation: Equatable, Hashable, Sendable {
    public let subtitle: String?
    public let icon: PluginIcon

    public init(subtitle: String? = nil, icon: PluginIcon) {
        self.subtitle = subtitle
        self.icon = icon
    }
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

    func panePresentation(
        paneID: UUID,
        descriptor: PluginPaneDescriptor,
        context: any PluginHostContext
    ) -> PluginPanePresentation

    func duplicateDescriptorForSplit(
        sourcePaneID: UUID,
        descriptor: PluginPaneDescriptor,
        context: any PluginHostContext
    ) -> PluginPaneDescriptor?

    func onPanesClosed(_ paneIDs: [UUID])
}

public extension PluginPaneProviding {
    func panePresentation(
        paneID: UUID,
        descriptor: PluginPaneDescriptor,
        context: any PluginHostContext
    ) -> PluginPanePresentation {
        PluginPanePresentation(subtitle: nil, icon: .systemSymbol(descriptor.systemImage))
    }

    func duplicateDescriptorForSplit(
        sourcePaneID: UUID,
        descriptor: PluginPaneDescriptor,
        context: any PluginHostContext
    ) -> PluginPaneDescriptor? { nil }

    func onPanesClosed(_ paneIDs: [UUID]) {}
}

/// A pane that can be presented for an absolute URL.
public struct PluginURLPane: Equatable, Sendable {
    public let descriptor: PluginPaneDescriptor
    public let actionTitle: String
    public let dispositionSupport: PluginDispositionSupport

    public var navigationTarget: PluginNavigationTarget {
        PluginNavigationTarget(descriptor: descriptor, dispositionSupport: dispositionSupport)
    }

    public init(
        descriptor: PluginPaneDescriptor,
        actionTitle: String,
        dispositionSupport: PluginDispositionSupport = .allPaneTargets(default: .newTab)
    ) {
        self.descriptor = descriptor
        self.actionTitle = actionTitle
        self.dispositionSupport = dispositionSupport
    }
}

public enum PluginURLResolution: Equatable, Sendable {
    case unhandled
    case system
    case invalid
    case pane(PluginURLPane)
}

/// Resolves URLs declaratively into targets without opening a pane or performing I/O.
@MainActor
public protocol PluginURLHandling: SpitiUIPlugin {
    func resolveURL(_ url: URL) -> PluginURLResolution
}

/// Compact trailing action button inside a host-rendered sidebar accessory (host caps at 2).
public struct PluginSidebarAccessoryAction: Identifiable {
    public let id: String
    public let systemImage: String
    public let accessibilityLabel: String
    public let perform: @MainActor () -> Void

    public init(
        id: String,
        systemImage: String,
        accessibilityLabel: String,
        perform: @escaping @MainActor () -> Void
    ) {
        self.id = id
        self.systemImage = systemImage
        self.accessibilityLabel = accessibilityLabel
        self.perform = perform
    }
}

/// Declarative persistent widget contributed by a plugin into the host-owned sidebar footer.
/// `id` is plugin-local; the host scopes it with `pluginID` into `PluginScopedID`.
public struct PluginSidebarAccessory: Identifiable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let icon: PluginIcon
    public let progress: Double?
    public let primaryTarget: PluginNavigationTarget?
    public let actions: [PluginSidebarAccessoryAction]

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        icon: PluginIcon,
        progress: Double? = nil,
        primaryTarget: PluginNavigationTarget? = nil,
        actions: [PluginSidebarAccessoryAction] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.progress = progress
        self.primaryTarget = primaryTarget
        self.actions = actions
    }
}

/// Host-scoped write sink bound to one plugin ID so a plugin can only update its own sidebar accessories.
public struct PluginSidebarAccessorySink: @unchecked Sendable {
    private let replaceHandler: @MainActor ([PluginSidebarAccessory]) -> Void

    public init(replaceHandler: @escaping @MainActor ([PluginSidebarAccessory]) -> Void) {
        self.replaceHandler = replaceHandler
    }

    @MainActor
    public func replaceAccessories(_ accessories: [PluginSidebarAccessory]) {
        replaceHandler(accessories)
    }
}

/// Opt-in capability for plugins that contribute persistent compact sidebar widgets
/// (for example, an active playback miniplayer). The host activates the lifecycle only
/// while a sidebar observer is mounted and sidebar accessories are enabled.
@MainActor
public protocol PluginSidebarAccessoryProviding: SpitiUIPlugin {
    func onSidebarAccessoryLifecycleChanged(
        active: Bool,
        context: any PluginHostContext,
        sink: PluginSidebarAccessorySink
    )
}

/// Opt-in capability for plugins that supply display titles, subtitles, and icons
/// for custom-scheme links (for example, `tts29://<id>` or `tts29:///<id>`).
///
/// Implementations MUST stay non-blocking on `@MainActor`: return cached or static
/// presentation immediately, resolve missing metadata off `@MainActor`, cache it,
/// and call `context.invalidateLinkPresentations()` when ready.
@MainActor
public protocol PluginLinkPresentationProviding: SpitiUIPlugin {
    func linkPresentation(for url: URL, context: any PluginHostContext) -> PluginLinkPresentation?
}
