import Foundation
import SwiftUI

/// Editor-scoped interactive focus callbacks shared by fenced (`PluginBlockProviding`)
/// and anchored virtual (`PluginAnchoredBlockProviding`) plugin blocks.
@MainActor
public struct PluginBlockFocusActions {
    public let claimFocus: () -> Void
    public let releaseFocus: () -> Void
    public let reveal: (_ anchor: UnitPoint) -> Void
    public let exitFocus: (_ direction: PluginBlockVerticalDirection) -> Void
    public let requestBlockSelection: () -> Void

    public init(
        claimFocus: @escaping () -> Void,
        releaseFocus: @escaping () -> Void,
        exitFocus: @escaping (_ direction: PluginBlockVerticalDirection) -> Void,
        requestBlockSelection: @escaping () -> Void,
        reveal: @escaping (UnitPoint) -> Void = { _ in }
    ) {
        self.claimFocus = claimFocus
        self.releaseFocus = releaseFocus
        self.reveal = reveal
        self.exitFocus = exitFocus
        self.requestBlockSelection = requestBlockSelection
    }
}

/// Shared source for a set of persisted UTF-16 placements.
public final class PluginEditorSourceBasis: Hashable, Sendable {
    public let markdown: String

    public init(markdown: String) {
        self.markdown = markdown
    }

    public static func == (lhs: PluginEditorSourceBasis, rhs: PluginEditorSourceBasis) -> Bool {
        lhs === rhs
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

/// Descriptor for a non-destructive virtual inline block anchored to a UTF-16 source range.
/// `id` is plugin-local; `SpitiPluginHost` scopes it with `plugin.pluginID` into `PluginScopedID`.
public struct PluginAnchoredBlock: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    /// Full-note UTF-16 range (including frontmatter, matching `PluginEditorDecoration.utf16SourceRange`).
    public let utf16SourceRange: Range<Int>
    /// Ascending tie-breaker when multiple anchored blocks resolve to the same boundary.
    public let sortOrder: Int
    /// Opaque content fingerprint so `PluginBlockShell` skips re-renders when unchanged.
    public let contentVersion: String
    /// When `true`, arrowing into this block while editing offers interactive focus via `PluginBlockFocusRequest`.
    public let acceptsFocus: Bool
    public let sourceBasis: PluginEditorSourceBasis?

    public init(
        id: String,
        utf16SourceRange: Range<Int>,
        sortOrder: Int = 0,
        contentVersion: String = "",
        acceptsFocus: Bool = false,
        sourceBasis: PluginEditorSourceBasis? = nil
    ) {
        self.id = id
        self.utf16SourceRange = utf16SourceRange
        self.sortOrder = sortOrder
        self.contentVersion = contentVersion
        self.acceptsFocus = acceptsFocus
        self.sourceBasis = sourceBasis
    }
}

/// Equatable input for a mounted anchored virtual plugin block view.
public struct PluginAnchoredBlockInput: Equatable, Hashable, Sendable {
    public let blockID: String
    public let noteLogicalPath: String
    public let utf16SourceRange: Range<Int>
    public let contentVersion: String
    public let isSelected: Bool
    public let isFocused: Bool
    public let allowsEditing: Bool
    public let focusRequest: PluginBlockFocusRequest?

    public init(
        blockID: String,
        noteLogicalPath: String,
        utf16SourceRange: Range<Int>,
        contentVersion: String,
        isSelected: Bool,
        isFocused: Bool,
        allowsEditing: Bool,
        focusRequest: PluginBlockFocusRequest?
    ) {
        self.blockID = blockID
        self.noteLogicalPath = noteLogicalPath
        self.utf16SourceRange = utf16SourceRange
        self.contentVersion = contentVersion
        self.isSelected = isSelected
        self.isFocused = isFocused
        self.allowsEditing = allowsEditing
        self.focusRequest = focusRequest
    }
}

/// Host-issued, plugin-bound handle for invalidating and focusing anchored virtual blocks.
/// The host captures `plugin.pluginID` at attachment time so plugins pass only plugin-local
/// `blockID`s and can never construct or spoof another plugin's `PluginScopedID`.
public struct PluginAnchoredBlockHost: @unchecked Sendable {
    private let invalidateHandler: @MainActor (String) -> Void
    private let focusHandler: @MainActor (String, PluginEditorOrigin, String) -> Bool

    public init(
        invalidateHandler: @escaping @MainActor (String) -> Void,
        focusHandler: @escaping @MainActor (String, PluginEditorOrigin, String) -> Bool
    ) {
        self.invalidateHandler = invalidateHandler
        self.focusHandler = focusHandler
    }

    @MainActor
    public func invalidate(logicalPath: String) {
        invalidateHandler(logicalPath)
    }

    @MainActor
    public func focus(blockID: String, in origin: PluginEditorOrigin, logicalPath: String) -> Bool {
        focusHandler(blockID, origin, logicalPath)
    }
}

/// Opt-in capability for injecting non-destructive interactive inline blocks at UTF-16 anchors.
///
/// Implementations MUST follow the main-actor non-blocking contract: `anchoredBlocks(for:context:)`
/// returns cached in-memory descriptors immediately, loads/decodes asynchronously off `@MainActor`,
/// and calls `anchoredBlockHost.invalidate(logicalPath:)` once ready.
@MainActor
public protocol PluginAnchoredBlockProviding: SpitiUIPlugin {
    func onAnchoredBlockHostAttached(_ host: PluginAnchoredBlockHost, context: any PluginHostContext)

    func anchoredBlocks(
        for logicalPath: String,
        context: any PluginHostContext
    ) -> [PluginAnchoredBlock]

    func makeAnchoredBlockView(
        input: PluginAnchoredBlockInput,
        actions: PluginBlockFocusActions,
        context: any PluginHostContext
    ) -> AnyView?
}

public extension PluginAnchoredBlockProviding {
    func onAnchoredBlockHostAttached(_ host: PluginAnchoredBlockHost, context: any PluginHostContext) {}
}
