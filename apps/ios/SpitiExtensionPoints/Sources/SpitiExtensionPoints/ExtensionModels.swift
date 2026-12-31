import Combine
import Foundation
import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Globally unique identifier scoped to a contributing module.
public struct ScopedID: Hashable, Codable, Sendable {
    public let moduleID: String
    public let id: String

    public init(moduleID: String, id: String) {
        self.moduleID = moduleID
        self.id = id
    }
}

/// Icon contributed by a module for panes, links, sidebar accessories, or commands.
public enum ExtensionIcon: Equatable, Hashable, Sendable {
    case systemSymbol(String)
    case text(String)
    #if canImport(UIKit)
    case image(cacheKey: String, image: UIImage)
    #endif

    public var cacheKey: String {
        switch self {
        case .systemSymbol(let name): return "sf:\(name)"
        case .text(let value): return "txt:\(value)"
        #if canImport(UIKit)
        case .image(let key, _): return "img:\(key)"
        #endif
        }
    }

    public static func == (lhs: ExtensionIcon, rhs: ExtensionIcon) -> Bool {
        switch (lhs, rhs) {
        case (.systemSymbol(let a), .systemSymbol(let b)):
            return a == b
        case (.text(let a), .text(let b)):
            return a == b
        #if canImport(UIKit)
        case (.image(let a, _), .image(let b, _)):
            return a == b
        #endif
        default:
            return false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .systemSymbol(let name):
            hasher.combine(0)
            hasher.combine(name)
        case .text(let value):
            hasher.combine(1)
            hasher.combine(value)
        #if canImport(UIKit)
        case .image(let key, _):
            hasher.combine(2)
            hasher.combine(key)
        #endif
        }
    }
}

public struct NoteSummary: Equatable, Hashable, Sendable {
    public let logicalPath: String
    public let title: String
    public let properties: [String: String]

    public init(logicalPath: String, title: String, properties: [String: String] = [:]) {
        self.logicalPath = logicalPath
        self.title = title
        self.properties = properties
    }
}

public struct GroupMember: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let detail: String?
    public let active: Bool
    public let hidden: Bool

    public init(id: String, name: String, detail: String? = nil, active: Bool = true, hidden: Bool = false) {
        self.id = id
        self.name = name
        self.detail = detail
        self.active = active
        self.hidden = hidden
    }
}

public struct MountPoint: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let moduleID: String
    public let logicalPath: String
    public let parentLogicalPath: String
    public let title: String
    public let available: Bool

    public init(
        id: String,
        moduleID: String,
        logicalPath: String,
        parentLogicalPath: String? = nil,
        title: String? = nil,
        available: Bool = true
    ) {
        self.id = id
        self.moduleID = moduleID
        self.logicalPath = logicalPath
        let trimmed = logicalPath.hasSuffix("/") ? String(logicalPath.dropLast()) : logicalPath
        if let parentLogicalPath {
            self.parentLogicalPath = parentLogicalPath
        } else {
            if let slash = trimmed.lastIndex(of: "/"), slash != trimmed.startIndex {
                self.parentLogicalPath = String(trimmed[..<slash])
            } else {
                self.parentLogicalPath = "/"
            }
        }
        if let title, !title.isEmpty {
            self.title = title
        } else {
            self.title = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        }
        self.available = available
    }
}

public struct MountBinding: Identifiable, Equatable, Hashable, Codable, Sendable {
    public let id: String
    public let moduleID: String
    public let mountPath: String?
    public let pattern: String?
    public let optionsJSON: String
    public let sourceToken: String?

    public init(
        id: String,
        moduleID: String,
        mountPath: String? = nil,
        pattern: String? = nil,
        optionsJSON: String = "{}",
        sourceToken: String? = nil
    ) {
        self.id = id
        self.moduleID = moduleID
        self.mountPath = mountPath
        self.pattern = pattern
        self.optionsJSON = optionsJSON
        self.sourceToken = sourceToken
    }
}

public enum VirtualStatusTone: String, Equatable, Hashable, Codable, Sendable {
    case neutral
    case active
    case warning
    case error
}

public struct VirtualNode: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { logicalPath }
    public let logicalPath: String
    public let title: String
    public let resourceKind: String
    public let isContainer: Bool
    public let icon: String?
    public let badgeText: String?
    public let statusTone: VirtualStatusTone?

    public init(
        logicalPath: String,
        title: String,
        resourceKind: String,
        isContainer: Bool = false,
        icon: String? = nil,
        badgeText: String? = nil,
        statusTone: VirtualStatusTone? = nil
    ) {
        self.logicalPath = logicalPath
        self.title = title
        self.resourceKind = resourceKind
        self.isContainer = isContainer
        self.icon = icon
        self.badgeText = badgeText
        self.statusTone = statusTone
    }
}

public struct VirtualPage: Equatable, Hashable, Sendable {
    public let nodes: [VirtualNode]
    public let nextCursor: String?

    public init(nodes: [VirtualNode] = [], nextCursor: String? = nil) {
        self.nodes = nodes
        self.nextCursor = nextCursor
    }
}

public enum ResourceKind: Equatable, Hashable, Sendable {
    case note
    case folder
    case virtual(String)
}

/// Identifies one mounted note editor instance (pane/surface registration).
public struct EditorOrigin: Hashable, Codable, Sendable {
    public let registrationID: UUID

    public init(registrationID: UUID = UUID()) {
        self.registrationID = registrationID
    }
}

public struct EditorSelection: Equatable, Hashable, Sendable {
    public let logicalPath: String
    public let utf16SourceRange: Range<Int>
    public let selectedText: String
    public let origin: EditorOrigin
    public let displayedBody: String?
    public let bodyOffsetUTF16: Int

    public var isCollapsed: Bool { utf16SourceRange.isEmpty }
    public var utf16Range: Range<Int> { utf16SourceRange }

    public init(
        logicalPath: String,
        utf16SourceRange: Range<Int>,
        selectedText: String,
        origin: EditorOrigin = EditorOrigin(),
        displayedBody: String? = nil,
        bodyOffsetUTF16: Int = 0
    ) {
        self.logicalPath = logicalPath
        self.utf16SourceRange = utf16SourceRange
        self.selectedText = selectedText
        self.origin = origin
        self.displayedBody = displayedBody
        self.bodyOffsetUTF16 = bodyOffsetUTF16
    }
}

/// Shared source for a set of persisted UTF-16 placements.
public final class EditorSourceBasis: Hashable, Sendable {
    public let markdown: String

    public init(markdown: String) {
        self.markdown = markdown
    }

    public static func == (lhs: EditorSourceBasis, rhs: EditorSourceBasis) -> Bool {
        lhs === rhs
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

public enum EditorDecorationTone: String, Equatable, Hashable, Codable, Sendable {
    case yellow
    case secondary
    case accent

    public var color: Color {
        switch self {
        case .yellow: return .yellow
        case .secondary: return .secondary
        case .accent: return .accentColor
        }
    }
}

public enum EditorDecorationStyle: Equatable, Hashable, Sendable {
    case highlight(EditorDecorationTone)
    case caretMarker(EditorDecorationTone)
}

public struct EditorDecoration: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let moduleID: String
    public let utf16SourceRange: Range<Int>
    public let style: EditorDecorationStyle
    public let accessibilityLabel: String
    public let showsPreview: Bool
    public let sourceBasis: EditorSourceBasis?

    public init(
        id: String,
        moduleID: String,
        utf16SourceRange: Range<Int>,
        style: EditorDecorationStyle = .highlight(.yellow),
        accessibilityLabel: String = "",
        showsPreview: Bool = true,
        sourceBasis: EditorSourceBasis? = nil
    ) {
        self.id = id
        self.moduleID = moduleID
        self.utf16SourceRange = utf16SourceRange
        self.style = style
        self.accessibilityLabel = accessibilityLabel
        self.showsPreview = showsPreview
        self.sourceBasis = sourceBasis
    }
}

public struct EditorSelectionAction: Identifiable {
    public let id: String
    public let title: String
    public let systemImage: String
    public let perform: @MainActor () -> Void

    public init(id: String, title: String, systemImage: String, perform: @escaping @MainActor () -> Void) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.perform = perform
    }
}

public struct EditorToolbarItem: Identifiable {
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

public struct EditorToolbarDescriptor {
    public let id: ScopedID
    public let title: String
    public let items: [EditorToolbarItem]

    public init(id: ScopedID, title: String, items: [EditorToolbarItem]) {
        self.id = id
        self.title = title
        self.items = items
    }
}

public struct EditorOverlay: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let moduleID: String
    public let logicalPath: String
    public let anchorRange: Range<Int>
    public let invocationID: UUID
    public let passagePreview: String?

    public var scopedID: ScopedID {
        ScopedID(moduleID: moduleID, id: id)
    }

    public init(
        id: String,
        moduleID: String,
        logicalPath: String,
        anchorRange: Range<Int>,
        invocationID: UUID = UUID(),
        passagePreview: String? = nil
    ) {
        self.id = id
        self.moduleID = moduleID
        self.logicalPath = logicalPath
        self.anchorRange = anchorRange
        self.invocationID = invocationID
        self.passagePreview = passagePreview
    }
}

public enum EditorAccessorySurface: Equatable, Hashable, Sendable {
    case editor
    case annotation
}

public enum BlockVerticalDirection: String, Equatable, Hashable, Codable, Sendable {
    case up
    case down
}

public struct BlockFocusRequest: Equatable, Hashable, Sendable {
    public let id: UUID
    public let direction: BlockVerticalDirection

    public init(id: UUID = UUID(), direction: BlockVerticalDirection = .down) {
        self.id = id
        self.direction = direction
    }
}

@MainActor
public struct BlockFocusActions {
    public let claimFocus: () -> Void
    public let releaseFocus: () -> Void
    public let reveal: (_ anchor: UnitPoint) -> Void
    public let exitFocus: (_ direction: BlockVerticalDirection) -> Void
    public let requestBlockSelection: () -> Void

    public init(
        claimFocus: @escaping () -> Void = {},
        releaseFocus: @escaping () -> Void = {},
        exitFocus: @escaping (_ direction: BlockVerticalDirection) -> Void = { _ in },
        requestBlockSelection: @escaping () -> Void = {},
        reveal: @escaping (UnitPoint) -> Void = { _ in }
    ) {
        self.claimFocus = claimFocus
        self.releaseFocus = releaseFocus
        self.reveal = reveal
        self.exitFocus = exitFocus
        self.requestBlockSelection = requestBlockSelection
    }
}

public struct AnchoredBlock: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let utf16SourceRange: Range<Int>
    public let sortOrder: Int
    public let contentVersion: String
    public let acceptsFocus: Bool
    public let sourceBasis: EditorSourceBasis?

    public init(
        id: String,
        utf16SourceRange: Range<Int>,
        sortOrder: Int = 0,
        contentVersion: String = "",
        acceptsFocus: Bool = false,
        sourceBasis: EditorSourceBasis? = nil
    ) {
        self.id = id
        self.utf16SourceRange = utf16SourceRange
        self.sortOrder = sortOrder
        self.contentVersion = contentVersion
        self.acceptsFocus = acceptsFocus
        self.sourceBasis = sourceBasis
    }
}

public struct ScopedAnchoredBlock: Identifiable, Equatable, Hashable, Sendable {
    public var id: ScopedID { ScopedID(moduleID: moduleID, id: block.id) }
    public let moduleID: String
    public let block: AnchoredBlock

    public init(moduleID: String, block: AnchoredBlock) {
        self.moduleID = moduleID
        self.block = block
    }
}

public struct AnchoredBlockInput: Equatable, Hashable, Sendable {
    public let blockID: String
    public let noteLogicalPath: String
    public let utf16SourceRange: Range<Int>
    public let contentVersion: String
    public let isSelected: Bool
    public let isFocused: Bool
    public let allowsEditing: Bool
    public let focusRequest: BlockFocusRequest?

    public init(
        blockID: String,
        noteLogicalPath: String,
        utf16SourceRange: Range<Int>,
        contentVersion: String = "",
        isSelected: Bool = false,
        isFocused: Bool = false,
        allowsEditing: Bool = true,
        focusRequest: BlockFocusRequest? = nil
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

public struct FencedBlockInput: Equatable, Sendable {
    public let language: String
    public let source: String
    public let noteLogicalPath: String
    public let isSelected: Bool
    public let isFocused: Bool
    public let allowsEditing: Bool

    public init(
        language: String,
        source: String,
        noteLogicalPath: String,
        isSelected: Bool = false,
        isFocused: Bool = false,
        allowsEditing: Bool = true
    ) {
        self.language = language
        self.source = source
        self.noteLogicalPath = noteLogicalPath
        self.isSelected = isSelected
        self.isFocused = isFocused
        self.allowsEditing = allowsEditing
    }
}

@MainActor
public struct FencedBlockActions {
    public let updateSource: (String) -> Void
    public let requestFocus: () -> Void
    public let exitFocus: () -> Void

    public init(
        updateSource: @escaping (String) -> Void = { _ in },
        requestFocus: @escaping () -> Void = {},
        exitFocus: @escaping () -> Void = {}
    ) {
        self.updateSource = updateSource
        self.requestFocus = requestFocus
        self.exitFocus = exitFocus
    }
}

public enum MentionSection: String, Equatable, Hashable, Codable, Sendable {
    case activeEphemeral
    case permanent

    public var title: String {
        switch self {
        case .activeEphemeral: return "Active Agents"
        case .permanent: return "Permanent Agents"
        }
    }
}

public struct MentionEntity: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { "\(moduleID):\(entityID)" }
    public let moduleID: String
    public let entityID: String
    public let handle: String
    public let displayName: String
    public let section: MentionSection
    public let statusText: String?
    public let statusTone: VirtualStatusTone

    public var referenceURI: String {
        "spiti-entity:\(moduleID):\(entityID)"
    }

    public init(
        moduleID: String,
        entityID: String,
        handle: String,
        displayName: String,
        section: MentionSection = .permanent,
        statusText: String? = nil,
        statusTone: VirtualStatusTone = .neutral
    ) {
        self.moduleID = moduleID
        self.entityID = entityID
        self.handle = handle
        self.displayName = displayName
        self.section = section
        self.statusText = statusText
        self.statusTone = statusTone
    }
}

/// Live connection to native markdown input and its unapplied composition on forced teardown.
@MainActor
@Observable
public final class MarkdownComposerSession {
    public struct Recovery: Equatable, Sendable {
        public let source: String
        public let selection: NSRange

        public init(source: String, selection: NSRange) {
            self.source = source
            self.selection = selection
        }
    }

    private struct Registration {
        let id: UUID
        let settle: () -> Bool
        let capture: () -> Recovery?
    }

    @ObservationIgnored private var registration: Registration?
    public private(set) var recovery: Recovery?
    public private(set) var restoredSelection: NSRange?

    public init() {}

    public func settle() -> Bool {
        recovery == nil && registration?.settle() == true
    }

    public func settleIfMounted() -> Bool {
        recovery == nil && (registration?.settle() ?? true)
    }

    public func attach(
        id: UUID,
        capture: @escaping () -> Recovery? = { nil },
        settle: @escaping () -> Bool
    ) {
        if registration?.id == id { return }
        retire()
        registration = Registration(id: id, settle: settle, capture: capture)
    }

    public func isCurrent(id: UUID) -> Bool {
        registration?.id == id
    }

    public func detach(id: UUID) {
        guard isCurrent(id: id) else { return }
        retire()
    }

    public func retire() {
        guard let registration else { return }
        if recovery == nil {
            if let provisional = registration.capture() {
                recovery = provisional
            } else {
                _ = registration.settle()
            }
        }
        self.registration = nil
    }

    public func restore(into text: Binding<String>) {
        guard let recovery else { return }
        text.wrappedValue = recovery.source
        restoredSelection = recovery.selection
        self.recovery = nil
    }

    public func discardRecovery() {
        recovery = nil
    }

    public func resolveRecovery(accept: Bool) -> String? {
        guard let recovery else { return nil }
        self.recovery = nil
        if accept {
            restoredSelection = recovery.selection
            return recovery.source
        }
        return nil
    }

    public func consumeRestoredSelection() -> NSRange? {
        defer { restoredSelection = nil }
        return restoredSelection
    }
}

/// Host-issued identity of an admitted note. Its logical route can change.
public struct NoteBinding: Codable, Hashable, Sendable {
    public let workspace: String
    public let endpoint: String
    public let document: UUID

    public init(workspace: String, endpoint: String, document: UUID) {
        self.workspace = workspace
        self.endpoint = endpoint
        self.document = document
    }
}

public struct NoteReviewRevision: Equatable, Sendable {
    public let document: UUID
    public let generation: UInt64

    public init(document: UUID, generation: UInt64) {
        self.document = document
        self.generation = generation
    }
}

/// Atomic 3-clock (`text`, `access`, `sidecar`) note review observation handle.
@MainActor
public final class NoteReviewObservation {
    public enum Status: Equatable, Sendable {
        case loading
        case unavailable
        case admitted(NoteReviewRevision)
    }

    private let state = CurrentValueSubject<Status, Never>(.loading)
    private let validate: @MainActor () -> Bool
    private let refresh: @MainActor () async -> Void
    private let retire: @MainActor () -> Void

    public init(
        validate: @escaping @MainActor () -> Bool = { true },
        refresh: @escaping @MainActor () async -> Void = {},
        retire: @escaping @MainActor () -> Void = {}
    ) {
        self.validate = validate
        self.refresh = refresh
        self.retire = retire
    }

    public var status: Status { state.value }

    public var revision: NoteReviewRevision? {
        guard case .admitted(let revision) = state.value else { return nil }
        return revision
    }

    public var isCurrent: Bool { validate() }

    public func settle() async { await refresh() }

    public func end() { retire() }

    public var changes: AnyPublisher<Status, Never> { state.eraseToAnyPublisher() }

    public func publish(_ status: Status) {
        guard status != state.value else { return }
        state.send(status)
    }
}

/// Computed note metadata field emitted by a module's computed-property feed.
public struct NoteMetadataField: Equatable, Hashable, Sendable {
    public let key: String
    public let label: String
    public let value: String

    public init(key: String, label: String, value: String) {
        self.key = key
        self.label = label
        self.value = value
    }
}
