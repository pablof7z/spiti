import Combine
import Foundation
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
    #if canImport(UIKit)
    case image(cacheKey: String, image: UIImage)
    #endif

    public static func == (lhs: ExtensionIcon, rhs: ExtensionIcon) -> Bool {
        switch (lhs, rhs) {
        case (.systemSymbol(let a), .systemSymbol(let b)):
            return a == b
        #if canImport(UIKit)
        case (.image(let a, _), .image(let b, _)):
            return a == b
        default:
            return false
        #endif
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .systemSymbol(let name):
            hasher.combine(0)
            hasher.combine(name)
        #if canImport(UIKit)
        case .image(let key, _):
            hasher.combine(1)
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
    public let available: Bool

    public init(id: String, moduleID: String, logicalPath: String, available: Bool = true) {
        self.id = id
        self.moduleID = moduleID
        self.logicalPath = logicalPath
        self.available = available
    }
}

public struct MountBinding: Identifiable, Equatable, Hashable, Codable, Sendable {
    public let id: String
    public let moduleID: String
    public let mountPath: String?
    public let pattern: String?
    public let optionsJSON: String

    public init(
        id: String,
        moduleID: String,
        mountPath: String? = nil,
        pattern: String? = nil,
        optionsJSON: String = "{}"
    ) {
        self.id = id
        self.moduleID = moduleID
        self.mountPath = mountPath
        self.pattern = pattern
        self.optionsJSON = optionsJSON
    }
}

public struct VirtualNode: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { logicalPath }
    public let logicalPath: String
    public let title: String
    public let resourceKind: String
    public let isContainer: Bool

    public init(logicalPath: String, title: String, resourceKind: String, isContainer: Bool = false) {
        self.logicalPath = logicalPath
        self.title = title
        self.resourceKind = resourceKind
        self.isContainer = isContainer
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

public enum EditorOrigin: String, Equatable, Hashable, Codable, Sendable {
    case source
    case rendered
}

public struct EditorSelection: Equatable, Hashable, Sendable {
    public let logicalPath: String
    public let origin: EditorOrigin
    public let utf16Range: Range<Int>
    public let selectedText: String

    public init(logicalPath: String, origin: EditorOrigin, utf16Range: Range<Int>, selectedText: String) {
        self.logicalPath = logicalPath
        self.origin = origin
        self.utf16Range = utf16Range
        self.selectedText = selectedText
    }
}

public struct EditorDecoration: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let moduleID: String
    public let utf16Range: Range<Int>
    public let style: String
    public let isResolved: Bool

    public init(id: String, moduleID: String, utf16Range: Range<Int>, style: String = "highlight", isResolved: Bool = false) {
        self.id = id
        self.moduleID = moduleID
        self.utf16Range = utf16Range
        self.style = style
        self.isResolved = isResolved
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

public struct EditorToolbarDescriptor: Equatable, Sendable {
    public let modeID: ScopedID
    public let title: String
    public let subtitle: String?

    public init(modeID: ScopedID, title: String, subtitle: String? = nil) {
        self.modeID = modeID
        self.title = title
        self.subtitle = subtitle
    }
}

public struct EditorOverlay: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let moduleID: String
    public let logicalPath: String
    public let payload: String

    public init(id: String, moduleID: String, logicalPath: String, payload: String = "") {
        self.id = id
        self.moduleID = moduleID
        self.logicalPath = logicalPath
        self.payload = payload
    }
}

public enum EditorAccessorySurface: Equatable, Hashable, Sendable {
    case annotation
    case footer
}

public struct AnchoredBlock: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let utf16Location: Int
    public let payload: String

    public init(id: String, utf16Location: Int, payload: String = "") {
        self.id = id
        self.utf16Location = utf16Location
        self.payload = payload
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

public struct AnchoredBlockInput: Equatable, Sendable {
    public let block: ScopedAnchoredBlock
    public let noteLogicalPath: String
    public let isFocused: Bool

    public init(block: ScopedAnchoredBlock, noteLogicalPath: String, isFocused: Bool) {
        self.block = block
        self.noteLogicalPath = noteLogicalPath
        self.isFocused = isFocused
    }
}

@MainActor
public struct BlockFocusActions {
    public let requestFocus: () -> Void
    public let dismissFocus: () -> Void

    public init(requestFocus: @escaping () -> Void = {}, dismissFocus: @escaping () -> Void = {}) {
        self.requestFocus = requestFocus
        self.dismissFocus = dismissFocus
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

public struct MentionEntity: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let handle: String
    public let displayName: String
    public let detail: String?

    public init(id: String, handle: String, displayName: String, detail: String? = nil) {
        self.id = id
        self.handle = handle
        self.displayName = displayName
        self.detail = detail
    }
}

@MainActor
public final class MarkdownComposerSession {
    public init() {}
}

/// Atomic 3-clock (`text`, `access`, `sidecar`) note review observation handle.
public struct NoteReviewObservation {
    public let revisionPublisher: AnyPublisher<Int, Never>
    public let stop: @MainActor () -> Void

    public init(
        revisionPublisher: AnyPublisher<Int, Never> = Empty().eraseToAnyPublisher(),
        stop: @escaping @MainActor () -> Void = {}
    ) {
        self.revisionPublisher = revisionPublisher
        self.stop = stop
    }
}
